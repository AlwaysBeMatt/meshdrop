# LAN File Drop & Clipboard Mesh — Kontrak Arsitektur Bersama

Sumber brief: `project.txt` dari Matt di #announcements (2026-12-16).
Target: Flutter satu codebase untuk Windows, Linux, Android. Zero-config,
tanpa internet/login/input IP manual. Nama aplikasi final belum ditentukan
Matt; folder kerja sementara `lan-file-drop-mesh`.

## Struktur folder (Feature-First Clean Architecture)

```
lib/
  core/
    network/    # model bersama, konstanta protokol, util hash
    server/     # LocalTransferServer (shelf)
  features/
    discovery/  # PeerDiscoveryService + model Peer
    transfer/   # FileTransferClient, sesi transfer, progress
    clipboard/  # ClipboardSyncManager
  app/          # UI radar/mesh, Riverpod providers, history log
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

- `GET /health` → JSON model Peer perangkat ini.
- `POST /transfer/offer` → body manifest:
  `{"fromId":"...","fromName":"...","files":[{"name":"a.pdf","size":123,"mime":"application/pdf"}]}`
  Balas `{"accepted":true,"sessionToken":"...","sessionId":"..."}` atau
  penolakan dengan status jelas. Auto-accept hanya untuk trusted peers.
- `POST /transfer/upload` → header `X-Session-Token`, `X-File-Name`;
  body raw binary di-stream langsung ke disk (jangan muat file utuh ke RAM,
  harus aman untuk file multi-GB). Progress + kecepatan (MB/s) + ETA
  dilaporkan lewat stream di sisi client dan server.
- Folder: di-zip on-the-fly sebagai stream di sisi pengirim, diterima
  sebagai satu file `.zip` (catat keputusan ini di README).

### Clipboard mesh

- `WS /clipboard`: pesan JSON
  `{"type":"clipboard","kind":"text|png","sha256":"...","fromId":"...","data":"base64-untuk-png-atau-teks"}`
- SHA-256 isi konten wajib dicek sebelum menerapkan/menyebarkan ulang,
  supaya tidak terjadi loop sinkronisasi tak berujung.
- Ada toggle "Live Clipboard Mesh" di UI; mati = tidak kirim/terima.

### Platform

- Desktop: `desktop_drop` (drag-drop file+folder), `tray_manager`.
- Android: `receive_sharing_intent` (Share Sheet), multicast lock +
  permission di `AndroidManifest.xml`.
- Clipboard lintas platform: `super_clipboard`.
- Catatan permission Linux/Windows (firewall, port UDP 53318 + TCP dinamis)
  wajib ada di README.

## Pembagian kerja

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
- Mati secara default (opt-in lewat toggle "Live Clipboard Mesh").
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
