# QPark — Sistem Parkir Digital Cerdas (Mobile & Web)

QPark adalah ekosistem parkir digital cerdas berbasis Flutter (Android APK & Web) dan Supabase untuk mengatasi kemacetan pintu keluar (*exit congestion*) serta ketidakpastian sisa slot Mobil, Motor, dan EV Charging pada **Mall, Restoran/Tenant, Gedung Perkantoran, dan Kompleks Komersial**.

- **Web Live (Vercel):** https://q-park-final.vercel.app
- **Unduh APK Android (GitHub Releases):** https://github.com/Rizky-512/QPark-Final/releases/tag/v1.0.0

## Fitur Utama

- **Cek Sisa Slot Real-Time Tanpa Login:** Mode Tamu langsung melihat sisa slot Mobil, Motor, EV Charging, dan promo aktif lintas lokasi.
- **1× Login Google & Auto-Tiket:** Klaim maks. 2 Mobil & 2 Motor (nopol unik global). Begitu petugas mencatat masuk, tiket otomatis muncul di HP pengendara tanpa karcis kertas.
- **OCR Plat Nomor On-Device (Masuk & Tracking Keluar Tanpa Palang):** Petugas memfoto plat nomor secara lokal (Google ML Kit, gratis tanpa API AI) untuk masuk maupun **Tracking Plat Keluar (Free-Flow)** sehingga slot otomatis bertambah `+1` tanpa antre QR keluar.
- **Pembayaran Anti-Macet 3 Jalur + Struk PDF:** Mendukung **Dompet QPark / QRIS**, **Kasir Tenant** (validasi belanja → Gratis Parkir / Gratis Charge EV), dan **Bayar Nanti (limit Rp25.000)** dengan 4 lapis pengaman (wajib no. HP aktif, maks. 1 tagihan berjalan, auto-debit otomatis saat Top Up, dan tenggat 1×24 jam + *auto-block* di layar masuk petugas).
- **Machine Learning & AI API (Menu Analisis Pengelola):** Prediksi okupansi 30 menit ke depan menggunakan **Regresi Linear (OLS)** & **Regresi Logistik** yang dilatih dari data historis Supabase, dilengkapi tombol **Jelaskan dengan AI** (Supabase Edge Function + Google Gemini).

## Jalankan tanpa IDE

1. Ekstrak seluruh ZIP ke folder biasa.
2. Pasang Python **3.10+** dan pastikan perintah `py` atau `python` tersedia.
3. Buka **`buka_web.bat`**. Biarkan terminal terbuka.
4. Browser membuka `http://localhost:7357`. Halaman pertama menampilkan sisa slot Mobil, Motor, dan EV tanpa login.
5. Pilih **Login admin / petugas** untuk masuk menggunakan akun demo berikut.

| Peran | Username | Password awal |
|---|---|---|
| Admin / Pengelola | `admin` | `admin123` |
| Petugas / Kasir | `petugas` | `petugas123` |
| Pengendara | Login Google 1× / Demo | Pilih tombol Login |

Password awal ini merupakan akun demo untuk prototipe. Admin dapat mengubah password melalui **Kelola → Ubah akun**. Paket menyertakan build web terbaru di `rilis/web`. Linux/macOS: `python3 scripts/launch.py --open`. Port alternatif: `py -3 scripts/launch.py --port 7360 --open`.

## Fitur setiap peran

| Peran | Fitur |
|---|---|
| Tamu (Tanpa Login) | Cek sisa slot Mobil, Motor, EV Charging, dan promo aktif real-time |
| Pengendara | 1× Login Google, klaim nopol unik (maks. 2 Mobil & 2 Motor), Auto-Tiket, Dompet QPark, Bayar Nanti (4 pengaman), Booking EV plat biru, Simulasi Keluar (tanpa QR keluar), Bukti Transaksi PDF |
| Petugas & Kasir | Catat masuk via OCR foto plat nomor on-device (dengan auto-block tunggakan >24 jam), **Tracking Plat Keluar (OCR / Simulasi Slot +1)**, Mode Kasir Tenant (validasi promo belanja), Bayar tunai/manual, seluruh riwayat |
| Pengelola / Admin | Semua fitur petugas; atur tarif/kapasitas/promo time-gated; kelola akun staf; Poster QR PDF tenant (opsional); serta menu **Analisis** (ML Regresi Linear & Logistik + AI Gemini) |

## Alur Singkat Penggunaan (End-to-End Free-Flow)

