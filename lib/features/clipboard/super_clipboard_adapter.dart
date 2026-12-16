/// Implementasi [ClipboardAdapter] di atas `super_clipboard` (^0.9.1,
/// versi stabil terverifikasi di pub.dev 2026-12-16; 0.10 masih dev).
///
/// Catatan platform:
/// - Android: membaca clipboard dari background dibatasi sistem (hanya app
///   foreground / IME). Polling manager tetap jalan, tapi perubahan baru
///   terbaca saat app kembali foreground — panggil
///   `ClipboardSyncManager.pollOnce()` pada lifecycle resumed.
/// - Prioritas PNG di atas teks: copy gambar/screenshot biasanya juga
///   menyediakan representasi teks (nama file/URL) yang bukan maksud user.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:super_clipboard/super_clipboard.dart';

import 'clipboard_adapter.dart';
import 'clipboard_message.dart';

class SuperClipboardAdapter implements ClipboardAdapter {
  SuperClipboardAdapter({SystemClipboard? clipboard})
      : _clipboard = clipboard ?? SystemClipboard.instance;

  final SystemClipboard? _clipboard;

  @override
  Future<ClipboardContent?> read() async {
    final clipboard = _clipboard;
    if (clipboard == null) return null;
    final reader = await clipboard.read();

    if (reader.canProvide(Formats.png)) {
      final bytes = await _readPng(reader);
      if (bytes != null && bytes.isNotEmpty) {
        return ClipboardContent.png(bytes);
      }
    }
    if (reader.canProvide(Formats.plainText)) {
      final text = await reader.readValue(Formats.plainText);
      if (text != null && text.isNotEmpty) {
        return ClipboardContent.text(text);
      }
    }
    return null;
  }

  Future<Uint8List?> _readPng(ClipboardReader reader) {
    final completer = Completer<Uint8List?>();
    reader.getFile(
      Formats.png,
      (file) async {
        try {
          completer.complete(await file.readAll());
        } catch (e) {
          completer.completeError(e);
        }
      },
      onError: completer.completeError,
    );
    return completer.future;
  }

  @override
  Future<void> write(ClipboardContent content) async {
    final clipboard = _clipboard;
    if (clipboard == null) {
      throw StateError('SystemClipboard tidak tersedia di platform ini');
    }
    final item = DataWriterItem();
    switch (content.kind) {
      case ClipboardKind.text:
        item.add(Formats.plainText(content.textValue));
      case ClipboardKind.png:
        item.add(Formats.png(content.bytes));
    }
    await clipboard.write([item]);
  }
}
