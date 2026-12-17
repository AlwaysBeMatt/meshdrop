import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_file_drop_mesh/app/pending_queue.dart';
import 'package:lan_file_drop_mesh/core/errors/user_error_message.dart';
import 'package:lan_file_drop_mesh/core/platform/dropped_content.dart';

/// Jalur referensi `localPath` antrean review (v0.2.8, keputusan
/// final Raphael opsi A): entri ber-`localPath` tidak disalin ke
/// staging, hapus/Kosongkan tidak menyentuh file asli, dan file
/// asli yang hilang/berubah sebelum Kirim gagal jujur lewat
/// `userErrorMessage`. Staging hanya untuk entri tanpa `localPath`.
void main() {
  late Directory tempDir;
  late Directory originalsDir;
  late String stagingRoot;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('meshdrop_queue_');
    originalsDir = Directory('${tempDir.path}/asli');
    await originalsDir.create(recursive: true);
    stagingRoot = '${tempDir.path}/support/staging/';
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<File> writeOriginal(String name, String contents) async {
    final file = File('${originalsDir.path}/$name');
    await file.writeAsString(contents);
    return file;
  }

  DroppedEntry entryFor(File file) => DroppedEntry(
        name: file.uri.pathSegments.last,
        relativePath: file.uri.pathSegments.last,
        mimeType: 'application/octet-stream',
        localPath: file.path,
        openRead: file.openRead,
      );

  DroppedEntry entryWithoutPath(String name, String contents) =>
      DroppedEntry(
        name: name,
        relativePath: name,
        mimeType: 'application/octet-stream',
        openRead: () => Stream.value(utf8.encode(contents)),
      );

  Future<String> readEntry(DroppedEntry entry) async =>
      utf8.decode(await entry.openRead().expand((chunk) => chunk).toList());

  test('entri ber-localPath diantrekan sebagai referensi, tanpa '
      'salinan staging', () async {
    final original = await writeOriginal('besar.bin', 'isi asli');

    final queued = await PendingQueue.queueEntries(
      [entryFor(original)],
      stagingRoot: stagingRoot,
    );

    expect(queued, hasLength(1));
    expect(queued.single.localPath, original.path);
    expect(queued.single.sizeBytes, await original.length());
    expect(queued.single.referenceSizeBytes, await original.length());
    expect(queued.single.referenceModifiedAt, isNotNull);
    expect(await readEntry(queued.single), 'isi asli');
    // Tidak ada folder staging yang dibuat sama sekali.
    expect(await Directory(stagingRoot).exists(), isFalse);
  });

  test('entri tanpa localPath tetap disalin ke staging', () async {
    final queued = await PendingQueue.queueEntries(
      [entryWithoutPath('share.txt', 'dari share')],
      stagingRoot: stagingRoot,
    );

    expect(queued.single.localPath, startsWith(stagingRoot));
    expect(queued.single.referenceSizeBytes, isNull);
    expect(await readEntry(queued.single), 'dari share');
  });

  test('localPath yang bukan file nyata jatuh ke staging', () async {
    final ghost = DroppedEntry(
      name: 'hantu.txt',
      relativePath: 'hantu.txt',
      mimeType: 'text/plain',
      localPath: '${originalsDir.path}/tidak-ada.txt',
      openRead: () => Stream.value(utf8.encode('tetap bisa')),
    );

    final queued = await PendingQueue.queueEntries(
      [ghost],
      stagingRoot: stagingRoot,
    );

    expect(queued.single.localPath, startsWith(stagingRoot));
    expect(await readEntry(queued.single), 'tetap bisa');
  });

  test('hapus satu entri + Kosongkan tidak menyentuh file asli, '
      'salinan staging terhapus', () async {
    final original = await writeOriginal('jangan-dihapus.txt', 'asli');
    final queued = await PendingQueue.queueEntries(
      [entryFor(original), entryWithoutPath('share.txt', 'staging')],
      stagingRoot: stagingRoot,
    );
    final stagedPath = queued[1].localPath!;
    expect(await File(stagedPath).exists(), isTrue);

    // Tombol x pada entri referensi: file asli harus utuh.
    await PendingQueue.deleteQueuedEntryFile(
      queued[0],
      stagingRoot: stagingRoot,
    );
    expect(await original.exists(), isTrue);
    expect(await original.readAsString(), 'asli');

    // Kosongkan / bersih-bersih setelah Kirim: hanya staging.
    await PendingQueue.deleteQueuedEntryFiles(
      queued,
      stagingRoot: stagingRoot,
    );
    expect(await original.exists(), isTrue);
    expect(await File(stagedPath).exists(), isFalse);
  });

  test('validasi lolos bila file asli tidak berubah', () async {
    final original = await writeOriginal('tetap.txt', 'sama');
    final queued = await PendingQueue.queueEntries(
      [entryFor(original), entryWithoutPath('share.txt', 'staging')],
      stagingRoot: stagingRoot,
    );

    await PendingQueue.validateReferences(
      queued,
      stagingRoot: stagingRoot,
    );
  });

  test('file asli hilang sebelum Kirim: gagal jujur lewat '
      'userErrorMessage, tanpa path mentah', () async {
    final original = await writeOriginal('hilang.txt', 'sebentar');
    final queued = await PendingQueue.queueEntries(
      [entryFor(original)],
      stagingRoot: stagingRoot,
    );
    await original.delete();

    Object? error;
    try {
      await PendingQueue.validateReferences(
        queued,
        stagingRoot: stagingRoot,
      );
    } catch (e) {
      error = e;
    }

    expect(error, isA<FileSystemException>());
    final message = userErrorMessage(error!, action: 'mengirim');
    expect(message, contains('sudah tidak ada sejak masuk antrean'));
    // Nama file bermasalah disebut, path mentahnya tidak.
    expect(message, contains('"hilang.txt"'));
    expect(message, isNot(contains(original.path)));
  });

  test('file asli berubah sebelum Kirim: gagal jujur lewat '
      'userErrorMessage', () async {
    final original = await writeOriginal('berubah.txt', 'versi satu');
    final queued = await PendingQueue.queueEntries(
      [entryFor(original)],
      stagingRoot: stagingRoot,
    );
    await original.writeAsString('versi dua yang lebih panjang');

    Object? error;
    try {
      await PendingQueue.validateReferences(
        queued,
        stagingRoot: stagingRoot,
      );
    } catch (e) {
      error = e;
    }

    expect(error, isA<FileSystemException>());
    final message = userErrorMessage(error!, action: 'mengirim');
    expect(message, contains('berubah sejak masuk antrean'));
    expect(message, contains('"berubah.txt"'));
    expect(message, isNot(contains(original.path)));
  });

  test('guard staging: path asli bukan staging, salinan staging iya',
      () {
    expect(
      PendingQueue.isStagingPath(
        '${originalsDir.path}/file.txt',
        stagingRoot,
      ),
      isFalse,
    );
    expect(
      PendingQueue.isStagingPath(
        '${stagingRoot}123/0_file.txt',
        stagingRoot,
      ),
      isTrue,
    );
    expect(PendingQueue.isStagingPath(null, stagingRoot), isFalse);
    expect(PendingQueue.isStagingPath('', stagingRoot), isFalse);
  });

  test('guard staging Windows: separator campuran tetap dikenali, '
      'file asli dan folder saudara tidak', () {
    // Akar seperti dibangun di Windows: app-support ber-backslash.
    const rootBackslash =
        r'C:\Users\matt\AppData\Roaming\MeshDrop\staging\';
    // Salinan staging seperti dikembalikan File.path di Windows.
    expect(
      PendingQueue.isStagingPath(
        r'C:\Users\matt\AppData\Roaming\MeshDrop\staging\123\0_file.txt',
        rootBackslash,
      ),
      isTrue,
    );
    // Akar campuran (support ber-\, potongan staging ber-/) dan
    // path salinan ber-/ semua: kombinasi yang dulu gagal.
    expect(
      PendingQueue.isStagingPath(
        'C:/Users/matt/AppData/Roaming/MeshDrop/staging/123/0_file.txt',
        r'C:\Users\matt\AppData\Roaming\MeshDrop/staging/',
      ),
      isTrue,
    );
    expect(
      PendingQueue.isStagingPath(
        r'C:\Users\matt\AppData\Roaming\MeshDrop\staging\123\0_file.txt',
        'C:/Users/matt/AppData/Roaming/MeshDrop/staging/',
      ),
      isTrue,
    );
    // Windows tidak peka huruf besar/kecil.
    expect(
      PendingQueue.isStagingPath(
        r'c:\users\MATT\appdata\roaming\meshdrop\STAGING\123\0_file.txt',
        rootBackslash,
      ),
      isTrue,
    );
    // Akar tanpa separator penutup juga diterima.
    expect(
      PendingQueue.isStagingPath(
        r'C:\Users\matt\AppData\Roaming\MeshDrop\staging\123\0_file.txt',
        r'C:\Users\matt\AppData\Roaming\MeshDrop\staging',
      ),
      isTrue,
    );
    // File asli pengguna di luar staging: tidak boleh disentuh.
    expect(
      PendingQueue.isStagingPath(
        r'C:\Users\matt\Documents\file.txt',
        rootBackslash,
      ),
      isFalse,
    );
    // Folder saudara berawalan sama bukan staging.
    expect(
      PendingQueue.isStagingPath(
        r'C:\Users\matt\AppData\Roaming\MeshDrop\staging2\file.txt',
        rootBackslash,
      ),
      isFalse,
    );
    // Keluar lewat .. dari staging bukan staging.
    expect(
      PendingQueue.isStagingPath(
        r'C:\Users\matt\AppData\Roaming\MeshDrop\staging\..\asli\file.txt',
        rootBackslash,
      ),
      isFalse,
    );
    // Akar staging itu sendiri bukan salinan.
    expect(
      PendingQueue.isStagingPath(
        r'C:\Users\matt\AppData\Roaming\MeshDrop\staging',
        rootBackslash,
      ),
      isFalse,
    );
  });
}
