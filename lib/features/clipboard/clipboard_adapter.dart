/// Abstraksi clipboard sistem.
///
/// [ClipboardSyncManager] tidak tahu soal platform; implementasi nyata
/// memakai `super_clipboard` (lihat super_clipboard_adapter.dart), test
/// memakai fake in-memory. Ini juga batas tanggung jawab dengan modul
/// integrasi platform: adapter boleh diganti tanpa menyentuh logika mesh.
library;

import 'clipboard_message.dart';

abstract interface class ClipboardAdapter {
  /// Baca isi clipboard saat ini.
  ///
  /// Mengembalikan null bila clipboard kosong / formatnya tidak didukung
  /// (mis. file, HTML saja). Bila teks dan PNG sama-sama tersedia,
  /// implementasi memprioritaskan PNG (kasus screenshot / copy gambar).
  Future<ClipboardContent?> read();

  /// Tulis [content] ke clipboard sistem.
  Future<void> write(ClipboardContent content);
}
