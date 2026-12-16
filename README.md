# LAN File Drop & Clipboard Mesh

Kirim file dan sinkronkan clipboard antar perangkat di jaringan lokal yang
sama — Windows, Linux, Android, satu codebase Flutter. Tanpa internet,
tanpa login, tanpa input IP manual: perangkat menemukan satu sama lain
lewat mDNS (`_lanmesh._tcp`) dengan fallback UDP broadcast/multicast
port 53318, lalu transfer berjalan lewat server lokal (shelf) di port
dinamis.

## Download

**[⬇ Download MeshDrop untuk Windows](../../releases/latest)**

1. Klik tombol di atas, lalu pilih versi paling baru.
2. Download file zip Windows-nya: `MeshDrop-v0.2.5-windows-x64.zip`
   (nama versi mengikuti rilis terbaru).
3. Klik kanan file zip → **Extract All…** → **Extract**. Jangan jalankan
   langsung dari dalam zip.
4. Buka folder hasil extract, lalu klik dua kali file `.exe` di dalamnya.
   Jangan pindahkan exe-nya sendirian — file pendukung di folder itu
   dibutuhkan aplikasi.
5. Kalau Windows menampilkan peringatan biru "Windows protected your PC",
   klik **More info** → **Run anyway** hanya kalau kamu download dari
   halaman Release resmi repo ini. Peringatan itu muncul karena aplikasinya
   belum ditandatangani secara digital. Buat memastikan file-nya utuh,
   cocokkan checksum-nya: jalankan
   `Get-FileHash .\MeshDrop-v0.2.5-windows-x64.zip -Algorithm SHA256`
   di PowerShell, hasilnya harus sama dengan baris zip tersebut di file
   `SHA256SUMS.txt` pada halaman Release.
6. Ulangi langkah yang sama di komputer lain yang terhubung ke
   Wi-Fi/jaringan yang sama — perangkat akan saling menemukan secara
   otomatis, tanpa perlu login atau memasukkan alamat IP.

MeshDrop tidak perlu diinstal: cukup extract dan jalankan. Untuk
menghapusnya, tutup aplikasinya lalu hapus folder hasil extract.



## Cara pakai

1. Jalankan aplikasi di dua perangkat di LAN yang sama.
2. Peer yang online muncul di radar. Klik peer tujuan.
3. Drop file/folder ke jendela aplikasi (desktop), atau bagikan file dari
   Share Sheet (Android) lalu pilih peer dan tekan kirim.
4. Perangkat asing: penerima melihat dialog persetujuan (dengan
   fingerprint pengirim) sebelum file diterima. Perangkat trusted
   (sudah pairing) auto-accept. File masuk ke folder `LanFileDropMesh`
   di Downloads (desktop) atau dokumen aplikasi (Android).
5. **Pairing**: pilih peer, tekan **Pairing**, lalu masukkan kode 6
   digit yang tampil di layar peer (berlaku 5 menit). Setelah pairing,
   fingerprint sertifikat peer terpinning dan kedua perangkat saling
   trusted.
6. Toggle **Live Clipboard Mesh** menyalakan sinkron clipboard teks/PNG.
   Default mati (opt-in) dan hanya berjalan antar perangkat trusted.

## Menjalankan / membangun

Butuh Flutter >= 3.50 / Dart ^3.14 (syarat `tray_manager` 0.9.2 dan
`desktop_drop` 0.9.2).

```bash
flutter create --platforms=windows,linux,android --project-name lan_file_drop_mesh .
# flutter create menimpa pubspec/lib bila dijalankan di folder ini —
# jalankan di salinan kosong lalu salin folder platform-nya, atau pakai
# --overwrite dengan sadar lalu pulihkan lib/ dan pubspec.yaml dari repo.
flutter pub get
flutter analyze
flutter test
flutter run
```

Folder platform (`windows/`, `linux/`, sisa `android/`) belum ikut di
paket ini karena mesin tim belum punya Flutter SDK untuk men-generate-nya;
`android/app/src/main/AndroidManifest.xml` sudah disiapkan (permission,
intent Share Sheet, provider super_clipboard) dan tinggal disalin di atas
hasil `flutter create`. applicationId bawaan manifest:
`com.example.lan_file_drop_mesh` — ganti sekalian authorities provider-nya
bila applicationId final berbeda.


## Build Windows lewat GitHub Actions (tanpa Visual Studio lokal)

Paket v0.2.5 membawa `.github/workflows/windows.yml`. Push isi paket
ini ke repo GitHub (private boleh), lalu buka tab **Actions** — workflow
**Windows build** jalan otomatis saat push, atau jalankan manual lewat
**Run workflow**. Workflow itu men-generate scaffold `windows/` di
runner, lalu menjalankan `flutter pub get`, `flutter analyze`,
`flutter test`, dan `flutter build windows --release`. Hasilnya bisa
diunduh dari artifact **lan-file-drop-windows** di halaman run yang
hijau. Jadi laptop lokal tidak perlu Visual Studio untuk membuktikan
test + build Windows.

