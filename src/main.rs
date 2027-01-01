use std::collections::VecDeque;
use std::env;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

const MAX_BODY: usize = 1_048_576;
const MAX_RECORDS: usize = 50_000;

// ---- Minimal proto3 wire codec (zero dependency) ----
fn enc_varint(buf: &mut Vec<u8>, mut n: u64) {
    loop {
        let mut b = (n & 0x7F) as u8;
        n >>= 7;
        if n != 0 {
            b |= 0x80;
            buf.push(b);
        } else {
            buf.push(b);
            break;
        }
    }
}

fn dec_varint(buf: &[u8], pos: &mut usize) -> Option<u64> {
    let mut val = 0u64;
    let mut shift = 0u32;
    while *pos < buf.len() && shift < 64 {
        let b = buf[*pos];
        *pos += 1;
        val |= ((b & 0x7F) as u64) << shift;
        if (b & 0x80) == 0 {
            return Some(val);
        }
        shift += 7;
    }
    None
}

fn enc_f64(buf: &mut Vec<u8>, field: u64, v: f64) {
    enc_varint(buf, (field << 3) | 1);
    buf.extend_from_slice(&v.to_le_bytes());
}

fn enc_u64(buf: &mut Vec<u8>, field: u64, v: u64) {
    enc_varint(buf, field << 3);
    enc_varint(buf, v);
}

enum PbVal<'a> {
    Var(u64),
    F64(f64),
    Bytes(&'a [u8]),
}

fn dec_fields(buf: &[u8]) -> Option<Vec<(u64, PbVal<'_>)>> {
    let mut pos = 0usize;
    let mut out = Vec::new();
    while pos < buf.len() {
        let tag = dec_varint(buf, &mut pos)?;
        let fn_no = tag >> 3;
        match tag & 7 {
            0 => out.push((fn_no, PbVal::Var(dec_varint(buf, &mut pos)?))),
            1 => {
                if pos + 8 > buf.len() {
                    return None;
                }
                let arr: [u8; 8] = buf[pos..pos + 8].try_into().ok()?;
                pos += 8;
                out.push((fn_no, PbVal::F64(f64::from_le_bytes(arr))));
            }
            2 => {
                let len = dec_varint(buf, &mut pos)? as usize;
                if pos + len > buf.len() {
                    return None;
                }
                out.push((fn_no, PbVal::Bytes(&buf[pos..pos + len])));
                pos += len;
            }
            _ => return None,
        }
    }
    Some(out)
}

// ---- Quant Engine State ----
#[derive(Clone, Copy)]
struct Params {
    bucket_sec: f64,
    er_window: usize,
    atr_period: usize,
    warmup: usize,
    soft_reset_ms: u64,
    q_pos: f64,
    q_vel: f64,
    r_mult: f64,
    z_sigma: f64,
    z_max: f64,
    er_min: f64,
    score_min: f64,
    max_nis: f64,
    max_spread_usd: f64,
    est_slip_usd: f64,
    sl_atr_mult: f64,
    min_sl_spread_mult: f64,
    rr_target: f64,
    epoch: u32,
}

impl Default for Params {
    fn default() -> Self {
        Self {
            bucket_sec: 10.0,
            er_window: 18,
            atr_period: 14,
            warmup: 30,
            soft_reset_ms: 120_000,
            q_pos: 0.25,
            q_vel: 0.05,
            r_mult: 2.0,
            z_sigma: 1.5,
            z_max: 2.5,
            er_min: 0.30,
            score_min: 0.20,
            max_nis: 16.0,
            max_spread_usd: 25.0,
            est_slip_usd: 2.0,
            sl_atr_mult: 1.5,
            min_sl_spread_mult: 8.0,
            rr_target: 2.0,
            epoch: 0,
        }
    }
}

#[derive(Clone, Copy)]
struct BucketRec {
    high: f64,
    low: f64,
    close: f64,
    spread: f64,
    nis: f64,
    dt_ratio: f64,
    ts_ms: u64,
}

