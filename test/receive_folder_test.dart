import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_file_drop_mesh/core/platform/receive_folder.dart';

void main() {
  group('normalizeReceiveFolderPath', () {
    test('input kosong jadi null', () {
      expect(normalizeReceiveFolderPath(''), isNull);
      expect(normalizeReceiveFolderPath('   '), isNull);
      expect(normalizeReceiveFolderPath('""'), isNull);
    });

    test('tanda kutip Copy as path dibuang', () {
      expect(normalizeReceiveFolderPath(r'"D:\MeshDrop"'), r'D:\MeshDrop');
    });

    test('garis miring penutup dibuang, root drive dipertahankan', () {
      expect(normalizeReceiveFolderPath(r'D:\MeshDrop\'), r'D:\MeshDrop');
      expect(normalizeReceiveFolderPath('/home/matt/MeshDrop/'),
          '/home/matt/MeshDrop');
      expect(normalizeReceiveFolderPath(r'D:\'), r'D:\');
    });
  });

  group('ensureWritableReceiveFolder', () {
    test('folder baru dibuat dan terbukti bisa ditulis', () async {
      final root = await Directory.systemTemp.createTemp('meshdrop_rf_');
      addTearDown(() => root.delete(recursive: true));
      final target = '${root.path}/terima/di-sini';
      expect(await ensureWritableReceiveFolder(target), isNull);
      expect(await Directory(target).exists(), isTrue);
      // File probe tidak boleh tertinggal.
      expect(await File('$target/.meshdrop_write_test').exists(), isFalse);
    });

    test('path menunjuk file ditolak dengan pesan', () async {
      final root = await Directory.systemTemp.createTemp('meshdrop_rf_');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/bukan-folder');
      await file.writeAsString('x');
      final error = await ensureWritableReceiveFolder(file.path);
      expect(error, isNotNull);
      expect(error, contains('bukan folder'));
    });
  });
}
