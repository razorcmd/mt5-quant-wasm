# Arsitektur sistem dan validasi

## Alur data yang dituju

1. Data historis OHLC/tick MT5 yang berizin diekspor dengan timestamp, simbol, bid/ask, dan spesifikasi kontrak.
2. Notebook opsional memvalidasi data dan menyiapkan analisis; parameter tidak boleh dihitung memakai data masa depan.
3. Core Rust memproses estimasi/analitik dan dikompilasi ke Wasm untuk browser.
4. Dashboard menampilkan kalkulasi dan hasil riset, bukan koneksi broker.
5. Bridge MT5 demo baru dirancang setelah backtest dan protokol komunikasi disetujui. Tidak ada EA, konektor, sinyal, atau order pada scaffold ini.

Browser tidak dapat membuka listener seperti server lokal. Wasm di halaman browser tidak dapat langsung mengirim order ke terminal MT5 desktop. Integrasi nanti memerlukan komponen/endpoint yang eksplisit, diizinkan, dan diautentikasi; batas ini tidak boleh ditutupi dengan menganggap WebSocket lokal sudah tersedia.

## Batas modul

| Modul | Tanggung jawab | Status scaffold |
|---|---|---|
| `engine-wasm` | Fungsi numerik deterministik dan validasi input; tidak mengakses jaringan, akun, atau broker | Implementasi Kalman 1D, z-score, expectancy, fractional Kelly, dan ruin unit-setara pada satu file Rust; native tests tersedia |
| `web-dashboard` | Input asumsi manual, panggil fungsi Wasm, tampilkan hasil dan error | Kalkulator statistik sederhana; belum ada import CSV/feed harga dan belum diuji dengan Wasm build |
| `research` | Notebook/data dictionary, split waktu, backtest, robustness, laporan | README saja; backtester belum ada |
| `mt5-bridge` | Protocol/EA dan eksekusi setelah batas keamanan disetujui | README desain saja; tidak ada file executable |
| `.devcontainer` | Provision toolchain Codespaces dan editor browser | Konfigurasi awal; Codespace belum dibuat |

Saat core berkembang, pecah menjadi `kalman`, `statistics`, `sizing`, `ruin`, `types`, dan `ffi`. API numerik sebaiknya menerima nilai/record tervalidasi dan mengembalikan hasil eksplisit. ABI Wasm mengembalikan NaN untuk input FFI yang tidak valid; pemanggil wajib memeriksa `Number.isFinite`, menampilkan error, dan tidak mengubahnya menjadi sinyal/order.

## Definisi metrik

Dengan `p` probabilitas trade menang, `q=1-p`, `W` rata-rata hasil menang dalam R, `L` nilai absolut rata-rata hasil kalah dalam R:

- Expectancy bersih: `E[R] = p*W - q*L`, setelah spread, komisi, swap, dan slippage dialokasikan per trade.
- Profit factor: `sum(net profit of winning trades) / abs(sum(net loss of losing trades))`. Jika tidak ada kerugian dalam sampel, PF tidak terdefinisi stabil dan tidak boleh dipresentasikan sebagai tak terhingga tanpa konteks.
- Win rate: `jumlah trade bersih positif / seluruh trade ditutup`. Laporkan bersama jumlah sampel, definisi break-even, dan interval kepercayaan.
- Reward:risk rata-rata: `W/L` dengan `L>0`; bukan rasio target stop yang diasumsikan.
- Maximum drawdown: maksimum `(peak equity - subsequent trough) / peak equity` pada kurva equity mark-to-market dengan biaya/posisi terbuka dijelaskan.
- Sharpe: rata-rata excess return periodik bersih dibagi simpangan baku periodik; sebutkan frekuensi dan metode annualisasi. Sharpe tidak mengatasi tail risk/non-stationarity.

Angka target dan gerbang ada di [`planning.md`](planning.md). Itu target desain, bukan hasil aktual atau jaminan.

## Rumus dan batas model

### Kalman 1D

Untuk model level statis:

```text
x_pred = x_prev
P_pred = P_prev + Q
K      = P_pred / (P_pred + R)
x_new  = x_pred + K * (z - x_pred)
P_new  = (1 - K) * P_pred
```

Q/R adalah asumsi noise, bukan parameter “optimal” universal. Estimasi Q/R hanya dari data development dan diuji di periode berikutnya. Perubahan regime serta microstructure tidak otomatis dihapus Kalman.

### Z-score

`z = (value - mean) / standard_deviation`; perlu definisi jendela, mean/std hanya dari informasi yang tersedia pada waktu t, serta penanganan std nol. Z-score bukan bukti reversal atau sinyal entry dengan probabilitas tertentu.

### Kelly fraksional

Dengan `b=W/L`, `f* = p - (1-p)/b`; Quarter-Kelly `0.25 * max(0,f*)`. Desain awal membatasi risiko nominal pada stop-loss hingga maksimum 1% equity per trade: `risk_fraction = min(quarter_kelly, 0.01)`. Ini hanya bermakna bila p/b stabil dan terkalibrasi; Kelly penuh/parsial tidak melindungi dari estimasi salah, gap, korelasi, atau loss di luar stop.

### Risk of ruin

Library menyediakan probabilitas hit zero sebelum batas target untuk game ±1 unit independen dengan p konstan. Itu bukan model account-level trading dan tidak memperhitungkan payoff asimetris, compound sizing, spread, korelasi, tail/gap, atau perubahan regime. Karena itu target circuit breaker 1% tidak memakai fungsi sederhana ini sebagai otoritas; perlu simulasi account-level dengan trade returns net, aturan sizing, urutan loss, dependensi dan stress test, lalu review kalibrasi.

## Backtest yang dapat diaudit

- Data tidak diacak: development → validation → test final out-of-sample (OOS) yang terkunci. Dokumentasikan timestamp boundaries, versi dataset, script, parameter, dan seed.
- Hitung Q/R, indikator, normalisasi, dan parameter hanya dari masa lalu. Pastikan order pada bar t tidak memakai high/low/close yang baru diketahui setelah entry.
- Simulasikan entry/exit menggunakan bid/ask; masukkan spread variabel, komisi, swap, slippage, latency, gap, partial/rejected order, volume/stop constraints broker.
- Laporkan gross dan net metrics, trade count, durasi, exposure, confidence interval, subperiode, serta baseline sederhana. Jangan menyimpulkan win rate tinggi dari sampel kecil.
- Lakukan anchored/rolling walk-forward dan parameter perturbation. Monte Carlo gunakan block resampling atau metode yang mempertahankan dependensi; random shuffle trade saja dapat meremehkan risiko.
- Gagal pada ambang, data kurang, interval expectancy meliputi nol, atau hasil berubah tajam saat biaya/parameter sedikit berubah berarti strategi belum tervalidasi.

Tes demo minimal 48 jam menguji operasi, bukan signifikansi statistik. Sebelum live perlu bukti OOS yang dapat direproduksi, demo yang stabil, circuit breakers diuji, dan persetujuan operator. Tak satu pun menetapkan atau menjanjikan win rate >97%.

## Kegagalan dan fail-closed yang wajib dirancang untuk bridge

Tolak/disable entry pada harga stale, timestamp/sequence mundur, data malformed/non-finite, Wasm gagal, endpoint/auth gagal, spread/slippage di atas batas, market closed, broker reject, sizing/SL tidak dapat dihitung, equity/dd limit tercapai, atau posisi/permintaan duplikat. Setiap reject dan trip circuit breaker harus terlihat di log tanpa kredensial. Recovery tidak boleh otomatis mengirim order tertunda.