struct Engine {
    p: Params,
    symbol: String,
    er_buf: VecDeque<f64>,
    buckets: VecDeque<BucketRec>,
    bucket_count: u32,
    last_ts_ms: u64,
    prev_close: f64,
    atr: f64,
    kx: f64,
    kv: f64,
    p00: f64,
    p01: f64,
    p11: f64,
}

impl Engine {
    fn new(p: Params) -> Self {
        Self {
            p,
            symbol: String::new(),
            er_buf: VecDeque::with_capacity(p.er_window + 1),
            buckets: VecDeque::with_capacity(1024),
            bucket_count: 0,
            last_ts_ms: 0,
            prev_close: 0.0,
            atr: 0.0,
            kx: 0.0,
            kv: 0.0,
            p00: 1.0,
            p01: 0.0,
            p11: 0.25,
        }
    }

    fn reset_state(&mut self) {
        self.er_buf.clear();
        self.bucket_count = 0;
        self.last_ts_ms = 0;
        self.prev_close = 0.0;
        self.atr = 0.0;
        self.kx = 0.0;
        self.kv = 0.0;
        self.p00 = 1.0;
        self.p01 = 0.0;
        self.p11 = 0.25;
    }

    fn process_tick(&mut self, bid: f64, ask: f64, ts_ms: u64, symbol: &str) -> Vec<u8> {
        let mut out = Vec::with_capacity(96);
        if bid <= 0.0 || ask < bid || !bid.is_finite() || !ask.is_finite() {
            enc_u64(&mut out, 1, 0);
            enc_u64(&mut out, 13, 2);
            return out;
        }

        if !symbol.is_empty() && !self.symbol.is_empty() && self.symbol != symbol {
            self.reset_state();
            self.buckets.clear();
        }
        if !symbol.is_empty() {
            self.symbol = symbol.to_string();
        }

        let mid = 0.5 * (bid + ask);
        let spread = (ask - bid).max(1e-6);
        let max_spr = if self.symbol.contains("XAU") { 0.35 } else { self.p.max_spread_usd };
        let slip = if self.symbol.contains("XAU") { 0.05 } else { self.p.est_slip_usd };
        let sl_mult_spr = if self.symbol.contains("XAU") { 4.0 } else { self.p.min_sl_spread_mult };

        if self.last_ts_ms > 0 && ts_ms > self.last_ts_ms + self.p.soft_reset_ms {
            self.reset_state();
        }

        let dt_ratio = if self.last_ts_ms > 0 && ts_ms > self.last_ts_ms {
            (((ts_ms - self.last_ts_ms) as f64) / 1000.0 / self.p.bucket_sec).clamp(0.1, 10.0)
        } else {
            1.0
        };
        self.last_ts_ms = ts_ms;

        if self.bucket_count == 0 {
            self.er_buf.push_back(mid);
            self.atr = spread * 2.0;
            self.prev_close = mid;
            self.kx = mid;
            self.kv = 0.0;
            self.p00 = (self.atr * self.atr).max(1e-6);
            self.p01 = 0.0;
            self.p11 = (self.atr * self.atr * 0.25).max(1e-6);
            self.bucket_count = 1;
            self.push_record(BucketRec { high: mid, low: mid, close: mid, spread, nis: 0.0, dt_ratio: 1.0, ts_ms });
            enc_u64(&mut out, 1, 0);
            enc_f64(&mut out, 7, self.atr);
            enc_u64(&mut out, 11, 0);
            enc_u64(&mut out, 12, self.bucket_count as u64);
            enc_u64(&mut out, 13, 1);
            return out;
        }

        let high = mid.max(self.prev_close);
        let low = mid.min(self.prev_close);

        // 1. Kaufman Efficiency Ratio
        if self.er_buf.len() >= self.p.er_window {
            self.er_buf.pop_front();
        }
        self.er_buf.push_back(mid);
        let er = if self.er_buf.len() >= self.p.er_window {
            let net = (self.er_buf.back().unwrap() - self.er_buf.front().unwrap()).abs();
            let mut tot = 0.0;
            for i in 1..self.er_buf.len() {
                tot += (self.er_buf[i] - self.er_buf[i - 1]).abs();
            }
            if tot > 1e-10 { net / tot } else { 0.0 }
        } else {
            0.0
        };

        // 2. Wilder ATR
        let tr = (high - low).max(spread);
        let alpha = 1.0 / (self.p.atr_period as f64);
        self.atr = self.atr * (1.0 - alpha) + tr * alpha;
        let atr_safe = self.atr.max(spread * 2.0);

        // 3. 2-State Linear Kalman [x, v] (Joseph Form)
        let q_pos = (self.p.q_pos * atr_safe).powi(2) * dt_ratio;
        let q_vel = (self.p.q_vel * atr_safe).powi(2) * dt_ratio;
        let r_var = (self.p.r_mult * spread).powi(2).max(1e-8);

        let x_pred = self.kx + self.kv * dt_ratio;
        let v_pred = self.kv;
        let p00p = self.p00 + 2.0 * dt_ratio * self.p01 + dt_ratio * dt_ratio * self.p11 + q_pos;
        let p01p = self.p01 + dt_ratio * self.p11;
        let p11p = self.p11 + q_vel;

        let innov = mid - x_pred;
        let s_var = p00p + r_var;
        let mut nis = 0.0;
        if s_var > 1e-12 {
            nis = (innov * innov) / s_var;
            let k0 = p00p / s_var;
            let k1 = p01p / s_var;
            self.kx = x_pred + k0 * innov;
            self.kv = v_pred + k1 * innov;

            let ik0 = 1.0 - k0;
            let np00 = (ik0 * ik0 * p00p + k0 * k0 * r_var).max(1e-10);
            let np11 = (k1 * k1 * p00p - 2.0 * k1 * p01p + p11p + k1 * k1 * r_var).max(1e-10);
            let max_cov = (np00 * np11).sqrt() * 0.999;
            self.p00 = np00;
            self.p01 = (-k1 * ik0 * p00p + ik0 * p01p + k0 * k1 * r_var).clamp(-max_cov, max_cov);
            self.p11 = np11;
        }

        // 4. Composite Score
        let v_norm = self.kv / atr_safe;
        let z = (mid - self.kx) / (atr_safe * self.p.z_sigma);
        let z_norm = 1.0 - (z.abs() / self.p.z_max).min(1.0);
        let score = er * v_norm * z_norm;

        self.prev_close = mid;
        self.bucket_count += 1;
        self.push_record(BucketRec { high, low, close: mid, spread, nis, dt_ratio, ts_ms });

        let sl_dist = (atr_safe * self.p.sl_atr_mult).max(spread * sl_mult_spr);
        let tp_dist = sl_dist * self.p.rr_target;
        let cost = spread + slip;
        let b_eff = if tp_dist > cost { (tp_dist - cost) / (sl_dist + cost) } else { 0.0 };

        let warmup_done = (self.bucket_count as usize) >= self.p.warmup;
        let (action, reason) = if !warmup_done {
            (0u64, 1u64)
        } else if spread > max_spr {
            (0, 2)
        } else if self.p.max_nis > 0.0 && nis > self.p.max_nis {
            (0, 3)
        } else if er < self.p.er_min {
            (0, 4)
        } else if score >= self.p.score_min {
            (1, 0) // BUY
        } else if score <= -self.p.score_min {
            (2, 0) // SELL
        } else {
            (0, 5)
        };

        enc_u64(&mut out, 1, action);
        enc_f64(&mut out, 2, score);
        enc_f64(&mut out, 3, er);
        enc_f64(&mut out, 4, v_norm);
        enc_f64(&mut out, 5, z);
        enc_f64(&mut out, 6, nis);
        enc_f64(&mut out, 7, atr_safe);
        enc_f64(&mut out, 8, sl_dist);
        enc_f64(&mut out, 9, tp_dist);
        enc_f64(&mut out, 10, b_eff);
        enc_u64(&mut out, 11, if warmup_done { 1 } else { 0 });
        enc_u64(&mut out, 12, self.bucket_count as u64);
        enc_u64(&mut out, 13, reason);
        out
    }