1. **Masuk:** Petugas login (`petugas / petugas123`), buka menu **Masuk**, foto plat nomor dengan **OCR on-device** (atau ketik manual), lalu konfirmasi. Sisa slot otomatis berkurang dan **Auto-Tiket** langsung muncul di HP pengendara.
2. **Bayar / Validasi:** Pengendara membayar lewat **Dompet QPark**, **Kasir Tenant** (menu **Keluar → Kasir**), atau memilih **Bayar Nanti** (limit Rp25.000, tenggat 1×24 jam). Status berubah menjadi **Siap keluar · Tanpa QR**.
3. **Tracking Keluar (Tanpa Palang · Slot +1):** Saat kendaraan keluar, petugas membuka **Keluar → Tracking plat** untuk memfoto plat keluar (OCR) atau klik **Simulasi Keluar (Slot +1)** (pengendara juga dapat menekan **Simulasi Sudah Keluar** untuk demo mandiri). Status menjadi `COMPLETED`, slot otomatis `+1`, **Struk PDF** siap diunduh, dan riwayat langsung memperbarui analitik ML + AI.

Pembayaran QRIS, Dompet QPark, dan deteksi keluar bersifat **simulasi prototipe** tanpa perpindahan uang nyata.

## Tarif dan kapasitas awal

- Mobil: **Rp7.000/jam**; Motor: **Rp2.000/jam**.
- Jumlah jam penuh dibulatkan ke bawah, minimum satu jam: 40 menit = 1 jam; 1 jam 40 menit = 1 jam; tepat 2 jam = 2 jam.
- Kapasitas awal **10 Mobil dan 10 Motor**. Setiap kategori memiliki kuota sendiri; kategori yang penuh tidak menghalangi kategori lain.
- Admin dapat mengubah tarif dan kapasitas Mobil/Motor secara terpisah. Kapasitas tidak boleh kurang dari jumlah kendaraan aktif pada kategori tersebut. Tarif tersimpan ketika kendaraan masuk; perubahan tarif tidak mengubah sesi aktif secara retroaktif.
- Snapshot tagihan dasar berlaku 5 menit.
- Pembayaran berhasil memberi 15 menit; lewat batas dikenakan tambahan satu jam sesuai tarif sesi. Pelunasan tambahan memberi 15 menit baru; tagihan tambahan yang belum lunas tidak menumpuk.
- Izin petugas berlaku 120 detik. Pembayaran manual langsung memberikan izin setelah verifikasi. Kapasitas tetap terpakai sampai kendaraan lewat; batal/kedaluwarsa izin tidak menghapus sesi atau pembayaran.

## Memakai data versi sebelumnya

Database pusat tetap `data/qpark_server_v3.db` agar data v3 dapat dilanjutkan. Untuk pindah ke folder ZIP baru: hentikan server, buat backup, lalu salin **folder `data`** dari proyek v3 ke folder proyek baru sebelum dijalankan.

Migrasi v4 menambahkan peran, jenis kendaraan, tarif sesi, dan rincian metode pembayaran. Sesi lama tetap Mobil dengan tarif Rp7.000. Transaksi tidak dihapus. Pada migrasi v4 pertama, akun bernama `admin` dan `petugas` disetel sesuai password awal di tabel di atas; sesi login lama kedua akun dicabut. Setelah itu, restart tidak mereset password yang sudah diubah admin.

Backup: `py -3 scripts/backup_database.py data/qpark_server_v3.db backup/qpark.db`. Database v2 berbasis transaksi tunai tidak otomatis diubah menjadi sesi v3/v4. Utilitas `scripts/import_legacy.py` tetap tersedia untuk arsip transaksi lama.

## Akses dari HP atau perangkat lain

Semua klien harus menuju server yang sama. Untuk demo Wi-Fi/LAN: `py -3 -m server.app --host 0.0.0.0`, lalu buka `http://IP_KOMPUTER:7357` dari HP. Browser kamera memerlukan localhost atau HTTPS; pada HTTP LAN gunakan input manual/foto uji/token bantuan. Akses dari rumah melalui jaringan berbeda memerlukan server HTTPS yang dapat dijangkau; paket tidak membuat tunnel publik otomatis.

## Development dan pengujian

```sh
flutter pub get
flutter analyze
flutter test
python -m unittest discover -s server/tests -v
python scripts/build_release.py
```

Pada Windows, `jalankan_web.bat`, `jalankan_android.bat`, dan `buka_web.bat` otomatis mencari Flutter di PATH, `FLUTTER_ROOT`, lalu `%USERPROFILE%\development\flutter`. Jadi instalasi standar pada `C:\Users\NAMA\development\flutter` tidak perlu ditambahkan ke PATH terlebih dahulu.

