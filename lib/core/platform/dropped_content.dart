import 'dart:async';

/// Satu entri hasil drag-and-drop (desktop) atau Share Sheet (Android),
/// dinormalisasi supaya lapisan transfer tidak perlu tahu sumbernya.
///
/// [openRead] harus dipanggil selagi callback drop/share masih aktif untuk
/// sumber yang aksesnya berumur pendek (mis. desktop_drop 0.9.x melepas
/// akses provider setelah `onDrop` selesai). Lapisan transfer wajib
/// mengonsumsi stream di dalam jendela itu atau menyalin ke storage milik
/// aplikasi terlebih dahulu.
///
/// v0.2.8 (keputusan final Raphael, opsi A): entri antrean review yang
/// punya [localPath] TIDAK disalin ke staging — antrean menyimpan
/// referensi ke file asli ([openRead] membaca path asli saat Kirim),
/// supaya file besar tidak digandakan di disk sebelum dikirim. Staging
/// hanya untuk entri tanpa [localPath]. Konsekuensinya file asli bisa
/// hilang/berubah selagi menunggu di antrean; itu dideteksi lewat
/// snapshot [referenceSizeBytes]/[referenceModifiedAt] dan digagalkan
/// secara jujur sebelum Kirim, bukan diam-diam mengirim isi lain.
class DroppedEntry {
  const DroppedEntry({
    required this.name,
    required this.relativePath,
    required this.mimeType,
    required this.openRead,
    this.sizeBytes,
    this.localPath,
    this.referenceSizeBytes,
    this.referenceModifiedAt,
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
  /// Untuk entri antrean: path asli pengguna (referensi, tidak boleh
  /// dihapus aplikasi) atau path salinan staging milik aplikasi.
  final String? localPath;

  /// Snapshot ukuran file asli saat entri referensi masuk antrean.
  /// Null untuk entri staging / entri yang belum diantrekan.
  final int? referenceSizeBytes;

  /// Snapshot waktu ubah file asli saat entri referensi masuk antrean.
  /// Null untuk entri staging / entri yang belum diantrekan.
  final DateTime? referenceModifiedAt;

  /// Stream isi file. Wajib streaming, jangan muat utuh ke RAM
  /// (target: aman file multi-GB).
  final Stream<List<int>> Function() openRead;
}

