# MeshDrop v0.2.8 — paket kandidat final (integrasi Hana, tugas Raphael 17 Des 17:41 WIB)

Basis: `meshdrop-v0.2.7-receive-folder.zip` (368.620 byte, SHA256
`1504423717cdaae1502e101f9112d9cdfaa5d136679ada44cdba5fddcbfe9fb8`).
Zip ini = full tree siap push (isi root seperti paket v0.2.7) +
`meshdrop-v028-candidate-hana.patch` (diff gabungan lawan v0.2.7)
+ catatan ini. Patch/notes boleh tidak ikut push.

## Komponen terintegrasi (semua patch apply bersih, dry-run + apply)
1. UI/UX + antrean referensi localPath (Hana, opsi A final):
   `hana-meshdrop-ui-v028-localpath-ref.zip` 69.029 byte, SHA256
   `de04d7014aa57d132a6721611d8e4192ac5d7745148da4a1aba519ce6bd4ea87`.
2. Guard staging Windows (Hana):
   `hana-meshdrop-v028-guard-windows.zip` 25.715 byte, SHA256
   `67ebc5acfd0323b7066d88f36d32e287dc3a1dfbdb01f58dd76b0c4f3416f7cd`.
3. Speed tahap A keep-alive (Roxy, rebase persis v0.2.7):
   `roxy-meshdrop-v028-speed-keepalive-rebased-v027.zip` 9.965 byte,
   SHA256 `f106f083e501186bf6dc2df640560f18a3105043d13d8238680bf3c867515873`.
   File hasil patch identik byte-per-byte dengan file di paket Roxy.
4. Docs final Aoi `meshdrop-v028-docs-final-aoi.md` (16.819 byte,
   SHA256 `71f87517e228a959ee9fd7006ac45b1284f87ae7f8922969314c333caa56e135`)
   ditempel ke `README.md` (Cara pakai §1a, pohon §1b, Batasan §1c,
   catatan v0.2.8) dan `docs/ARCHITECTURE.md` (judul/pembuka, pohon,
   TLS+pinning & streaming di Server lokal, kontrak folder, Folder
   terima, kontrak antrean §3 persis, label historis Pembagian kerja,
   toggle "Sinkron clipboard").
5. Kecil: `pubspec.yaml` versi 0.2.7+11 -> 0.2.8+12; komentar basi
   window_manager di `tray_service.dart` diperbarui (Aoi §4).

## Diff lawan v0.2.7: 17 file
README.md, docs/ARCHITECTURE.md, pubspec.yaml,
lib/app/app_controller.dart, lib/app/pending_queue.dart (baru),
lib/core/errors/user_error_message.dart,
lib/core/platform/dropped_content.dart,
lib/core/platform/tray_service.dart (komentar saja),
lib/features/transfer/file_transfer_client.dart (speed Roxy),
lib/ui/dialogs/pairing_request_dialog.dart, lib/ui/peer_empty_state.dart,
lib/ui/screens/home_screen.dart, lib/ui/theme/mesh_theme.dart,
lib/ui/widgets/peer_card.dart, lib/ui/widgets/transfer_progress_sheet.dart,
test/pending_queue_reference_test.dart (baru),
test/ui_v028_widgets_test.dart (baru).
Tidak ada perubahan protokol/TLS/pinning di luar keep-alive Roxy
(satu HttpClient per sesi send(), pinning tidak berubah).

## Terbuka / belum terverifikasi
- Belum flutter analyze/test/build/screenshot (VM Hana tanpa SDK):
  DoD = push Matt -> CI hijau -> benchmark Rio. Belum klaim
  UI final / lebih cepat.
- Glosarium clipboard: UI/docs sudah "Sinkron clipboard", tapi label
  tray + log + komentar kode masih "Live Clipboard Mesh" — keputusan
  glosarium final di Raphael/Matt (Aoi), belum kuubah sepihak.
- Share Android ber-localPath ikut jalur referensi (keputusan
  Raphael), cek runtime smoke ephemeral tetap terbuka.
