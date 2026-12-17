# MeshDrop — Kontrak Arsitektur Bersama

Sumber brief: `project.txt` dari Matt di #announcements (2026-12-16).
Nama aplikasi MeshDrop; nama paket Dart dan mDNS `_lanmesh._tcp`
sengaja tetap demi kompatibilitas. Target: Flutter satu codebase
untuk Windows, Linux, Android. Zero-config, tanpa internet/login/
input IP manual.

## Struktur folder (Feature-First Clean Architecture)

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

State management: `flutter_riverpod`. Kode Dart null-safe, strongly-typed,
tanpa placeholder untuk modul yang diserahkan.

## Kontrak bersama (wajib diikuti semua modul)

### Model Peer (JSON, dipakai discovery + /health)

```json
{
  "id": "uuid-perangkat-stabil",
  "name": "hostname-atau-nama-tampilan",
  "os": "windows|linux|android",
  "appVersion": "0.1.0",
  "host": "192.168.1.10",
  "port": 0,
  "lastSeenMs": 0
}
```

- `port` = port dinamis server lokal perangkat itu (bukan port discovery).
- Peer dianggap offline dan dibuang setelah 10 detik tanpa heartbeat.

### Discovery

- Utama: mDNS via `bonsoir`, service type `_lanmesh._tcp` (usulan Raphael,
  catat kalau ada alasan mengganti).
- Fallback: UDP broadcast/multicast `RawDatagramSocket` port **53318**.
  Payload JSON UTF-8: `{"type":"announce","peer":{...model Peer...}}`
  dan `{"type":"bye","id":"..."}` saat aplikasi ditutup rapi.
- Announce berkala cukup sering agar timeout 10 detik masuk akal
  (mis. tiap 2–3 detik), jangan membanjiri jaringan.

### Server lokal (shelf + shelf_router + shelf_web_socket, port dinamis)

Server ini TLS dengan pinning sertifikat hasil pairing (kontrak
keamanan di bawah) — bukan HTTP polos. Streaming aktual: chunk
kirim 1 MiB, `flush()` tiap 4 MiB di klien dan sink server; klien
memakai satu `HttpClient` per sesi `send()` (keep-alive, pinning
tidak berubah). Angka kecepatan tidak diklaim sebelum benchmark.

- `GET /health` → JSON model Peer perangkat ini.
- `POST /transfer/offer` → body manifest:
  `{"fromId":"...","fromName":"...","files":[{"name":"a.pdf","size":123,"mime":"application/pdf"}]}`
  Balas `{"accepted":true,"sessionToken":"...","sessionId":"..."}` atau
  penolakan dengan status jelas. Auto-accept hanya untuk trusted peers.
- `POST /transfer/upload` → header `X-Session-Token`, `X-File-Name`;
  body raw binary di-stream langsung ke disk (jangan muat file utuh ke RAM,
  harus aman untuk file multi-GB). Progress + kecepatan (MB/s) + ETA
  dilaporkan lewat stream di sisi client dan server.
- Folder: dikirim sebagai file-file terpisah dengan prefiks path
  relatif pada nama (`folder - sub - file.txt`), bukan satu `.zip`;
  zip on-the-fly adalah rencana, belum perilaku saat ini.

### Folder terima

Default `Downloads/MeshDrop` (desktop) / dokumen aplikasi
(Android). Setting path manual di **Pengaturan → Folder terima
file** tersimpan di `receive_folder.txt` folder support aplikasi,
divalidasi bisa ditulis sebelum disimpan, berlaku langsung tanpa
restart, folder dibuat otomatis, file lama tidak ikut dipindah.
Bila folder tersimpan tidak bisa dipakai saat start, aplikasi
fallback ke default + catatan Riwayat.

### Antrean review "Siap dikirim" (v0.2.8, keputusan final opsi A)

Drop/share tidak pernah langsung terkirim, termasuk saat perangkat
tujuan sudah dipilih. Semua entri masuk antrean review
"Siap dikirim" (`lib/app/pending_queue.dart`, murni `dart:io`);
pengiriman hanya terjadi lewat tombol Kirim setelah pengguna
memeriksa nama, ukuran, total, dan tujuan + status
Terpercaya/Belum pairing. Entri bisa dihapus satu-satu (tombol x)
atau dikosongkan seluruhnya (**Kosongkan**).

