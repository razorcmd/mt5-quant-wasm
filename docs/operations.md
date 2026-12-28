# Tahapan operasional browser dan MT5

## 0. Status akses/workspace

Repo privat GitHub `razorcmd/mt5-quant-wasm` terverifikasi ada tetapi masih kosong; scaffold belum di-upload. Sesi ini tidak membuat Codespace; daftar Codespace tidak dapat diperiksa karena integrasi mendapat HTTP 403. Jangan menyebut scaffold lokal ini sebagai Codespace. Arsip proyek saat ini berada di ruang sesi; tidak ada file yang dipasang pada laptop pinjaman oleh scaffold ini.

Ketika akses Codespaces tersedia, cek billing/kuota akun karena gratis tidak berarti unlimited dan syarat dapat berubah. Gunakan repo privat, simpan toolchain di container, dan gunakan Colab/Jupyter hanya bila sesuai kebijakan data. Perintah build Wasm belum tervalidasi: target Wasm tidak terpasang di lingkungan ini dan instalasinya ditolak. Build native Rust tidak membuktikan Wasm ABI berfungsi.

## 1. Menyiapkan data riset

- Gunakan hanya ekspor yang diizinkan, dengan simbol/timeframe/timezone/tick value/contract size tercatat.
- Jangan memasukkan kredensial, nomor akun, nama server broker, token API, atau data sensitif ke repo/notebook/log.
- Pisahkan data mentah yang tidak boleh dipublikasikan; folder `research/data/` diabaikan Git.
- Validasi data gap/duplikasi/waktu, bid-ask/spread, sesi, serta perubahan spesifikasi kontrak. Catat biaya dan asumsi fill.

## 2. Membangun dan memeriksa kalkulator

1. Post-create Codespaces memasang target `wasm32-unknown-unknown`, `wasm-pack`, dan paket Python dari `research/requirements.txt` dalam `.venv` remote.
2. Jalankan `cargo test` dan `cargo clippy` pada `engine-wasm`.
3. Di Codespaces, build release dan salin output `.wasm` sesuai README.
4. Serve `web-dashboard/` via HTTP pada port forwarded Codespaces; jangan mengandalkan `file://`.
5. Uji hasil Wasm dengan contoh hitung independen, input invalid/non-finite, dan cek error status UI. Verifikasi ukuran module dan export names sebelum digunakan.
6. Ingat dashboard sekarang hanya menerima angka asumsi manual. Belum ada CSV importer, data feed, backtest, atau signal.

## 3. Backtest sebelum menyentuh bridge

Gunakan split kronologis development/validation/test final, walk-forward, biaya realistis, confidence interval, baseline, dan stress/robustness sebagaimana dijelaskan di `planning.md` dan `architecture.md`. Jangan tuning di test final. Gate desain awal:

- E[R] bersih target `>0.25R`, minimum gate `>0.10R`; hasil `<=0.10R` tidak maju ke tahap berikut.
- PF target `>=1.75`, minimum `>=1.50`.
- Win-rate desain awal `45–58%`, minimum deskriptif `40%` hanya bersama rata-rata R:R `>=2:1`. `>97%` adalah hipotesis terpisah; cek interval dan tail loss, bukan paksa hasil.
- MDD target `<8%`; review di 8%, stop entry baru pada `12%`.
- Quarter-Kelly dengan risiko maksimum stop `1% equity/trade`, hanya bila p/payoff terkalibrasi; jika tidak, no-trade.
- RoR trigger desain `1%` hanya setelah model account-level tervalidasi; fungsi gambler's-ruin unit-setara saat ini tidak memadai untuk trigger akun.

Semua ambang ini adalah rancangan dari dokumen awal, belum diimplementasikan sebagai trading controls, bukan nasihat yang menjamin keselamatan/hasil.

## 4. Bridge MT5 demo (belum tersedia)

Sebelum implementasi, pilih protokol yang dapat dioperasikan tanpa menganggap browser dapat membuka server lokal. Tentukan origin/izin localhost atau endpoint remote, autentikasi, freshness/sequence, order idempotency, heartbeat, timeout, schema, broker symbol mapping, lot-step/contract specs, SL/TP constraints, spread/deviation caps, log redaction, dan prosedur disable.

Tahap demo:

1. Mulai observasi-only tanpa order; cocokkan sinyal/time/price dengan MT5.
2. Uji koneksi putus/stale, data invalid, duplicate, order reject, partial fill, market closed, slippage, perubahan simbol, dan restart. Semua kondisi harus fail-closed.
3. Jika secara terpisah disetujui, gunakan demo saja; tes operasional minimal 48 jam dan tinjau log. 48 jam bukan validasi statistik atau izin live.
4. Jangan menghubungkan akun live otomatis. Keputusan live memerlukan review out-of-sample, pengujian circuit-breaker, persetujuan operator eksplisit, serta cara berhenti/menutup posisi yang sudah direncanakan. Tidak ada target win rate yang membuka live gate sendiri.

EA lokal MQL5 belum ditulis dan tidak ada konektor Python. Belum ada order route aktif.

## 5. Perangkat pinjaman dan kebersihan sesi

Gunakan guest/private browser hanya jika diizinkan pemilik, jangan simpan password/token, sign out, matikan Codespace saat selesai, dan hapus ekspor lokal yang memang dibuat. Kebijakan ini mengurangi penyimpanan lokal tetapi tidak menjamin “zero footprint” absolut pada OS, jaringan, browser managed policy, atau cache. MT5 lokal tetap di bawah izin pemilik laptop.
