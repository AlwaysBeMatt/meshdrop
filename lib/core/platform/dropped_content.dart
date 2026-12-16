import 'dart:async';

/// Satu entri hasil drag-and-drop (desktop) atau Share Sheet (Android),
/// dinormalisasi supaya lapisan transfer tidak perlu tahu sumbernya.
///
/// [openRead] harus dipanggil selagi callback drop/share masih aktif untuk
/// sumber yang aksesnya berumur pendek (mis. desktop_drop 0.9.x melepas
/// akses provider setelah `onDrop` selesai). Lapisan transfer wajib
/// mengonsumsi stream di dalam jendela itu atau menyalin ke storage milik
/// aplikasi terlebih dahulu.
class DroppedEntry {
  const DroppedEntry({
    required this.name,
    required this.relativePath,
    required this.mimeType,
    required this.openRead,
    this.sizeBytes,
    this.localPath,
  });

  /// Nama file saja, mis. `laporan.pdf`.
  final String name;

  /// Path relatif terhadap akar drop, mis. `folder/sub/laporan.pdf`.
  /// Untuk file lepas sama dengan [name]. Dipakai manifest transfer agar
  /// struktur folder bisa direkonstruksi / di-zip on-the-fly di pengirim
  /// (keputusan kontrak: folder diterima sebagai satu `.zip`).
  final String relativePath;

  /// MIME type bila diketahui; `application/octet-stream` bila tidak.
  final String mimeType;

  /// Ukuran dalam byte bila diketahui sebelum streaming.
  final int? sizeBytes;

  /// Path lokal bila platform menyediakannya (boleh null, mis. Android
  /// scoped storage). Jangan jadikan satu-satunya cara membaca.
  final String? localPath;

  /// Stream isi file. Wajib streaming, jangan muat utuh ke RAM
  /// (target: aman file multi-GB).
  final Stream<List<int>> Function() openRead;
}

