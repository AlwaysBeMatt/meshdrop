# MeshDrop

Kirim file dan sinkronkan clipboard antar perangkat di jaringan lokal yang
sama — Windows, Linux, Android, satu codebase Flutter. Tanpa internet,
tanpa login, tanpa input IP manual: perangkat menemukan satu sama lain
lewat mDNS (`_lanmesh._tcp`) dengan fallback UDP broadcast/multicast
port 53318, lalu transfer berjalan lewat server lokal (shelf) di port
dinamis.

## Cara pakai

1. Jalankan aplikasi di dua perangkat di LAN yang sama.
2. Perangkat yang online muncul di daftar **Perangkat sekitar**.
3. Drop file/folder ke area **Kirim file** (desktop), atau bagikan
   file dari Share Sheet (Android). File tidak langsung terkirim:
   semuanya masuk antrean **Siap dikirim** dulu. Periksa nama,
   ukuran, dan totalnya; hapus entri yang tidak jadi dikirim dengan
   tombol **x**, atau **Kosongkan** untuk mengosongkan antrean.
   Pilih perangkat tujuan, lalu tekan **Kirim N file ke <nama>**.
   Folder dikirim sebagai file-file terpisah dengan prefiks path
   relatif pada namanya (`folder - sub - file.txt`), bukan sebagai
   satu `.zip`.
   Selama file masih di antrean, jangan memindahkan, mengubah, atau
   menghapus file aslinya: antrean menunjuk file asli itu (tanpa
   menyalinnya), dan kalau file aslinya hilang/berubah sebelum
   tombol Kirim ditekan, pengiriman gagal dengan pesan yang
   menyebut nama file-nya (nama dasar hasil sanitasi, tanpa path
   mentah) dan antreannya dibiarkan utuh supaya entri bermasalah bisa
   dihapus atau dimasukkan ulang. Menghapus entri dari antrean
   tidak pernah menghapus file aslinya.
4. Perangkat asing (belum pairing): penerima melihat dialog
   persetujuan (dengan fingerprint pengirim) sebelum file diterima;
   dialog itu kedaluwarsa dalam 60 detik bila tidak dijawab.
   Perangkat trusted (sudah pairing) auto-accept. File masuk ke
   folder `MeshDrop` di Downloads (desktop) atau dokumen aplikasi
   (Android), kecuali folder terimanya diganti di **Pengaturan →
   Folder terima file** (mis. `D:\MeshDrop` di Windows; ada tombol
   cepatnya, path diketik manual). Pilihan itu tersimpan permanen,
   berlaku langsung tanpa restart, foldernya dibuat otomatis bila
   belum ada, dan file lama tidak ikut dipindah. Tombol **Reset ke
   default** mengembalikannya ke Downloads. Selesai menerima di
   desktop, tombol **Buka folder terima** membuka folder itu di
   file manager.
5. **Pairing**: pada kartu perangkat tujuan tekan tombol
   **Pairing**, lalu masukkan kode 6 digit yang tampil di layar
   perangkat itu (berlaku 5 menit, lalu hangus dan berganti
   otomatis selama sesi pairing belum selesai). Setelah pairing,
   fingerprint sertifikat perangkat itu terpinning dan kedua
   perangkat saling trusted.
6. Toggle **Sinkron clipboard** di **Pengaturan** menyalakan
   sinkron clipboard teks/PNG. Default mati (opt-in) dan hanya
   berjalan antar perangkat trusted.
7. Transfer keluar yang sedang berjalan bisa dibatalkan dari panel
   progres; panel progres bisa ditutup. Transfer masuk belum bisa
   dibatalkan dari sisi penerima.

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

Repo ini membawa `.github/workflows/windows.yml`. Push isi paket
ini ke repo GitHub (private boleh), lalu buka tab **Actions** — workflow
**Windows build** jalan otomatis saat push, atau jalankan manual lewat
**Run workflow**. Workflow itu men-generate scaffold `windows/` di
runner, lalu menjalankan `flutter pub get`, `flutter analyze`,
`flutter test`, dan `flutter build windows --release`. Hasilnya bisa
diunduh dari artifact **MeshDrop-windows-x64** di halaman run yang
hijau. Jadi laptop lokal tidak perlu Visual Studio untuk membuktikan
test + build Windows.

## Catatan v0.2.8 (kandidat, belum rilis final)

