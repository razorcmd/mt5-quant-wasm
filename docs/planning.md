# Rencana proyek MT5 Quant Wasm

## Sasaran dan batas yang disepakati

Menyiapkan sistem riset trading berbasis browser dengan core Rust/WebAssembly, dashboard ringan, riset historis opsional di Colab/Jupyter, dan jalur menuju integrasi MT5 yang baru dipertimbangkan setelah validasi.

- GitHub Codespaces direncanakan sebagai IDE/toolchain utama; Colab/Jupyter untuk eksperimen notebook.
- Tidak memasang toolchain pengembangan ke laptop pinjaman. MT5 adalah satu-satunya aplikasi lokal yang direncanakan.
- Repo privat `razorcmd/mt5-quant-wasm` terverifikasi ada, tetapi masih kosong. Scaffold belum masuk ke branch remote; Codespace belum dibuat oleh sesi ini dan status Codespace lain tidak dapat diperiksa.
- Scaffold saat ini hanya kalkulator input manual dan library analitik. Belum ada feed harga, generator sinyal, backtester, EA, konektor, maupun order.
- Win rate >97% dan “profit besar” adalah hipotesis pengguna untuk diuji, bukan janji, kriteria yang bisa dipastikan, atau dasar untuk memaksa parameter.

## Metrik dan batas rancangan

Angka di bawah adalah target desain dari spesifikasi awal, bukan hasil terukur atau rekomendasi bahwa risiko tersebut aman. Evaluasi menggunakan metrik bersih setelah biaya.

| Metrik | Target desain | Batas / tindakan rancangan |
|---|---:|---|
| Expectancy bersih | `> 0.25 R/trade` | Gerbang minimum awal `> 0.10 R`; hasil `<=0.10 R` belum lolos ke tahap berikut, walau masih positif |
| Profit factor | `>= 1.75` | Minimum `1.50`; dihitung dari laba kotor bersih biaya dibagi nilai absolut rugi kotor |
| Win rate | Spesifikasi awal `45–58%` | `40%` hanya dapat dipertimbangkan bersama rata-rata reward:risk `>= 2:1`; angka `>97%` dicatat terpisah sebagai hipotesis, tidak dikejar dengan menyembunyikan tail loss |
| Maximum drawdown | Target `< 8%` | Pada `8%` perlu review/kurangi risiko; `12%` adalah hard-stop rancangan untuk menghentikan entry baru dan meminta review |
| Risiko per trade | Quarter-Kelly | Hitung `f* = p - (1-p)/b`, `b = rata-rata win / rata-rata loss`; fractional size `0.25 * max(0, f*)`, dibatasi maksimum risiko stop-loss sebesar `1.0%` ekuitas per trade |
| Risk of ruin | Circuit breaker rancangan `1.0%` | Jangan aktifkan gate ini sampai tersedia model account-level yang dikalibrasi dan divalidasi; fungsi saat ini hanya model gambler's ruin unit-setara |

`R` berarti risiko awal trade yang terdefinisi oleh stop, bukan pip atau nominal universal. Interpretasi aman untuk spesifikasi “fixed fractional 1%” adalah batas maksimum risiko stop per trade, bukan minimum yang wajib dipertaruhkan; bila Quarter-Kelly lebih kecil, gunakan ukuran lebih kecil. Ketika model probabilitas tidak terkalibrasi, expectancy tidak positif, data basi, stop tidak dapat dihitung, atau parameter tidak valid, perilaku rancangan adalah tidak membuka posisi. Batas persentase drawdown perlu didefinisikan konsisten dari puncak equity/balance dan belum diterapkan di kode.

Win rate tinggi tidak otomatis berarti menguntungkan. Contoh, 97% trade yang menang kecil dapat tetap kalah jika 3% loss besar. Laporkan distribusi return dan tail loss serta interval ketidakpastian; jangan hanya menampilkan win rate. Target di atas adalah gerbang evaluasi yang diusulkan, bukan bukti sistem memenuhi target tersebut.

## Rencana backtest dan validasi