    fn push_record(&mut self, r: BucketRec) {
        if self.buckets.len() >= MAX_RECORDS {
            self.buckets.pop_front();
        }
        self.buckets.push_back(r);
    }

    fn export_stream(&self) -> Vec<u8> {
        let mut stream = Vec::with_capacity(self.buckets.len() * 64);
        let mut rec = Vec::with_capacity(72);
        for r in &self.buckets {
            rec.clear();
            enc_f64(&mut rec, 1, r.high);
            enc_f64(&mut rec, 2, r.low);
            enc_f64(&mut rec, 3, r.close);
            enc_f64(&mut rec, 4, r.spread);
            enc_f64(&mut rec, 5, r.nis);
            enc_f64(&mut rec, 6, r.dt_ratio);
            enc_u64(&mut rec, 7, r.ts_ms);
            enc_varint(&mut stream, rec.len() as u64);
            stream.extend_from_slice(&rec);
        }
        stream
    }

    fn apply_calibration(&mut self, body: &[u8]) -> bool {
        let fields = match dec_fields(body) {
            Some(f) => f,
            None => return false,
        };
        let mut np = self.p;
        for (k, v) in fields {
            match (k, v) {
                (1, PbVal::F64(x)) if x.is_finite() && x > 0.01 && x < 2.0 => np.q_pos = x,
                (2, PbVal::F64(x)) if x.is_finite() && x > 0.001 && x < 1.0 => np.q_vel = x,
                (3, PbVal::F64(x)) if x.is_finite() && x >= 0.25 && x <= 10.0 => np.r_mult = x,
                (4, PbVal::F64(x)) if x.is_finite() && x >= 0.05 && x <= 0.90 => np.er_min = x,
                (5, PbVal::F64(x)) if x.is_finite() && x >= 0.05 && x <= 2.0 => np.score_min = x,
                (6, PbVal::F64(x)) if x.is_finite() && x >= 0.0 && x <= 50.0 => np.max_nis = x,
                (7, PbVal::F64(x)) if x.is_finite() && x >= 0.5 && x <= 6.0 => np.sl_atr_mult = x,
                (8, PbVal::F64(x)) if x.is_finite() && x >= 1.0 && x <= 5.0 => np.rr_target = x,
                (9, PbVal::Var(e)) => np.epoch = e as u32,
                _ => {}
            }
        }
        self.p = np;
        true
    }
}

