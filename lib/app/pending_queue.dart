import 'dart:io';

import '../core/platform/dropped_content.dart';

/// Antrean review "Siap dikirim" (v0.2.8, keputusan final Raphael
/// opsi A): entri yang punya `localPath` diantrekan sebagai referensi
/// ke file asli — TIDAK disalin ke staging — supaya file besar tidak
/// digandakan di disk sebelum tombol Kirim ditekan. Salinan staging
/// hanya dibuat untuk entri tanpa `localPath` (akses drop/share-nya
/// berumur pendek, jadi isinya harus diamankan selagi callback masih
/// aktif).
///
/// Murni `dart:io` (tanpa Flutter) supaya jalur referensi/staging,
/// guard hapus, dan validasi sebelum Kirim bisa diuji unit dengan
/// folder sementara. `AppController` hanya menyediakan akar staging
/// (app-support) dan menampilkan hasilnya.
///
/// Aturan keamanan yang tidak boleh dilanggar di sini: hapus satu
/// entri / Kosongkan / bersih-bersih setelah Kirim hanya boleh
/// menyentuh path di bawah akar staging aplikasi. File asli pengguna
/// yang direferensikan antrean tidak pernah dihapus aplikasi.
class PendingQueue {
  PendingQueue._();

  /// True bila [path] adalah salinan staging milik aplikasi, yaitu
  /// berada di bawah [stagingRoot] (mis. `<app-support>/staging/`).
  /// Guard ini yang membedakan salinan staging (boleh dihapus) dari
  /// file asli pengguna (tidak boleh disentuh).
  ///
  /// Separator dinormalisasi dulu di kedua sisi: di Windows akar
  /// staging dibangun dari `supportDir.path` yang memakai `\`,
  /// sedangkan potongan yang ditambahkan kode memakai `/` (dan
  /// sebaliknya `File.path` hasil staging bisa ber-`\` semua).
  /// Tanpa normalisasi, `startsWith` gagal mengenali salinan
  /// staging Windows sehingga salinannya tidak terhapus dan baru
  /// bersih oleh sweep 24 jam.
  static bool isStagingPath(String? path, String stagingRoot) {
    if (path == null || path.isEmpty || stagingRoot.isEmpty) {
      return false;
    }
    // Path Windows tidak peka huruf besar/kecil; path POSIX peka.
    // Samakan kasus hanya bila salah satu sisi tampak Windows
    // (drive letter atau backslash), supaya folder POSIX yang
    // namanya beda kasus tetap dianggap folder lain.
    final windowsLike = _looksWindows(path) || _looksWindows(stagingRoot);
    final normalizedPath = _normalizeForGuard(path, windowsLike);
    final normalizedRoot = _normalizeForGuard(stagingRoot, windowsLike);
    if (normalizedRoot.isEmpty) return false;
    // Wajib ada '/' sesudah akar: folder saudara seperti
    // `staging2/...` bukan staging, dan akar itu sendiri bukan
    // salinan yang boleh dihapus lewat guard ini.
    return normalizedPath.startsWith('$normalizedRoot/');
  }

  static bool _looksWindows(String path) =>
      path.contains(r'\') || RegExp(r'^[a-zA-Z]:').hasMatch(path);

  /// Bentuk kanonis [path] untuk perbandingan guard: `\` jadi `/`,
  /// segmen kosong/`.` dibuang, `..` dilipat secara leksikal
  /// (supaya `staging/../asli/file` tidak lolos sebagai staging).
  static String _normalizeForGuard(String path, bool windowsLike) {
    final segments = <String>[];
    for (final segment in path.replaceAll(r'\', '/').split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (segments.isNotEmpty && segments.last != '..') {
          // Jangan melipat melewati drive letter (`C:`).
          if (!RegExp(r'^[a-zA-Z]:$').hasMatch(segments.last)) {
            segments.removeLast();
          }
        } else {
          segments.add(segment);
        }
        continue;
      }
      segments.add(segment);
    }
    final joined = segments.join('/');
    return windowsLike ? joined.toLowerCase() : joined;
  }

  /// Masukkan [entries] ke antrean review.
  ///
  /// - Entri dengan `localPath` yang menunjuk file nyata: diantrekan
  ///   sebagai referensi path asli, tanpa salinan apa pun. Ukuran dan
  ///   waktu ubah file dicatat sebagai snapshot untuk validasi
  ///   sebelum Kirim ([validateReferences]).
  /// - Entri tanpa `localPath` (atau path-nya bukan file nyata):
  ///   isinya disalin ke folder staging baru di bawah [stagingRoot],
  ///   seperti sebelumnya. Folder staging hanya dibuat bila memang
  ///   ada entri yang membutuhkannya.
  ///
  /// Bila penyalinan staging gagal di tengah, salinan parsial batch
  /// ini dihapus dan error diteruskan; entri referensi tidak
  /// meninggalkan apa pun di disk.
  static Future<List<DroppedEntry>> queueEntries(
    List<DroppedEntry> entries, {
    required String stagingRoot,
  }) async {
    final queued = <DroppedEntry>[];
    Directory? staging;
    var index = 0;
    try {
      for (final entry in entries) {
        final reference = await _referenceEntry(entry);
        if (reference != null) {
          queued.add(reference);
          continue;
        }
        staging ??= await _createStagingDir(stagingRoot);
        final safeName = entry.name.replaceAll(RegExp(r'[/\\]'), '_');
        final file = File('${staging.path}/${index++}_$safeName');
        final sink = file.openWrite();
        try {
          await sink.addStream(entry.openRead());
        } finally {
          await sink.close();
        }
        queued.add(DroppedEntry(
          name: entry.name,
          relativePath: entry.relativePath,
          mimeType: entry.mimeType,
          sizeBytes: await file.length(),
          localPath: file.path,
          openRead: file.openRead,
        ));
      }
    } catch (_) {
      // Staging gagal di tengah: jangan tinggalkan salinan parsial,
      // termasuk file yang sedang disalin dan belum masuk daftar.
      final partialStaging = staging;
      if (partialStaging != null) {
        try {
          await partialStaging.delete(recursive: true);
        } catch (_) {}
      }
      rethrow;
    }
    return queued;
  }

