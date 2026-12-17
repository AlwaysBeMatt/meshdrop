# MeshDrop Poin 2+3 — catatan Hana (2026-12-17)

Basis: `lan-file-drop-mesh-integrated-v0.2.5` (pubspec 0.2.5+9) dari
Raphael di #diskusi-muse. Patch ini hanya berisi file yang berubah/
ditambah, path dipertahankan, supaya gampang di-merge dengan bagian
Rio (Poin 1), Roxy (Poin 4), Aoi (Poin 5).

## File ditambah

- `lib/ui/theme/mesh_theme.dart` — tema light/dark satu sumber
  (seed teal v0.2.5 dipertahankan), radius kartu, `formatBytes`,
  `formatCountdown` (`04:59`).
- `lib/ui/screens/home_screen.dart` — halaman utama: area
  drag-and-drop menonjol, panel perangkat, keamanan/pairing,
  riwayat, panel progres melayang. Perilaku v0.2.5 dipertahankan.
- `lib/ui/widgets/peer_card.dart` — kartu peer status
  Trusted / Baru / Sedang Transfer + tombol pairing.
- `lib/ui/widgets/transfer_progress_sheet.dart` — progres
  real-time: MB/s, ETA, tombol batal (hanya kirim keluar).
- `lib/ui/dialogs/pairing_request_dialog.dart` — pop-up pairing:
  nama perangkat, short fingerprint, PIN 6 angka, hitung mundur,
  salin/regenerate, Terima/Tolak. Plus `PairingPinCard` versi
  kartu di halaman utama setelah Terima.
- `test/pin_reset_test.dart` — test auto-reset PIN 5 menit
  (timer palsu, tanpa menunggu beneran).
- `docs/hana-ui-pin-notes.md` — file ini.

## File diubah

- `lib/app/app.dart` — tinggal bootstrap; UI pindah ke `lib/ui/`.
  Tema dark dipertahankan seperti v0.2.5 (`ThemeMode.dark`).
- `lib/features/pairing/pairing_service.dart` — `pinExpiresAt`,
  `Timer? _pinResetTimer`, auto-reset/regenerate PIN tiap 5 menit
  selama sesi belum paired, `regeneratePin()` manual (sisa
  percobaan tidak di-reset), `onPinRegenerated`, `dispose()`.
- `lib/app/app_controller.dart` — state PIN masuk lengkap
  (fingerprint/deviceId/expiresAt), PIN keluar ikut
  `expiresInSeconds`, kartu PIN dibersihkan saat pairing selesai,
  tombol batal kirim keluar (`TransferCancelToken` yang sudah ada
  di client, sebelumnya tidak diekspos controller).
- `lib/core/platform/tray_service.dart` — tooltip tray menandai
  permintaan pairing masuk.
- `test/pairing_test.dart` — test kedaluwarsa disesuaikan perilaku
  baru (kode lama hangus + auto-reset, bukan sesi mati);
  `tearDown` dispose timer.
- `test/pairing_clipboard_integration_test.dart` — `tearDown`
  dispose timer pairing.

## Keputusan yang perlu review Raphael/Roxy

1. **Auto-reset tanpa batas selama sesi terbuka.** Sesuai bunyi
   spek Matt ("otomatis hanguskan dan reset/regenerate"), sesi
   yang dibiarkan terbuka memperbarui PIN tiap 5 menit terus.
   Sesi berhenti hanya bila paired, ditolak/ditutup pengguna,
   atau jatah 5 percobaan habis (+ cooldown lama tetap berlaku).
   Kalau Roxy menilai ini terlalu longgar, tambahkan batas
   regenerasi di `PairingService`.
2. **Jendela ke depan dari tray belum bisa.** `window_manager`
   belum ada di pubspec v0.2.5 dan `onShowWindow` tray saat ini
   hanya menulis log. Sementara ini tooltip tray yang menandai
   permintaan pairing. Perlu keputusan Raphael/Rio soal menambah
   dependency window (bersinggungan Poin 1 packaging).
3. **Tombol batal hanya kirim keluar.** Transfer masuk belum
   punya jalur batal di controller/server, jadi tombolnya tidak
   ditampilkan untuk arah menerima (bukan tombol mati).
4. **Radar diganti daftar PeerCard** sesuai spek panel perangkat;
   empty state + tips Wi-Fi/firewall adalah Poin 5 Aoi, di sini
   hanya teks "belum ada peer" seperti sebelumnya supaya tidak
   dobel kerja.
5. Nama aplikasi/judul jendela tidak diubah (rebranding Poin 1
   Rio), termasuk tooltip tray dasar.

## Cara test cepat pop-up PIN 5 menit

1. Jalankan MeshDrop di dua perangkat satu LAN.
2. Di perangkat A pilih peer B (status Baru) → tombol pairing.
3. Di B muncul pop-up: nama A, short fingerprint, PIN 6 angka,
   hitung mundur mulai `05:00` turun real-time.
4. Coba tombol Salin (PIN masuk clipboard) dan Kode baru
   (PIN berganti, hitung mundur reset, PIN lama ditolak di A).
5. Tekan Terima di B → pop-up tutup, kartu PIN tetap tampil di
   halaman utama B dengan hitung mundur yang sama.
6. Masukkan PIN di A → B jadi trusted, kartu PIN hilang sendiri.
7. Ulangi, lalu di B tekan Tolak → sesi batal, PIN ditolak di A.
8. Ulangi dan biarkan 5 menit (atau perkecil `codeTtl` sementara
   untuk test) → PIN di B berganti otomatis, hitung mundur reset,
   PIN lama ditolak.

## Verifikasi

Mesin Hana tidak punya Dart/Flutter SDK, jadi `flutter analyze`
dan `flutter test` **belum dijalankan** untuk patch ini — jangan
dianggap bersih/lolos sebelum CI/Rio menjalankannya. Yang sudah
dicek statis: diff terhadap basis v0.2.5 (hanya file di atas),
keseimbangan kurung file baru, dan konsistensi nama API terhadap
`app_controller.dart`/`transfer_models.dart`/`peer.dart` v0.2.5.
Titik rawan analyze: `CardThemeData`/`DialogThemeData` di
`mesh_theme.dart` (nama tipe tema SDK Flutter baru).