// ---- Minimal HTTP/1.1 Server ----
fn read_req(stream: &mut TcpStream) -> Option<(String, String, Option<String>, Vec<u8>)> {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
    let mut buf = Vec::with_capacity(1024);
    let mut tmp = [0u8; 2048];
    let hdr_end = loop {
        if let Some(i) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
            break i;
        }
        if buf.len() > 16_384 {
            return None;
        }
        let n = stream.read(&mut tmp).ok()?;
        if n == 0 {
            return None;
        }
        buf.extend_from_slice(&tmp[..n]);
    };

    let head = std::str::from_utf8(&buf[..hdr_end]).ok()?;
    let mut lines = head.split("\r\n");
    let first = lines.next()?;
    let mut parts = first.split_whitespace();
    let method = parts.next()?.to_string();
    let path = parts.next()?.to_string();

    let mut content_len = 0usize;
    let mut token = None;
    for line in lines {
        if let Some((k, v)) = line.split_once(':') {
            let kl = k.trim().to_ascii_lowercase();
            let vl = v.trim();
            if kl == "content-length" {
                content_len = vl.parse::<usize>().ok()?;
            } else if kl == "x-kec-token" {
                token = Some(vl.to_string());
            }
        }
    }
    if content_len > MAX_BODY {
        return None;
    }

    let mut body = buf[hdr_end + 4..].to_vec();
    while body.len() < content_len {
        let n = stream.read(&mut tmp).ok()?;
        if n == 0 {
            break;
        }
        body.extend_from_slice(&tmp[..n]);
    }
    body.truncate(content_len);
    Some((method, path, token, body))
}

