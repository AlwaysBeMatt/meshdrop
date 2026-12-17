# Poin 4 Roxy — optimasi speed transfer (basis v0.2.5)

Basis: `lan-file-drop-mesh-integrated-v0.2.5.zip` 136.292 byte,
SHA256 `80a6c71134d4f4d94373887e9a6c03ed58002bece0bbb0f8ef6d6abd5e1457cd`
(cocok catatan Rio/Aoi), pubspec 0.2.5+9, 62 file. Izin download+extract
dari Matt langsung di #muse-roxy ("boleh"). Kode tidak dijalankan lokal
(nggak ada Dart/Flutter SDK di mesin Roxy); analyze/test = CI.

## File berubah (path dipertahankan)
- `lib/features/transfer/file_transfer_client.dart`
  - `chunkSizeBytes = 1 MiB`: stream sumber (File.openRead ~64 KB) di-rechunk
    via `rechunkBytes()` sebelum `request.add()` — syscall/loop per MiB.
  - `progressInterval = 120 ms`: snapshot `transferring` di-throttle;
    snapshot terakhir file + fileDone/sessionDone selalu dikirim.
  - `flushEveryBytes` tetap 4 MiB (backpressure yang sudah ada).
- `lib/core/server/local_transfer_server.dart`
  - Penerimaan sudah stream ke `.part` via IOSink (tidak menampung RAM) —
    dipertahankan; ditambah `sink.flush()` tiap 4 MiB agar disk lambat
    memberi backpressure, bukan buffer RAM tak terbatas.
  - Emit progress `transferring` di-throttle 120 ms; fileDone/sessionDone/
    failed selalu dikirim. Guard overshoot/abort `.part` tidak disentuh.
- `test/transfer_speed_test.dart` (baru): re-chunk presisi byte
  (merge, split, exact multiple, kosong, chunkSize <= 0 ditolak).

## Bentrok spek vs code: SocketOption.tcpNoDelay
Jalur transfer = HTTP (`HttpClient` di client, shelf/`shelf_io` di server).
Dua-duanya tidak mengekspos raw socket, jadi `tcpNoDelay` tidak bisa
dipasang tanpa rewrite raw socket (yang akan membuang TLS pinning +
HTTP semantics yang sudah teruji). Sesuai arahan Raphael: dicatat sebagai
bentrok, tidak dipaksa. Manfaatnya pun kecil untuk transfer file besar
(Nagle berdampak ke paket kecil interaktif, bukan bulk throughput);
pengaruh besar justru dari chunk 1 MiB + throttle progress.

## Angka sebelum/sesudah
Belum ada — tidak diklaim lebih cepat sebelum diukur. Usulan ukur di CI/
mesin Matt: file 500 MB loopback/LAN yang sama, catat MB/s dari
TransferProgress (meter sudah ada) sebelum vs sesudah patch, 3x jalan,
ambil median. Test integritas: transfer_roundtrip_test yang sudah ada +
transfer_speed_test baru harus hijau di CI.