Untuk mengaktifkan Supabase, salin `dart_defines.example.json` menjadi `dart_defines.json`, isi URL dan publishable key, lalu tambahkan `--dart-define-from-file=dart_defines.json` pada perintah run/build. Konfigurasi Google Cloud, redirect URL, skema database, dan checklist produksi dijelaskan di [docs/SUPABASE_MIGRASI.md](docs/SUPABASE_MIGRASI.md).

Analisis Parkir kini menampilkan prediksi supervised learning 30 menit, ringkasan sederhana, dan pie chart motor/mobil. Tombol **Jelaskan dengan AI** memakai Gemini untuk menjelaskan keluaran regresi. Masukkan `GEMINI_API_KEY` dan `GEMINI_MODEL` di **Supabase → Edge Functions → Secrets**, lalu pasang migrasi dan deploy function sesuai [panduan langkah demi langkah](docs/PREDIKSI_PARKIR.md). Regresi tetap bekerja tanpa Gemini. Vercel melayani hasil build di `rilis/web`.

Backend menggunakan pustaka standar Python dan SQLite. Build web menyalin renderer, font lokal, dan pustaka pemindai QR.

Android: jalankan server kemudian `flutter run --dart-define=API_BASE_URL=http://10.0.2.2:7357` untuk emulator. APK release memakai alamat server HTTPS: `flutter build apk --release --dart-define=API_BASE_URL=https://ALAMAT_SERVER`. SDK Android diperlukan; APK tidak disertakan. iOS memerlukan macOS/Xcode/signing.

Untuk APK dengan backend Supabase, gunakan `flutter build apk --debug --dart-define-from-file=dart_defines.json`. Hasilnya berada di `build/app/outputs/flutter-apk/app-debug.apk`; konfigurasi lokal tidak perlu dimasukkan ke Git. Ini APK pengujian, bukan paket bertanda tangan untuk distribusi Play Store.

Jika build Android berhenti pada `compileDebugJavaWithJavac` dengan pesan `Cannot query the value of this provider because it has no value available`, jalankan `flutter doctor -v` terlebih dahulu. Pada komputer pengembangan QPark, SDK Platform 36 tercatat terpasang tetapi `platforms/android-36/android.jar` dan `core-for-system-modules.jar` hilang. Memasang ulang platform SDK memulihkan berkas tersebut. Periksa kelengkapan SDK sebelum mengganti versi Gradle atau Kotlin. Gunakan Android Studio SDK Manager untuk memasang ulang **Android SDK Platform 36**, atau pindahkan instalasi platform yang tidak lengkap ke cadangan di luar direktori SDK lalu jalankan `sdkmanager "platforms;android-36"` dari Android SDK Command-line Tools. Jangan menghapus seluruh SDK atau data aplikasi untuk memperbaiki paket platform ini.

`docs/PERUBAHAN_V4.md` menjelaskan perubahan kebutuhan terhadap SRS sebelumnya. Prototipe Flet dan dokumentasi v2/v3 telah dikeluarkan dari versi aktif; arsipnya tetap tersedia di [riwayat GitHub sebelum perapian](https://github.com/Rizky-512/QPark-Final/tree/f71d823).

Smoke test browser opsional untuk developer: pasang Node.js dan Playwright (`npm install --no-save playwright` serta `npx playwright install chromium`), lalu `node scripts/browser_smoke.cjs`. Tes memakai database sementara dan port 7367; `PYTHON`, `QPARK_TEST_PORT`, dan `PLAYWRIGHT_CHROMIUM_EXECUTABLE` dapat dikonfigurasi. Node/Playwright tidak diperlukan untuk menjalankan aplikasi biasa.

## Kebersihan repository

Kode pengujian tetap disimpan di `test`, `server/tests`, dan `supabase/tests`. Simpan log, screenshot, dan hasil pengujian baru di `build/` atau sebagai artifact CI, bukan di Git. Laporan hasil uji historis dan manifest paket lama telah dihapus; riwayatnya tetap tersedia di Git. `rilis/source_manifest.json` tetap diperlukan untuk mencocokkan build web dengan source.

Folder `rilis/web` diperlukan oleh Vercel dan launcher lokal. Pengurangan ukuran lebih lanjut memerlukan pemindahan build web ke CI dan distribusi hasil build sebagai artifact, sebelum folder ini dapat dikeluarkan dari Git. Menghapus laporan tidak mengubah ukuran APK; hasil pengujian tidak dibundel ke aplikasi.