- Entri dengan `localPath` yang menunjuk file nyata diantrekan
  sebagai **referensi ke file asli, tanpa salinan staging** —
  file besar tidak digandakan di disk sebelum Kirim. Ini berlaku
  juga untuk entri Share Android yang membawa `localPath` file
  nyata: di v0.2.8 share **tidak dipaksa staging** dan tidak ada
  flag khusus. (Cek runtime smoke: bila path share terbukti
  ephemeral di perangkat nyata, flag paksa staging khusus share
  baru ditambahkan.)
- Salinan staging hanya dibuat untuk entri **tanpa** `localPath`,
  atau yang `localPath`-nya bukan file nyata. Folder staging
  bahkan tidak dibuat bila semua entri adalah referensi. Bila
  penyalinan staging gagal di tengah, salinan parsial batch itu
  dihapus dan error diteruskan.
- Ukuran + waktu ubah file asli dicatat sebagai snapshot saat
  masuk antrean (`referenceSizeBytes`/`referenceModifiedAt`).
  Sebelum Kirim, snapshot itu divalidasi: file asli yang hilang
  atau berubah menggagalkan pengiriman secara jujur lewat
  `userErrorMessage` (pesan menyebut nama file hasil sanitasi
  nama dasar, mis. `File "hilang.txt" sudah tidak ada sejak masuk
  antrean, ...`, tanpa path mentah),
  dan antrean dibiarkan utuh supaya entri bermasalah bisa dihapus
  atau dimasukkan ulang. Aplikasi tidak pernah diam-diam mengirim
  isi yang berbeda dari yang direview.
- Hapus per-entri, **Kosongkan**, dan bersih-bersih setelah Kirim
  hanya boleh menyentuh path di bawah prefix/akar staging
  aplikasi (guard `isStagingPath`). **File asli pengguna yang
  direferensikan antrean tidak pernah dihapus aplikasi.**
- Jalur ini dicakup `test/pending_queue_reference_test.dart`
  (referensi tanpa salinan staging, staging untuk tanpa
  `localPath`, `localPath` bukan file nyata jatuh ke staging,
  hapus/Kosongkan tidak menyentuh file asli, validasi lolos,
  hilang/berubah gagal jujur dengan nama file di pesan tanpa path
  mentah, guard prefix, dan guard Windows: backslash, separator
  campuran dua arah, beda kasus huruf, akar tanpa separator
  penutup, `staging2` ditolak, keluar lewat `..` ditolak).
- Kontrak ini tidak mengubah protokol/keamanan: TLS + pinning
  tidak disentuh.

### Clipboard mesh

- `WS /clipboard`: pesan JSON
  `{"type":"clipboard","kind":"text|png","sha256":"...","fromId":"...","data":"base64-untuk-png-atau-teks"}`
- SHA-256 isi konten wajib dicek sebelum menerapkan/menyebarkan ulang,
  supaya tidak terjadi loop sinkronisasi tak berujung.
- Ada toggle "Sinkron clipboard" di UI (Pengaturan); mati = tidak kirim/terima.

### Platform

- Desktop: `desktop_drop` (drag-drop file+folder), `tray_manager`,
  `window_manager` (bawa jendela ke depan dari tray/pairing).
- Android: `receive_sharing_intent` (Share Sheet), multicast lock +
  permission di `AndroidManifest.xml`.
- Clipboard lintas platform: `super_clipboard`.
- Catatan permission Linux/Windows (firewall, port UDP 53318 + TCP dinamis)
  wajib ada di README.

## Pembagian kerja

> **Catatan historis (brief awal, 2026-12-16).** Pembagian kerja di
> bawah ini adalah penugasan awal tim dan sudah tidak berlaku sebagai
> penugasan aktif; pembagian sekarang mengikuti arahan terbaru di
> channel tim. Bagian ini dipertahankan sebagai riwayat, bukan
> dihapus diam-diam.

- Raphael (ketua): kerangka proyek, `pubspec.yaml`, struktur folder,
  model/kontrak bersama, UI radar/mesh + Riverpod, integrasi & review final.
- Hana (wakil): `PeerDiscoveryService` (bonsoir + UDP fallback + heartbeat).
- Roxy: `LocalTransferServer` + `FileTransferClient` (streaming, progress).
- Rio: `ClipboardSyncManager` + endpoint WS `/clipboard` sisi klien/server
  bersama Roxy (kontrak di atas), plus pengujian teknis modul lain.
- Aoi: integrasi platform (desktop_drop, tray_manager,
  receive_sharing_intent, super_clipboard), permission setup, README.

Versi paket di pubspec harus diverifikasi kompatibilitasnya (cek pub.dev),
bukan ditebak. Kalau ada paket brief yang ternyata tidak terawat/tidak
kompatibel desktop+Android, laporkan dengan alternatifnya, jangan diam-diam
diganti.

