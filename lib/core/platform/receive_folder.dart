import 'dart:io';

/// Normalisasi path folder terima yang diketik pengguna (v0.2.7).
///
/// Mengembalikan `null` bila input kosong. Tanda kutip di sekeliling
/// path (hasil "Copy as path" di Windows Explorer) dibuang, dan
/// garis miring penutup dibuang kecuali untuk root drive
/// (`D:\` tetap `D:\`, bukan `D:` yang artinya folder aktif
/// di drive itu).
String? normalizeReceiveFolderPath(String raw) {
  var path = raw.trim();
  if (path.length >= 2 &&
      ((path.startsWith('"') && path.endsWith('"')) ||
          (path.startsWith("'") && path.endsWith("'")))) {
    path = path.substring(1, path.length - 1).trim();
  }
  if (path.isEmpty) return null;
  final isDriveRoot = RegExp(r'^[A-Za-z]:[\\/]$').hasMatch(path);
  if (!isDriveRoot) {
    while (path.length > 1 && (path.endsWith('/') || path.endsWith('\\'))) {
      path = path.substring(0, path.length - 1);
    }
  }
  return path.isEmpty ? null : path;
}

/// Pastikan [path] bisa dipakai sebagai folder terima: folder
/// dibuat bila belum ada, lalu dibuktikan bisa ditulis dengan
/// file probe yang langsung dihapus lagi.
///
/// Mengembalikan `null` bila aman dipakai, atau pesan kesalahan
/// yang siap ditampilkan ke pengguna. Tidak pernah melempar.
Future<String?> ensureWritableReceiveFolder(String path) async {
  try {
    final type = await FileSystemEntity.type(path);
    if (type == FileSystemEntityType.file) {
      return 'Path itu menunjuk ke file, bukan folder: $path';
    }
    final dir = Directory(path);
    await dir.create(recursive: true);
    final probe = File('${dir.path}/.meshdrop_write_test');
    await probe.writeAsString('meshdrop', flush: true);
    await probe.delete();
    return null;
  } on FileSystemException catch (error) {
    return 'Folder tidak bisa dibuat/ditulis: $path '
        '(${error.osError?.message ?? error.message})';
  } catch (error) {
    return 'Folder tidak bisa dipakai: $path ($error)';
  }
}