- UI dirombak mengikuti audit UX: drop/share selalu masuk antrean
  review **Siap dikirim** dulu (tidak pernah langsung terkirim),
  entri bisa dihapus satu-satu/**Kosongkan**, panel progres bisa
  ditutup dan ada **Buka folder terima**, error lewat pesan bahasa
  pengguna. Antrean `localPath` file nyata adalah referensi file
  asli tanpa salinan staging (keputusan final opsi A); guard
  staging dinormalisasi untuk path Windows.
- Speed tahap A: satu `HttpClient` per sesi `send()` (keep-alive
  untuk handshake+offer+semua upload, pinning tidak berubah).
  Belum ada klaim lebih cepat sebelum CI hijau + benchmark.
- Docs README/ARCHITECTURE diperbarui (Aoi). Status verifikasi:
  belum `flutter analyze`/test/screenshot untuk kandidat ini —
  menunggu CI; belum klaim UI final.

## Catatan v0.2.7

- Setting **Folder terima file** di halaman utama: path bisa diganti
  (mis. ke drive D di Windows, tombol cepat `Pakai D:\MeshDrop`),
  divalidasi bisa ditulis sebelum disimpan, tersimpan permanen di
  `receive_folder.txt` folder support aplikasi, berlaku langsung
  untuk file berikutnya tanpa restart. Bila folder tersimpan tidak
  bisa dipakai saat aplikasi mulai (drive hilang/tidak bisa
  ditulis), aplikasi jatuh ke default `Downloads/MeshDrop` dan
  mencatatnya di Riwayat. Tanpa dependency baru.

## Catatan v0.2.6

- UI dirombak: area drop, panel perangkat, keamanan/pairing, riwayat,
  panel progres (MB/s + ETA + tombol batal kirim keluar).
- Permintaan pairing tampil sebagai pop-up dengan PIN 6 angka +
  hitung mundur 5 menit; dari tray, jendela dibawa ke depan
  (Windows/Linux).
- Nama aplikasi, exe (`MeshDrop.exe`), ikon, dan folder terima
  default jadi **MeshDrop**. Folder lama `LanFileDropMesh` tidak
  dipindah/dihapus otomatis. Nama paket Dart dan mDNS
  `_lanmesh._tcp` sengaja tetap demi kompatibilitas.
- Transfer lebih cepat (chunk 1 MiB, throttle progres) — klaim
  angka menunggu benchmark/smoke test dua perangkat.

## Arsitektur

Feature-first, kontrak lengkap di `docs/ARCHITECTURE.md`, permission di
`docs/PERMISSIONS.md`.

```
lib/
  main.dart
  app/            AppController (integrasi), pending_queue (antrean
                  review "Siap dikirim": referensi localPath vs
                  staging), shell aplikasi
  ui/             theme, screens (home), widgets (peer card, panel
                  progres), dialogs (pairing), empty state, tile trusted
  core/
    platform/     drag-drop, tray, share intent, identitas perangkat,
                  verifier ECDSA P-256, folder terima (receive_folder),
                  dropped_content (snapshot referensi antrean)
    server/       LocalTransferServer shelf TLS + pairing
    errors/       userErrorMessage (pesan error bahasa pengguna)
  features/
    discovery/    PeerDiscoveryService mDNS + UDP
    pairing/      PairingService kode + TrustedDeviceStore
    transfer/     FileTransferClient + model + keamanan
    clipboard/    ClipboardSyncManager + gerbang trusted + WS
test/             tes discovery, transfer, keamanan, pairing, verifier,
                  clipboard, folder terima, pesan error, antrean
                  referensi (pending_queue_reference_test),
                  widget UI v0.2.8 (ui_v028_widgets_test)
```

Urutan start: identitas perangkat dimuat/dibuat di secure storage,
daftar trusted dimuat, server TLS jalan dulu sampai dapat port dinamis,
baru discovery mengumumkan peer dengan port itu. ID perangkat adalah
UUID persisten; bukti kepercayaan adalah fingerprint sertifikat.

## Keamanan (keputusan Matt 2026-12-16)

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

## Batasan

- Kandidat v0.2.8 belum terverifikasi `flutter analyze`, test, dan
  screenshot (mesin tim belum punya Dart/Flutter SDK); verifikasi
  lewat CI setelah push, sebelum klaim UI/kecepatan final.
- Linux tanpa keyring/libsecret: secure storage gagal dan aplikasi
  menolak mulai (fail-closed), bukan jatuh ke plaintext.
- Folder belum di-zip on-the-fly.
- Tray tersedia (menu tampilkan/clipboard/keluar); klik tray dan
  permintaan pairing membawa jendela ke depan lewat `window_manager`
  (Windows/Linux). Menyembunyikan jendela ke tray saat tombol tutup
  ditekan belum diklaim sebelum diverifikasi di perangkat.
- File di antrean "Siap dikirim" menunjuk file aslinya tanpa disalin;
  memindahkan/mengubah/menghapus file asli sebelum Kirim membuat
  pengiriman gagal (antrean tetap utuh). File dari Share Sheet
  Android ikut aturan ini di v0.2.8.
- Multicast lock Android: permission sudah ada; apakah
  `bonsoir_android` memegang lock runtime-nya perlu dipastikan saat
  pengujian perangkat nyata, kalau tidak perlu method channel kecil.
- `SystemClipboardService` Aoi tidak ikut diintegrasikan karena namanya
  (`ClipboardContent`) bentrok dengan model Rio; jalur clipboard tunggal
  yang dipakai adalah `SuperClipboardAdapter` Rio.