## Kontrak keamanan (keputusan final Matt, 2026-12-16)

Opsi rekomendasi penuh. Bagian ini mengikat semua modul; kalau ada konflik
dengan bagian di atas, bagian ini yang menang.

### Identitas & pairing
- Tiap perangkat punya pasangan kunci + sertifikat self-signed sendiri,
  dibuat sekali dan disimpan di secure storage platform (bukan file polos).
- Fingerprint = SHA-256 atas DER sertifikat, ditulis hex huruf kecil.
  Fingerprint inilah identitas yang dipercaya, bukan `deviceId`, nama,
  IP, atau isi broadcast UDP/mDNS (semua itu hanya petunjuk discovery,
  tidak pernah cukup untuk otorisasi).
- Pairing memakai kode 6 digit yang ditampilkan perangkat penerima dan
  dimasukkan di perangkat pengirim. Kode sekali pakai, kedaluwarsa
  5 menit, dan percobaan salah dibatasi (maks 5, lalu kode hangus).
- Saat pairing berhasil, fingerprint kedua pihak saling disimpan ke
  daftar Trusted Devices: `{deviceId, name, fingerprint, pairedAt,
  lastSeenAt}`. Sertifikat yang di-pin adalah sertifikat yang benar-benar
  disajikan pada koneksi pairing itu.
- Trusted device bisa dicabut (revoke) dari UI; setelah dicabut ia
  kembali berstatus asing sepenuhnya.

### Enkripsi wajib + handshake sebelum data
- Semua transfer file dan clipboard wajib terenkripsi: HTTPS/WSS dengan
  pinning sertifikat hasil pairing. Tidak ada jalur plaintext dan tidak
  ada fallback diam-diam ke HTTP/WS.
- Sebelum pengirim mengirim data apa pun (offer, upload, clipboard),
  wajib handshake verifikasi fingerprint: sertifikat yang disajikan
  peer harus cocok dengan fingerprint ter-pin untuk deviceId tersebut,
  dan peer membuktikan kepemilikan private key-nya (mis. menandatangani
  nonce tantangan dari pihak lawan). Gagal cocok = koneksi diputus
  sebelum data mengalir, dengan status penolakan yang jelas.
- Perangkat asing (belum pairing) hanya boleh sampai tahap pairing /
  pop-up manual; ia tidak pernah bisa auto-accept dan tidak pernah
  bisa memakai clipboard, sekalipun transfer file manualnya diterima.

### Kebijakan accept
- Trusted device: offer file boleh auto-accept.
- Perangkat asing: wajib pop-up manual per offer.
- Anti-spam pop-up: maksimal 1 pop-up pending per peer. Offer tambahan
  dari peer yang sama selagi pop-up pending langsung ditolak tanpa
  pop-up baru. Kalau user menolak, peer masuk cooldown 60 detik:
  offer berikutnya dalam masa cooldown ditolak otomatis tanpa pop-up.

### Integritas ukuran upload
- Endpoint upload menghitung aktual bytes yang masuk sambil streaming.
  Kalau total bytes melebihi ukuran yang dideklarasikan di offer,
  upload langsung di-abort, file `.part` dihapus, dan sesi ditolak
  (413). Ukuran akhir yang tidak sama dengan deklarasi juga ditolak,
  tidak pernah di-rename jadi file final.

### Clipboard
- Mati secara default (opt-in lewat toggle "Sinkron clipboard").
- Hanya berjalan antar trusted devices yang sudah pairing, di atas
  WSS ter-pin. Toggle mati atau peer tidak trusted = tidak kirim dan
  tidak terima, tanpa pengecualian.

### Tes wajib untuk kontrak ini
- Pairing: kode benar/ salah/ kedaluwarsa/ dipakai ulang/ kehabisan
  percobaan; fingerprint tersimpan dan bisa di-revoke.
- Handshake: fingerprint cocok lolos; fingerprint beda (termasuk yang
  mengaku deviceId trusted) ditolak sebelum data terkirim.
- Accept: trusted auto-accept; asing pop-up; offer kedua saat pending
  ditolak tanpa pop-up; setelah ditolak, cooldown menahan pop-up baru.
- Upload: bytes aktual melebihi deklarasi -> abort + `.part` terhapus;
  ukuran akhir kurang dari deklarasi -> ditolak.
- Clipboard: default mati; peer asing ditolak; hanya trusted + opt-in
  yang bisa sinkron.
