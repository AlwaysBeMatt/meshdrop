# window_manager — paket Rio (usul Hana, keputusan Raphael/Matt)

Basis: `lib/app/app_controller.dart` dari paket Hana
`hana-meshdrop-ui-pin-v0.2.5.zip` (SHA256 `fb04ef91…e5efd`, 39.674 byte)
dan `pubspec.yaml` dari paket Poin 1 Rio. Hanya file berubah, path
dipertahankan:

- `pubspec.yaml` — satu-satunya delta dari Poin 1: tambah
  `window_manager: ^0.7.0` dekat `tray_manager`. Kalau integrasi jalan
  dari basis v0.2.5 murni, cukup tambah baris itu (+ komentarnya).
  Dicek pub.dev 2026-12-17: 0.7.x butuh Flutter >= 3.50 / Dart ^3.14,
  sama dengan environment kita; platform Linux/macOS/Windows saja.
- `lib/app/app_controller.dart` — delta dari versi Hana:
  1. import native API `package:window_manager/window_manager.dart`
     (sinkron; pola lama `windowManager.ensureInitialized()` sekarang
     hanya di `legacy.dart` deprecated — tidak dipakai).
  2. helper `bringWindowToFront()`: guard Windows/Linux saja,
     `getCurrent() ?? getAll().first` (fallback disengaja: di Windows
     jendela tersembunyi bukan "current"), lalu `show()` + `focus()`.
     Ditulis tanpa `firstOrNull` (itu dari package:collection, tidak
     ada di pubspec) dan dibungkus try/catch → gagal hanya log +
     fallback tooltip, tidak menjatuhkan alur pairing.
  3. `onShowWindow` tray → `bringWindowToFront` (signature
     `tray_service.dart` tidak berubah).
  4. `onPairingSession` sesudah `_tray?.notifyPairingRequest(...)` →
     `bringWindowToFront()`; tooltip tetap fallback.

## Verifikasi (belum ada klaim lolos)

Tidak ada Dart/Flutter SDK di mesin Rio — analyze/test/build tetap CI:

- `flutter pub get` tanpa bentrok versi (kalau bentrok: lapor dulu
  sebelum turun versi, sesuai pesan Hana).
- `flutter analyze` + `flutter test` hijau.
- Build Android tetap jalan; import desktop ini tidak pernah dipanggil
  di Android (guard Platform). Kalau build Android gagal karenanya,
  langkah berikutnya conditional import — kabari Rio/Hana.
- Uji manual: minimize/sembunyi ke tray → klik tray membawa jendela ke
  depan; pairing masuk saat di tray → jendela ke depan + pop-up PIN
  terlihat, tooltip tetap jadi penanda.