## Arsitektur

Feature-first, kontrak lengkap di `docs/ARCHITECTURE.md`, permission di
`docs/PERMISSIONS.md`.

```
lib/
  main.dart
  app/            UI radar/mesh, Riverpod provider, AppController (integrasi)
  core/
    platform/     drag-drop, tray, share intent, identitas perangkat +
                  verifier ECDSA P-256 (Aoi)
    server/       LocalTransferServer shelf TLS + pairing (Roxy/Raphael)
  features/
    discovery/    PeerDiscoveryService mDNS + UDP (Hana)
    pairing/      PairingService kode + TrustedDeviceStore (Hana)
    transfer/     FileTransferClient + model + keamanan (Roxy)
    clipboard/    ClipboardSyncManager + gerbang trusted + WS (Rio)
test/             tes discovery, transfer, keamanan, pairing, verifier,
                  clipboard
```

Urutan start: identitas perangkat dimuat/dibuat di secure storage,
daftar trusted dimuat, server TLS jalan dulu sampai dapat port dinamis,
baru discovery mengumumkan peer dengan port itu. ID perangkat adalah
UUID persisten; bukti kepercayaan adalah fingerprint sertifikat.

## Keamanan (v0.2.2, keputusan Matt 2026-12-16)

- Discovery LAN tidak terautentikasi; `Peer.id`/nama/IP hanya petunjuk,
  bukan bukti kepercayaan. Identitas dibuktikan handshake
  challenge-response: tanda tangan ECDSA P-256 atas nonce sekali pakai,
  terikat fingerprint penerima (dan hash manifest untuk offer).
- Pairing pakai kode 6 digit yang hanya tampil di layar penerima
  (5 menit, maks 5 percobaan); fingerprint + DER sertifikat tersimpan
  di Trusted Devices (secure storage). Trusted = auto-accept, asing =
  pop-up manual maks 1 pending/peer + cooldown 60 detik.
- Enkripsi wajib: server TLS sertifikat self-signed per perangkat,
  klien mempinning fingerprint hasil pairing (`withTrustedRoots:false`,
  tanpa fail-open). Tidak ada jalur plaintext di produksi; Android
  cleartext dimatikan. Jangan port-forward ke internet.
- Clipboard opt-in (default mati), hanya antar trusted, lewat WSS
  terpaku + bukti tanda tangan nonce sebelum upgrade.
- Upload dihitung byte aktualnya; melebihi deklarasi manifest =
  auto-abort 413 + `.part` dihapus.
- Upload di-stream ke disk (aman file besar), nama file disanitasi untuk
  Windows, manifest rusak ditolak 400, tabrakan nama ditangani atomik,
  nama hasil potong dibatasi agar `.part` tidak melewati 255 byte.
- Clipboard: SHA-256 dicek sebelum menerapkan/menyebarkan ulang (anti
  loop), batas ukuran teks 1 MiB / PNG 16 MiB. Android 10+ membatasi
  clipboard background — sinkron dari Android andal hanya saat aplikasi
  di foreground.

## Batasan integrasi v0.2.2

- `flutter analyze` pertama di mesin Matt (v0.2.1) menemukan 32 issues
  (15 error): bentrok nama `VerifiedPeerIdentity`, API `cross_file` 0.4 /
  `desktop_drop` 0.9 (`XFile.name()` async, tanpa `path`/`mimeType`),
  `InterfaceAddress.address`/`broadcast` berupa String, dan
  `UnmodifiableUint8ListView` yang sudah dihapus Dart. Semua 32 ditangani
  di v0.2.2, tapi hasil analyze ulang + `flutter test`/compile dan
  handshake TLS asli belum terverifikasi: mesin tim belum punya
  Dart/Flutter SDK. Paket ini untuk review + verifikasi SDK di mesin
  Matt sebelum klaim final.
- Linux tanpa keyring/libsecret: secure storage gagal dan aplikasi
  menolak mulai (fail-closed), bukan jatuh ke plaintext.
- Folder yang di-drop dikirim sebagai file-file terpisah dengan prefiks
  path relatif pada nama (`folder - sub - file.txt`), belum zip
  on-the-fly sebagai satu `.zip`.
- Tray tersedia (menu tampilkan/clipboard/keluar), tapi menyembunyikan
  jendela ke tray butuh `window_manager` yang belum dipasang; menu
  "Tampilkan jendela" saat ini hanya mencatat log.
- Multicast lock Android: permission sudah ada; apakah
  `bonsoir_android` memegang lock runtime-nya perlu dipastikan saat
  pengujian perangkat nyata, kalau tidak perlu method channel kecil.
- `SystemClipboardService` Aoi tidak ikut diintegrasikan karena namanya
  (`ClipboardContent`) bentrok dengan model Rio; jalur clipboard tunggal
  yang dipakai adalah `SuperClipboardAdapter` Rio.