1. **Spesifikasi data:** dokumentasikan simbol, zona waktu, timeframe, sumber, satuan harga, kontrak/tick value, volume, bid/ask, spread, sesi, swap, dan perubahan jam pasar. Audit duplikasi, gap, bar/tick rusak, serta keselarasan timestamp. Samarkan identifier akun.
2. **Pemisahan waktu:** bagi data secara kronologis menjadi development, validation, dan test final yang tidak disentuh. Tentukan tanggal/batas dan kecukupan sampel sebelum tuning; jangan shuffle time-series. Gunakan anchored/rolling walk-forward untuk mengukur stabilitas lintas rezim.
3. **Anti-leakage:** Q/R Kalman dan semua ambang hanya dipelajari dari bagian development/training; pilihan final dibuat di validation. Freeze strategi sebelum membuka test final. Jangan memilih parameter berdasarkan hasil test atau mengintip candle/tick masa depan.
4. **Eksekusi realistis:** hitung entry/exit pada bid/ask yang dapat dieksekusi; masukkan spread variabel, komisi, swap, slippage, latency, gap, order rejection/partial fill, batas volume, stop distance, dan asumsi fill konservatif. Simulasikan aturan broker untuk XAUUSD dan BTCUSD secara terpisah.
5. **Laporan:** tampilkan jumlah trade dan periode, expectancy bersih `p*avg_win_R - (1-p)*avg_loss_R`, profit factor, win rate dengan interval kepercayaan (misalnya Wilson), mean/median return, reward:risk, Sharpe pada return periodik bersih dengan annualisasi yang dijelaskan, max drawdown peak-to-trough, exposure, serta biaya. Sertakan confidence interval/bootstrap dan jangan menganggap trade saling independen tanpa alasan.
6. **Robustness:** lakukan walk-forward, sensitivitas parameter, subperiode/regime check, dan block bootstrap/Monte Carlo yang mempertahankan dependensi waktu sejauh mungkin. Stress spread/slippage/gap, urutan loss, serta perubahan volatilitas. Risk-of-ruin account-level hanya boleh dilaporkan bila asumsi sizing dan dependensi dimodelkan; jelaskan keterbatasannya.
7. **Keputusan:** hasil di bawah ambang, interval yang mencakup expectancy nol, sampel tidak cukup, atau sensitivitas ekstrem berarti belum tervalidasi—bukan alasan menaikkan leverage. Simpan konfigurasi, versi data, seed, dan hasil agar run dapat direproduksi.

Tidak ada ukuran sampel atau panjang data universal yang menjamin hasil. Tetapkan minimum efektif dan aturan stop sebelum membuka test set. Tes demo 48 jam hanya uji operasional awal, bukan validasi statistik atau bukti win rate/profit berkelanjutan.

## Modul dan kontrak arsitektur

```text
.devcontainer/         Blueprint Codespaces; toolchain dan extension
engine-wasm/           Library Rust; statistik, Kalman, sizing, risk
web-dashboard/         UI browser; nanti pemuatan Wasm dan visualisasi
mt5-bridge/            Dokumen/protokol EA; belum ada connector atau order code
research/              Notebook dan metadata riset; data market tidak masuk Git
docs/                  Rencana, arsitektur, operasi, validasi
```

Tahap lanjut dapat memecah `engine-wasm/src/lib.rs` menjadi `kalman`, `statistics`, `sizing`, `ruin`, dan `ffi` setelah API stabil. Pisahkan tipe input OHLC/tick dari output statistik. Jangan gabungkan kalkulasi inti dengan transport atau order execution.

Transport browser–MT5 belum dipilih: browser tidak dapat menerima koneksi lokal seperti server, dan MT5 desktop bukan API browser. Sebelum bridge, pilih eksplisit apakah EA MQL5 membaca endpoint lokal/remote yang diizinkan atau memakai jalur lain; definisikan autentikasi, origin/CORS, freshness/sequence ID, duplicate prevention, timeout, retry, broker constraints, dan fail-closed behavior. Jangan simpan secret broker di frontend Wasm, repo, notebook, atau Codespaces logs.

## Tahapan operasional

1. **Workspace:** repo privat + Codespace ketika akses tersedia; verifikasi kuota akun sebelum menyalakan VM. Workspace cloud belum aktif saat ini. Tidak ada Copilot skill global/repo; hanya toolchain dan extension yang direncanakan.
2. **Engine/dashboard:** jalankan native test, build target Wasm, periksa ekspor ABI di browser, serve lewat HTTP Codespaces, dan uji angka kalkulator terhadap contoh terhitung independen.
3. **Data/backtest:** impor dataset yang diizinkan, bersihkan data, tetapkan split, jalankan seluruh biaya dan validasi di atas; arsipkan laporan dan konfigurasi.
4. **Bridge demo:** implementasi terpisah hanya setelah protokol disetujui. Jalankan di akun demo, mulai dengan observasi/no-order; setelah itu uji reject/stale-feed/disconnect/duplicate dan circuit breaker. Minimal 48 jam operasional adalah smoke test saja.
5. **Live gate (belum diimplementasikan):** review manusia atas hasil out-of-sample dan demo, semua batas risiko serta perilaku fail-closed aktif, persetujuan eksplisit operator, dan tombol disable. Tidak ada auto-unlock karena skor atau win-rate tertentu.

## Status dan keterbatasan yang harus dipertahankan

- Repo privat terverifikasi ada tetapi kosong. Commit/upload scaffold diblokir oleh runtime; tidak dicoba lewat jalur alternatif. Pengecekan Codespace mendapat HTTP 403 dari integrasi GitHub.
- Scaffold tersimpan sebagai arsip pada sesi ini dan salinan kerja lokal; belum berada di remote GitHub.
- Build WebAssembly belum tervalidasi: target `wasm32-unknown-unknown` belum terpasang dan permintaan instalasinya ditolak. Native Rust test/lint tidak membuktikan build Wasm atau jalannya ABI di browser.
- Codespaces free quota tergantung akun/aturan saat ini. Browser guest/private tidak menjamin penghapusan semua jejak OS/jaringan di perangkat pinjaman.