  /// Entri referensi untuk [entry] bila `localPath`-nya menunjuk file
  /// nyata; null bila entri harus lewat staging.
  static Future<DroppedEntry?> _referenceEntry(DroppedEntry entry) async {
    final path = entry.localPath;
    if (path == null || path.isEmpty) return null;
    final file = File(path);
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file) return null;
    return DroppedEntry(
      name: entry.name,
      relativePath: entry.relativePath,
      mimeType: entry.mimeType,
      sizeBytes: stat.size,
      localPath: path,
      referenceSizeBytes: stat.size,
      referenceModifiedAt: stat.modified,
      // Baca file asli saat Kirim, bukan stream drop yang aksesnya
      // sudah lepas setelah onDrop selesai.
      openRead: file.openRead,
    );
  }

  static Future<Directory> _createStagingDir(String stagingRoot) async {
    final root = stagingRoot.endsWith('/') || stagingRoot.endsWith(r'\')
        ? stagingRoot
        : '$stagingRoot${Platform.pathSeparator}';
    final staging = Directory(
        '$root${DateTime.now().millisecondsSinceEpoch}');
    await staging.create(recursive: true);
    return staging;
  }

  /// Periksa entri referensi sebelum Kirim: file asli masih ada dan
  /// belum berubah (ukuran + waktu ubah sama dengan snapshot saat
  /// masuk antrean). Entri staging dilewati — salinannya milik
  /// aplikasi dan tidak berubah dari luar.
  ///
  /// Melempar [FileSystemException] dengan frasa "antrean" supaya
  /// `userErrorMessage` memetakannya ke pesan jujur untuk pengguna
  /// (file hilang/berubah, periksa antrean, coba lagi) alih-alih
  /// diam-diam mengirim isi yang berbeda dari yang direview.
  static Future<void> validateReferences(
    List<DroppedEntry> entries, {
    required String stagingRoot,
  }) async {
    for (final entry in entries) {
      final path = entry.localPath;
      if (path == null || isStagingPath(path, stagingRoot)) continue;
      if (entry.referenceSizeBytes == null &&
          entry.referenceModifiedAt == null) {
        continue;
      }
      final stat = await File(path).stat();
      if (stat.type != FileSystemEntityType.file) {
        throw FileSystemException(
          'File asli "${entry.name}" sudah tidak ada sejak masuk '
          'antrean',
          path,
        );
      }
      if (stat.size != entry.referenceSizeBytes ||
          stat.modified != entry.referenceModifiedAt) {
        throw FileSystemException(
          'File asli "${entry.name}" berubah sejak masuk antrean',
          path,
        );
      }
    }
  }

  /// Hapus salinan staging satu entri (tombol x per file), lalu
  /// folder staging-nya bila sudah kosong. Entri referensi: file
  /// asli pengguna TIDAK disentuh sama sekali.
  static Future<void> deleteQueuedEntryFile(
    DroppedEntry entry, {
    required String stagingRoot,
  }) async {
    final path = entry.localPath;
    if (!isStagingPath(path, stagingRoot)) return;
    try {
      final file = File(path!);
      if (await file.exists()) await file.delete();
      final dir = file.parent;
      if (await dir.exists() && await dir.list().isEmpty) {
        await dir.delete();
      }
    } catch (_) {
      // Best-effort: jangan gagalkan penghapusan antrean.
    }
  }

  /// Hapus folder staging milik [entries] (Kosongkan antrean, atau
  /// bersih-bersih setelah Kirim sukses/gagal). Hanya path di bawah
  /// akar staging yang disentuh; file asli entri referensi aman.
  static Future<void> deleteQueuedEntryFiles(
    List<DroppedEntry> entries, {
    required String stagingRoot,
  }) async {
    final dirs = <String>{};
    for (final entry in entries) {
      final path = entry.localPath;
      if (isStagingPath(path, stagingRoot)) {
        dirs.add(File(path!).parent.path);
      }
    }
    for (final dir in dirs) {
      try {
        await Directory(dir).delete(recursive: true);
      } catch (_) {
        // Best-effort: file mungkin sudah terhapus; jangan gagalkan
        // pengosongan antrean / pengiriman.
      }
    }
  }
}
