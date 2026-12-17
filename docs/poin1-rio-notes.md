# Poin 1 Rio — Rebranding & Packaging MeshDrop (basis v0.2.5)

Status: paket patch untuk integrasi Raphael. BELUM terverifikasi
`flutter analyze` / `flutter test` / build `MeshDrop.exe` — mesin Rio
tidak punya Dart/Flutter SDK. Jangan klaim DoD lolos sebelum CI/mesin
Matt membuktikannya.

## Yang diubah/ditambah di paket ini
- `assets/icon/meshdrop_icon.png` — logo master 1024x1024 (DRAF Rio:
  mesh 4 node + drop panah turun; menunggu approve Matt, belum resmi).
- `assets/tray_icon.png` — diganti dari placeholder 64x64/209 byte
  menjadi 256x256 dari logo master.
- `windows/runner/resources/app_icon.ico` — ikon Windows multi-ukuran
  (16-256) dari logo master, siap menimpa ikon Flutter scaffold.
- `android/app/src/main/res/mipmap-*/ic_launcher.png` — ikon Android
  48/72/96/144/192 dari logo master.
- `pubspec.yaml` — description jadi MeshDrop; dev-dependency
  `flutter_launcher_icons: ^0.14.4` + blok konfigurasi
  (android: true, windows generate, icon_size 256,
  image_path assets/icon/meshdrop_icon.png).
  `name: lan_file_drop_mesh` SENGAJA tidak diganti (import test
  bergantung padanya; rename exe tidak butuh rename package).
- `android/app/src/main/AndroidManifest.xml` — label jadi "MeshDrop".
- `tools/apply_meshdrop_branding.ps1` — terapkan ke scaffold windows/:
  BINARY_NAME "MeshDrop" (windows/CMakeLists.txt), FileDescription /
  ProductName / InternalName / OriginalFilename di Runner.rc, judul
  window Create(L"MeshDrop") di main.cpp. Gagal keras bila pola
  template tidak ditemukan.
- `.github/workflows/windows.yml` — pakai windows/ repo bila sudah
  lengkap; bila belum, generate scaffold tanpa menimpa app_icon.ico
  MeshDrop; jalankan script branding; verifikasi MeshDrop.exe ada
  setelah build; artefak bernama `MeshDrop-windows-x64`.

## Blocker / yang belum bisa Rio selesaikan lokal
1. Folder `windows/` dan `android/` LENGKAP belum ada di basis v0.2.5
   (android cuma AndroidManifest.xml; windows tidak ada). Generate
   aslinya butuh Flutter SDK (`flutter create --platforms=windows,android
   --project-name lan_file_drop_mesh .` di mesin Matt / CI), lalu:
   `dart run flutter_launcher_icons`, lalu
   `powershell -File tools/apply_meshdrop_branding.ps1`,
   lalu commit folder windows/ + android/ hasil generate itu.
   Rio tidak mengarang scaffold manual karena template Flutter >=3.50
   bisa beda dari tebakan dan berisiko merusak build.
2. Logo resmi dari Matt belum ada file-nya; draf di paket ini perlu
   approve Matt sebelum disebut resmi/final.
3. Judul MaterialApp/AppBar (lib/app/app.dart) dan tooltip tray
   (tray_service.dart) masih nama lama — itu wilayah refactor UI Hana
   (Poin 2); Rio sebagai checker integrasi akan menandainya bila
   masih tersisa di paket gabungan akhir.
4. mDNS `_lanmesh._tcp` jangan diganti (kompatibilitas versi lama).

## Cara test cepat (di mesin ber-Flutter / CI)
1. `flutter create --platforms=windows,android --project-name lan_file_drop_mesh .`
   (hanya bila windows/+android/ belum lengkap; jangan timpa lib/).
2. `flutter pub get && dart run flutter_launcher_icons`
3. `powershell -ExecutionPolicy Bypass -File tools/apply_meshdrop_branding.ps1`
4. `flutter analyze && flutter test`
5. `flutter build windows --release` -> pastikan
   `build/windows/x64/runner/Release/MeshDrop.exe` ada, ikonnya logo
   MeshDrop (bukan Flutter), judul window "MeshDrop", dan Properties
   exe menampilkan ProductName/FileDescription "MeshDrop".
