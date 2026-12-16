import 'dart:async';
import 'dart:io';

import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import 'dropped_content.dart';

/// Menerima file/teks dari Android Share Sheet via receive_sharing_intent.
///
/// Paket ini hanya Android/iOS, jadi semua pintu masuk di-guard
/// [Platform.isAndroid] agar aman dipanggil dari kode bersama desktop.
/// Intent-filter yang wajib ada di AndroidManifest.xml: lihat PERMISSIONS.md.
///
/// Teks yang dibagikan diteruskan lewat [onSharedText]; file dinormalisasi
/// menjadi [DroppedEntry] yang sama seperti hasil drag-and-drop desktop,
/// sehingga UI cukup punya satu jalur "siap kirim ke peer".
class ShareIntentService {
  ShareIntentService({required this.onEntries, this.onSharedText});

  final Future<void> Function(List<DroppedEntry> entries) onEntries;
  final void Function(String text)? onSharedText;

  StreamSubscription<List<SharedMediaFile>>? _subscription;

  bool get isSupported => Platform.isAndroid;

  /// Mulai mendengarkan share saat aplikasi hidup + ambil share yang
  /// membuka aplikasi dari keadaan tertutup. No-op di luar Android.
  Future<void> start() async {
    if (!isSupported || _subscription != null) return;

    _subscription = ReceiveSharingIntent.instance.getMediaStream().listen(
      _handle,
      onError: (_) {
        // Stream intent bisa error sesaat saat Activity dibuat ulang;
        // jangan matikan layanan karenanya.
      },
    );

    final initial = await ReceiveSharingIntent.instance.getInitialMedia();
    if (initial.isNotEmpty) {
      await _handle(initial);
      // Cegah intent awal diproses ulang setelah hot restart / resume.
      await ReceiveSharingIntent.instance.reset();
    }
  }

  Future<void> _handle(List<SharedMediaFile> shared) async {
    final entries = <DroppedEntry>[];
    for (final item in shared) {
      if (item.type == SharedMediaType.text ||
          item.type == SharedMediaType.url) {
        final text = item.path.trim();
        if (text.isNotEmpty) onSharedText?.call(text);
        continue;
      }
      // cross_file 0.4: XFile abstrak (factory fileSystem/scopedStorage),
      // dan path dari share intent Android adalah path file nyata, jadi
      // baca langsung lewat dart:io tanpa perantara XFile.
      final name = item.path.split(RegExp(r'[/\\]')).last;
      entries.add(
        DroppedEntry(
          name: name.isEmpty ? 'shared-file' : name,
          relativePath: name.isEmpty ? 'shared-file' : name,
          mimeType: item.mimeType ?? 'application/octet-stream',
          localPath: item.path,
          openRead: () => File(item.path).openRead(),
        ),
      );
    }
    if (entries.isNotEmpty) await onEntries(entries);
  }

  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
  }
}
