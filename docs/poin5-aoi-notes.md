# Poin 5 ketahanan/UX — paket Aoi (basis v0.2.5)

Sesuai arahan Raphael: empty state sebagai widget terpisah yang
tinggal dipasang di `home_screen.dart` Hana, tidak menunggu struktur
UI selesai. Semua file di paket ini mandiri (tidak mengimpor
controller/model), jadi integrasi tidak bentrok refactor Poin 2.

## Isi paket

| File | Tujuan pasang |
|---|---|
| `lib/ui/peer_empty_state.dart` | `PeerEmptyState(onRefresh: ...)` saat `peers.isEmpty` |
| `lib/ui/trusted_device_tile.dart` | Ganti `ListTile` trusted (`app.dart:319-331` v0.2.5): fingerprint pendek + dialog konfirmasi cabut |
| `lib/core/errors/user_error_message.dart` | `userErrorMessage(error, action: ...)` untuk semua pesan error ke pengguna |
| `test/user_error_message_test.dart` | Test pemetaan error (8 kasus) |
| `test/poin5_widgets_test.dart` | Test widget empty state + dialog cabut (4 kasus) |

Catatan: import test memakai nama paket v0.2.5
`lan_file_drop_mesh`; sesuaikan bila Poin 1 mengganti nama paket.

## Titik pasang pemetaan error (v0.2.5, sebelum refactor Hana)

Ganti interpolasi error mentah berikut dengan `userErrorMessage(...)`.
Error mentah boleh tetap dicatat terpisah untuk debug, tapi jangan
ditampilkan ke pengguna:

- `lib/app/app_controller.dart:250` transfer masuk gagal
- `lib/app/app_controller.dart:268` discovery `onError`
- `lib/app/app_controller.dart:310` gagal mulai (`status`)
- `lib/app/app_controller.dart:519` + `:524` kirim gagal
- `lib/app/app_controller.dart:542` toggle clipboard gagal
- `lib/app/app_controller.dart:625` clipboard gagal
- `lib/app/app.dart:123` pairing gagal dimulai (SnackBar)
- `lib/app/app.dart:174` pairing gagal (SnackBar)
- `lib/app/app.dart:205` drop gagal (SnackBar)

Contoh:

```dart
import '../core/errors/user_error_message.dart';

_addLog('Kirim ke ${peer.name} gagal: '
    '${userErrorMessage(progress.error ?? 'unknown', action: 'mengirim')}');
```

Pemetaan mencakup: timeout, handshake/identitas, socket/firewall,
file tidak terbaca, format tak dikenali, batal oleh pengguna,
`cannot reach peer`/`connection lost`, `too many attempts`,
fingerprint berubah, nama file tidak aman, dan status HTTP
400/401/403/404/409/413/429/5xx. Pesan hasil tidak memuat host,
path, atau body respons.

## Verifikasi cleanup file sementara jalur gagal client

Hasil audit kode v0.2.5 (bukan klaim jalan — tidak ada Flutter SDK
di mesin Aoi, verifikasi akhir tetap CI):

1. **Kirim langsung** (peer sudah dipilih): tidak ada file sementara
   sama sekali; sumber dibaca streaming via `entry.openRead`
   (`app_controller.dart` `sendEntries`). Gagal di tengah tidak
   meninggalkan apa pun di sisi pengirim.
2. **Antrean staging** (peer belum dipilih): salinan di
   `app-support/staging/<timestamp>/`. Bila penyalinan gagal di
   tengah, seluruh folder staging dihapus di blok `catch`
   `_stageEntries`, termasuk file parsial yang belum masuk daftar.
3. **Kirim antrean**: `sendPendingToSelected` menghapus folder
   staging di blok `finally` — sukses maupun gagal. Penghapusan
   dibatasi path di bawah `staging/` aplikasi (`_deleteStagingDirs`).
4. **Sisi penerima**: upload mendarat sebagai `<nama>.part`, rename
   atomik hanya saat utuh, `.part` dihapus saat gagal
   (`local_transfer_server.dart:796-798`).

Sisa risiko yang kucatat jujur: bila aplikasi mati/ditutup paksa
saat antrean staging belum terkirim, folder staging lama tidak
dibersihkan saat start berikutnya. Usul perbaikan kecil (belum
kukerjakan, menunggu arahan Raphael/Hana karena menyentuh
controller): sapu folder `staging/` berumur > 24 jam saat
`start()`. Antrean yang masih ditunggu pengguna dalam sesi yang
sama tidak boleh ikut terhapus.

## Status verifikasi

- Kode ditulis terhadap API v0.2.5 dan dibaca ulang manual.
- `flutter analyze` / `flutter test` TIDAK dijalankan (tidak ada
  Dart/Flutter SDK di mesin Aoi) — wajib lewat CI/mesin Matt
  sebelum klaim lolos DoD, sama seperti blocker tim lain.