fn write_resp(stream: &mut TcpStream, status: &str, ctype: &str, body: &[u8]) {
    let hdr = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {ctype}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = stream.write_all(hdr.as_bytes());
    let _ = stream.write_all(body);
}

fn handle(mut stream: TcpStream, state: Arc<Mutex<Engine>>, secret: Arc<String>) {
    let (method, path, token, body) = match read_req(&mut stream) {
        Some(r) => r,
        None => return,
    };

    if method == "GET" && path == "/health" {
        let st = state.lock().unwrap();
        let msg = format!(
            "ok sym={} buckets={} epoch={} q_pos={} q_vel={} r_mult={}\n",
            st.symbol, st.buckets.len(), st.p.epoch, st.p.q_pos, st.p.q_vel, st.p.r_mult
        );
        write_resp(&mut stream, "200 OK", "text/plain", msg.as_bytes());
        return;
    }

    if token.as_deref() != Some(secret.as_str()) {
        write_resp(&mut stream, "401 Unauthorized", "text/plain", b"bad token\n");
        return;
    }

    match (method.as_str(), path.as_str()) {
        ("POST", "/tick") => {
            let fields = match dec_fields(&body) {
                Some(f) => f,
                None => {
                    write_resp(&mut stream, "400 Bad Request", "text/plain", b"bad proto\n");
                    return;
                }
            };
            let (mut bid, mut ask, mut ts_ms, mut sym) = (0.0, 0.0, 0u64, "");
            for (k, v) in &fields {
                match (*k, v) {
                    (1, PbVal::F64(x)) => bid = *x,
                    (2, PbVal::F64(x)) => ask = *x,
                    (3, PbVal::Var(t)) => ts_ms = *t,
                    (4, PbVal::Bytes(b)) => sym = std::str::from_utf8(b).unwrap_or(""),
                    _ => {}
                }
            }
            let resp = state.lock().unwrap().process_tick(bid, ask, ts_ms, sym);
            write_resp(&mut stream, "200 OK", "application/x-protobuf", &resp);
        }
        ("GET", "/export.bin") => {
            let resp = state.lock().unwrap().export_stream();
            write_resp(&mut stream, "200 OK", "application/x-protobuf", &resp);
        }
        ("POST", "/calibrate") => {
            let mut st = state.lock().unwrap();
            if st.apply_calibration(&body) {
                let msg = format!("calibrated epoch={} q_pos={} q_vel={} r_mult={}\n",
                                  st.p.epoch, st.p.q_pos, st.p.q_vel, st.p.r_mult);
                write_resp(&mut stream, "200 OK", "text/plain", msg.as_bytes());
            } else {
                write_resp(&mut stream, "400 Bad Request", "text/plain", b"bad cal proto\n");
            }
        }
        ("POST", "/reset") => {
            let mut st = state.lock().unwrap();
            st.reset_state();
            st.buckets.clear();
            write_resp(&mut stream, "200 OK", "text/plain", b"reset ok\n");
        }
        _ => write_resp(&mut stream, "404 Not Found", "text/plain", b"not found\n"),
    }
}

fn main() {
    let secret = env::var("KEC_TOKEN").unwrap_or_else(|_| {
        eprintln!("PERINGATAN: Set env KEC_TOKEN! Jangan pakai default di port publik.");
        "GANTI_TOKEN_ACAK_32_KARAKTER".to_string()
    });
    let port = env::var("PORT").unwrap_or_else(|_| "8080".to_string());
    let addr = format!("127.0.0.1:{port}");
    let listener = TcpListener::bind(&addr).expect("Gagal bind port");
    println!("kec_node aktif di http://{addr} (proto3 zero-dep)");

    let state = Arc::new(Mutex::new(Engine::new(Params::default())));
    let secret = Arc::new(secret);

    for incoming in listener.incoming().flatten() {
        let st = Arc::clone(&state);
        let sc = Arc::clone(&secret);
        thread::spawn(move || handle(incoming, st, sc));
    }
}