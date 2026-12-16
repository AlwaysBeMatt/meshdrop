/// Test ClipboardSyncManager + codec. Murni Dart, jalankan dengan
/// `dart test` (butuh dev_dependency: test, crypto).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

// Sesuaikan path import dengan struktur final lib/features/clipboard/.
import 'package:lan_file_drop_mesh/features/clipboard/clipboard_adapter.dart';
import 'package:lan_file_drop_mesh/features/clipboard/clipboard_message.dart';
import 'package:lan_file_drop_mesh/features/clipboard/clipboard_sync_manager.dart';

class FakeClipboard implements ClipboardAdapter {
  ClipboardContent? current;
  int writeCount = 0;

  @override
  Future<ClipboardContent?> read() async => current;

  @override
  Future<void> write(ClipboardContent content) async {
    writeCount++;
    current = content;
  }
}

Uint8List fakePng([int seed = 1]) => Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, seed, seed, seed,
    ]);

String wire(String fromId, ClipboardContent content) => ClipboardMessage(
      fromId: fromId,
      content: content,
      declaredSha256: content.sha256Hex,
    ).encode();

void main() {
  late FakeClipboard clipboard;
  late ClipboardSyncManager manager;
  late List<String> sent;

  setUp(() async {
    clipboard = FakeClipboard();
    manager = ClipboardSyncManager(
      selfId: 'rio-device',
      adapter: clipboard,
      pollInterval: const Duration(days: 1), // polling manual di test
      isTrustedFingerprint: (fp) =>
          const {'fp-peer-a', 'fp-peer-b', 'fp-peer-c'}.contains(fp),
    );
    sent = [];
    manager.registerConnection(sent.add,
        connectionId: 'peer-a',
        identity: const VerifiedPeerIdentity(
            peerId: 'peer-a', fingerprint: 'fp-peer-a'));
    // Koneksi asal terverifikasi untuk pesan masuk dari peer-b.
    manager.registerConnection((_) {},
        connectionId: 'peer-b-conn',
        identity: const VerifiedPeerIdentity(
            peerId: 'peer-b', fingerprint: 'fp-peer-b'));
    await manager.start();
    await manager.setEnabled(true); // opt-in eksplisit
  });

  tearDown(() => manager.dispose());

  test('baseline saat start tidak disiarkan', () async {
    final cb = FakeClipboard()..current = ClipboardContent.text('lama');
    final m = ClipboardSyncManager(
        selfId: 'x',
        adapter: cb,
        isTrustedFingerprint: (fp) => fp == 'fp-peer-a');
    final out = <String>[];
    m.registerConnection(out.add,
        identity: const VerifiedPeerIdentity(
            peerId: 'peer-a', fingerprint: 'fp-peer-a'));
    await m.start();
    await m.setEnabled(true);
    await m.pollOnce();
    expect(out, isEmpty);
    await m.dispose();
  });

  test('salinan lokal baru disiarkan sekali, poll berikutnya diam',
      () async {
    clipboard.current = ClipboardContent.text('halo mesh');
    await manager.pollOnce();
    await manager.pollOnce();
    expect(sent, hasLength(1));
    final decoded = jsonDecode(sent.single) as Map<String, Object?>;
    expect(decoded['type'], 'clipboard');
    expect(decoded['kind'], 'text');
    expect(decoded['fromId'], 'rio-device');
    expect(decoded['data'], 'halo mesh');
    expect(decoded['sha256'],
        ClipboardContent.text('halo mesh').sha256Hex);
  });

  test('pesan remote diterapkan dan TIDAK disiarkan balik saat polling',
      () async {
    final applied =
        await manager.handleRawMessage(wire('peer-b', ClipboardContent.text('dari B')), originConnectionId: 'peer-b-conn');
    expect(applied, isTrue);
    expect(clipboard.current?.textValue, 'dari B');
    // Tidak ada relay; polling setelah apply juga harus diam.
    final relayed = sent.length;
    await manager.pollOnce();
    expect(sent, hasLength(relayed));
  });

  test('duplikat remote yang sama dibuang (anti-loop relay)', () async {
    final raw = wire('peer-b', ClipboardContent.text('loop?'));
    expect(await manager.handleRawMessage(raw, originConnectionId: 'peer-b-conn'), isTrue);
    expect(await manager.handleRawMessage(raw, originConnectionId: 'peer-b-conn'), isFalse);
    expect(clipboard.writeCount, 1);
  });

  test('pesan dari diri sendiri dibuang', () async {
    final raw = wire('rio-device', ClipboardContent.text('echo'));
    expect(await manager.handleRawMessage(raw, originConnectionId: 'peer-b-conn'), isFalse);
    expect(clipboard.writeCount, 0);
  });

  test('hash tidak cocok dibuang', () async {
    final tampered = jsonEncode({
      'type': 'clipboard',
      'kind': 'text',
      'sha256': '0' * 64,
      'fromId': 'peer-b',
      'data': 'palsu',
    });
    expect(await manager.handleRawMessage(tampered, originConnectionId: 'peer-b-conn'), isFalse);
    expect(clipboard.writeCount, 0);
  });

  test('PNG valid diterapkan; PNG tanpa signature dibuang', () async {
    expect(
        await manager.handleRawMessage(
            wire('peer-b', ClipboardContent.png(fakePng())),
            originConnectionId: 'peer-b-conn'),
        isTrue);
    expect(clipboard.current?.kind, ClipboardKind.png);

    final notPng = ClipboardContent.png(Uint8List.fromList([1, 2, 3, 4]));
    expect(await manager.handleRawMessage(wire('peer-b', notPng), originConnectionId: 'peer-b-conn'), isFalse);
  });

  test('tidak ada relay pihak ketiga (trust laundering ditolak)', () async {
    final other = <String>[];
    manager.registerConnection(other.add,
        connectionId: 'peer-c',
        identity: const VerifiedPeerIdentity(
            peerId: 'peer-c', fingerprint: 'fp-peer-c'));
    // Pesan mengaku dari peer-b tapi datang lewat koneksi peer-a:
    // penulis tidak terverifikasi di koneksi itu -> ditolak.
    final laundered = await manager.handleRawMessage(
      wire('peer-b', ClipboardContent.text('relay')),
      originConnectionId: 'peer-a',
    );
    expect(laundered, isFalse);
    expect(clipboard.writeCount, 0);
    // Pesan sah dari peer-b diterapkan, tapi tidak diteruskan ke peer-c.
    final applied = await manager.handleRawMessage(
      wire('peer-b', ClipboardContent.text('langsung')),
      originConnectionId: 'peer-b-conn',
    );
    expect(applied, isTrue);
    expect(other, isEmpty);
  });

  test('toggle mati: tidak terima, tidak kirim', () async {
    await manager.setEnabled(false);
    expect(
        await manager.handleRawMessage(
            wire('peer-b', ClipboardContent.text('x')),
            originConnectionId: 'peer-b-conn'),
        isFalse);
    clipboard.current = ClipboardContent.text('lokal');
    await manager.pollOnce();
    expect(sent, isEmpty);
  });

  test('user menyalin ulang konten lama setelah konten lain tetap disiarkan',
      () async {
    clipboard.current = ClipboardContent.text('A');
    await manager.pollOnce();
    clipboard.current = ClipboardContent.text('B');
    await manager.pollOnce();
    clipboard.current = ClipboardContent.text('A');
    await manager.pollOnce();
    expect(sent, hasLength(3));
  });

  test('payload rusak / bukan JSON tidak menjatuhkan manager', () async {
    expect(await manager.handleRawMessage('bukan json'), isFalse);
    expect(await manager.handleRawMessage('{"type":"lain"}'), isFalse);
    expect(await manager.handleRawMessage('[]'), isFalse);
  });

  test('default mati: start tanpa opt-in tidak kirim/terima', () async {
    final cb = FakeClipboard();
    final m = ClipboardSyncManager(
        selfId: 'x',
        adapter: cb,
        isTrustedFingerprint: (fp) => fp == 'fp-peer-b');
    final out = <String>[];
    m.registerConnection(out.add,
        connectionId: 'b',
        identity: const VerifiedPeerIdentity(
            peerId: 'peer-b', fingerprint: 'fp-peer-b'));
    await m.start(); // tanpa setEnabled(true)
    expect(m.enabled, isFalse);
    expect(
        await m.handleRawMessage(wire('peer-b', ClipboardContent.text('x')),
            originConnectionId: 'b'),
        isFalse);
    cb.current = ClipboardContent.text('lokal');
    await m.pollOnce();
    expect(out, isEmpty);
    await m.dispose();
  });

  test('peer asing / tanpa identitas ditolak walau toggle nyala', () async {
    manager.registerConnection((_) {},
        connectionId: 'asing',
        identity: const VerifiedPeerIdentity(
            peerId: 'peer-asing', fingerprint: 'fp-asing'));
    manager.registerConnection((_) {}, connectionId: 'tanpa-identitas');
    expect(
        await manager.handleRawMessage(
            wire('peer-asing', ClipboardContent.text('x')),
            originConnectionId: 'asing'),
        isFalse);
    expect(
        await manager.handleRawMessage(
            wire('peer-b', ClipboardContent.text('y')),
            originConnectionId: 'tanpa-identitas'),
        isFalse);
    expect(
        await manager.handleRawMessage(
            wire('peer-b', ClipboardContent.text('z'))),
        isFalse);
    expect(clipboard.writeCount, 0);
  });

  test('siaran hanya ke koneksi trusted', () async {
    final asing = <String>[];
    manager.registerConnection(asing.add,
        connectionId: 'asing',
        identity: const VerifiedPeerIdentity(
            peerId: 'peer-asing', fingerprint: 'fp-asing'));
    clipboard.current = ClipboardContent.text('rahasia');
    await manager.pollOnce();
    expect(sent, hasLength(1)); // peer-a trusted
    expect(asing, isEmpty);
  });
}
