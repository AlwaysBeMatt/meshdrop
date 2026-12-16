/// Loopback round-trip tests for LocalTransferServer + FileTransferClient.
///
/// Run from the Flutter app root once the modules are integrated:
///   flutter test test/transfer_roundtrip_test.dart
/// (needs dev_dependency `flutter_test`, already in the default template;
/// the modules themselves only need shelf + shelf_router.)
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Adjust the package name to the app's pubspec `name:` at integration.
import 'package:lan_file_drop_mesh/core/server/local_transfer_server.dart';
import 'package:lan_file_drop_mesh/features/transfer/file_transfer_client.dart';
import 'package:lan_file_drop_mesh/features/transfer/transfer_models.dart';
import 'package:lan_file_drop_mesh/features/transfer/transfer_security.dart';

import 'fake_identity.dart';

final receiverIdentity = FakeIdentitySigner('receiver');
final senderIdentity = FakeIdentitySigner('sender');
final strangerIdentity = FakeIdentitySigner('stranger');

LocalTransferServer testServer(Directory inbox,
        {Duration sessionTtl = const Duration(minutes: 10),
        OfferApprovalCallback? onOfferRequest,
        int? maxSessionBytes}) =>
    LocalTransferServer(
      device: DeviceInfo(
        id: 'receiver-1',
        name: 'Receiver',
        os: 'linux',
        appVersion: '0.1.2',
        fingerprint: receiverIdentity.fingerprint,
      ),
      downloadDirectory: inbox,
      ownFingerprint: receiverIdentity.fingerprint,
      verifier: FakeIdentityVerifier(),
      trustedPeers: MapTrustedPeerLookup([
        trustedRecord(id: 'sender-1', name: 'Sender', identity: senderIdentity),
      ]),
      allowPlaintextForTests: true,
      onOfferRequest: onOfferRequest,
      sessionTtl: sessionTtl,
      maxSessionBytes: maxSessionBytes,
    );

FileTransferClient testClient(FakeIdentitySigner identity,
        {String id = 'sender-1', String name = 'Sender'}) =>
    FileTransferClient(
      selfId: id,
      selfName: name,
      signer: identity,
      allowPlaintextForTests: true,
    );

void main() {
  late Directory inbox;
  late Directory outbox;
  late LocalTransferServer server;

  setUp(() async {
    inbox = await Directory.systemTemp.createTemp('lanmesh-inbox-');
    outbox = await Directory.systemTemp.createTemp('lanmesh-outbox-');
    server = testServer(inbox);
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    await inbox.delete(recursive: true);
    await outbox.delete(recursive: true);
  });

  test('health returns Peer JSON with the bound dynamic port', () async {
    final client = testClient(senderIdentity);
    final info = await client.fetchHealth('127.0.0.1', server.port);
    expect(info.id, 'receiver-1');
    expect(info.port, server.port);
    expect(server.port, greaterThan(0));
  });

  test('streams a file end-to-end and reports progress', () async {
    final payload = List<int>.generate(3 * 1024 * 1024, (i) => i % 251);
    final file = File('${outbox.path}/payload.bin')
      ..writeAsBytesSync(payload);

    final client = testClient(senderIdentity);
    final events = await client
        .send(
          host: '127.0.0.1',
          port: server.port,
          sources: [FileTransferSource(file)],
        )
        .toList();

    expect(events.last.phase, TransferPhase.sessionDone);
    expect(events.last.overallBytes, payload.length);
    expect(events.last.overallFraction, 1.0);
    final received = File('${inbox.path}/payload.bin');
    expect(await received.readAsBytes(), payload);
    expect(File('${received.path}.part').existsSync(), isFalse);
  });

  test('untrusted peer without approval callback is rejected', () async {
    final file = File('${outbox.path}/nope.txt')..writeAsStringSync('x');
    final stranger =
        testClient(strangerIdentity, id: 'stranger', name: 'Stranger');
    await expectLater(
      stranger.send(
        host: '127.0.0.1',
        port: server.port,
        sources: [FileTransferSource(file)],
      ),
      emitsError(isA<TransferException>()),
    );
    expect(inbox.listSync(), isEmpty);
  });

  test('path-traversal file names are rejected', () {
    expect(() => LocalTransferServer.sanitizeFileName('../evil.sh'),
        throwsFormatException);
    expect(() => LocalTransferServer.sanitizeFileName(r'a\b.txt'),
        throwsFormatException);
    expect(LocalTransferServer.sanitizeFileName('laporan akhir.pdf'),
        'laporan akhir.pdf');
  });

  test('name collision keeps both files', () async {
    File('${inbox.path}/a.txt').writeAsStringSync('old');
    final file = File('${outbox.path}/a.txt')..writeAsStringSync('new');
    final client = testClient(senderIdentity);
    await client
        .send(
            host: '127.0.0.1',
            port: server.port,
            sources: [FileTransferSource(file)])
        .drain<void>();
    expect(File('${inbox.path}/a.txt').readAsStringSync(), 'old');
    expect(File('${inbox.path}/a (1).txt').readAsStringSync(), 'new');
  });

  test('Windows-unsafe file names are rejected', () {
    for (final bad in [
      'CON',
      'con.txt',
      'COM1.log',
      'lpt9',
      'file.txt:evil', // NTFS alternate data stream
      'a|b.txt',
      'a<b>.txt',
      'trailing.',
      'name\u0001.txt',
      '${'a' * 252}.txt', // 256 bytes > 255-byte component limit
    ]) {
      expect(() => LocalTransferServer.sanitizeFileName(bad),
          throwsFormatException,
          reason: bad);
    }
    expect(LocalTransferServer.sanitizeFileName('CONSOLE.txt'),
        'CONSOLE.txt');
    expect(LocalTransferServer.sanitizeFileName('laporan (final).pdf'),
        'laporan (final).pdf');
  });

  test('malformed manifest throws FormatException, never a cast error', () {
    expect(
        () => TransferOffer.fromJson({
              'fromId': 'x',
              'files': 'bukan-list',
            }),
        throwsFormatException);
    expect(
        () => TransferOffer.fromJson({
              'fromId': 'x',
              'files': ['bukan-objek'],
            }),
        throwsFormatException);
    expect(
        () => TransferOffer.fromJson({
              'fromId': 'x',
              'files': [
                {'name': 'a.txt', 'size': 'sepuluh'}
              ],
            }),
        throwsFormatException);
    expect(
        () => TransferOffer.fromJson({
              'fromId': 'x',
              'files': [
                {'name': 'a.txt'}
              ],
            }),
        throwsFormatException);
    expect(
        () => TransferOffer.fromJson({
              'fromId': 'x',
              'files': [
                {'name': 'a.txt', 'size': 1.5}
              ],
            }),
        throwsFormatException);
  });

  Future<(int, Map<String, dynamic>)> rawPost(
      int port, String path, Object body,
      {Map<String, String> headers = const {}}) async {
    final http = HttpClient();
    try {
      final request =
          await http.post('127.0.0.1', port, path);
      headers.forEach(request.headers.set);
      if (body is String) {
        request.write(body);
      } else {
        final bytes = body as List<int>;
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close();
      final text = await utf8.decoder.bind(response).join();
      return (
        response.statusCode,
        text.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(text) as Map<String, dynamic>
      );
    } finally {
      http.close(force: true);
    }
  }

  /// Handshake + signed offer JSON, like the real client sends.
  Future<String> signedOfferJson(
    int port,
    List<Map<String, Object?>> files, {
    FakeIdentitySigner? identity,
    String fromId = 'sender-1',
    String fromName = 'Sender',
  }) async {
    final signer = identity ?? senderIdentity;
    final (hsStatus, hs) = await rawPost(port, '/peer/handshake',
        jsonEncode({'fromFingerprint': signer.fingerprint}));
    expect(hsStatus, 200);
    final offer = TransferOffer(
      fromId: fromId,
      fromName: fromName,
      files: [
        for (final f in files)
          TransferFileManifest(
            name: f['name'] as String,
            size: f['size'] as int,
            mime: f['mime'] as String? ?? 'application/octet-stream',
          ),
      ],
    );
    final signature = await signer.sign(offerProofPayload(
      receiverFingerprint: receiverIdentity.fingerprint,
      nonceBase64: hs['nonce'] as String,
      senderFingerprint: signer.fingerprint,
      manifestHashHex: offer.manifestHashHex,
    ));
    return jsonEncode(TransferOffer(
      fromId: offer.fromId,
      fromName: offer.fromName,
      files: offer.files,
      fromFingerprint: signer.fingerprint,
      certificateBase64: base64.encode(signer.certificateDerBytes),
      nonceBase64: hs['nonce'] as String,
      signatureBase64: base64.encode(signature),
    ).toJson());
  }

  Future<Map<String, String>> uploadHeaders(
    Map<String, dynamic> offer,
    String fileName, {
    FakeIdentitySigner? identity,
  }) async {
    final signer = identity ?? senderIdentity;
    final signature = await signer.sign(uploadProofPayload(
      sessionId: offer['sessionId'] as String,
      uploadNonceBase64: offer['uploadNonce'] as String,
      senderFingerprint: signer.fingerprint,
      fileName: fileName,
    ));
    return {
      'x-session-token': offer['sessionToken'] as String,
      'x-file-name': Uri.encodeComponent(fileName),
      'x-peer-fingerprint': signer.fingerprint,
      'x-peer-signature': base64.encode(signature),
    };
  }

  test('broken manifest and size < -1 get 400, not 500', () async {
    final (brokenStatus, _) =
        await rawPost(server.port, '/transfer/offer', '{ini bukan json');
    expect(brokenStatus, 400);

    final (listStatus, _) =
        await rawPost(server.port, '/transfer/offer', '[1,2,3]');
    expect(listStatus, 400);

    final (sizeStatus, _) = await rawPost(
        server.port,
        '/transfer/offer',
        jsonEncode({
          'fromId': 'sender-1',
          'fromName': 'Sender',
          'files': [
            {'name': 'a.txt', 'size': -2, 'mime': 'text/plain'}
          ],
        }));
    expect(sizeStatus, 400);
  });

  test('failed validation does not burn the manifest slot', () async {
    final (offerStatus, offer) = await rawPost(
        server.port,
        '/transfer/offer',
        await signedOfferJson(server.port, [
          {'name': 'retry.txt', 'size': 3, 'mime': 'text/plain'}
        ]));
    expect(offerStatus, 200);
    final headers = await uploadHeaders(offer, 'retry.txt');

    // Wrong length first: 400, and the slot must survive.
    final (badStatus, _) = await rawPost(
        server.port, '/transfer/upload', utf8.encode('terlalu panjang'),
        headers: headers);
    expect(badStatus, 400);

    final (goodStatus, _) = await rawPost(
        server.port, '/transfer/upload', utf8.encode('abc'),
        headers: headers);
    expect(goodStatus, 200);
    expect(File('${inbox.path}/retry.txt').readAsStringSync(), 'abc');
  });

  test('parallel sessions with the same name never collide', () async {
    final dirA = await Directory('${outbox.path}/a').create();
    final dirB = await Directory('${outbox.path}/b').create();
    final fileA = File('${dirA.path}/sama.bin')
      ..writeAsBytesSync(List<int>.filled(1024 * 1024, 1));
    final fileB = File('${dirB.path}/sama.bin')
      ..writeAsBytesSync(List<int>.filled(1024 * 1024, 2));
    final clientA = testClient(senderIdentity);
    final clientB = testClient(senderIdentity);
    await Future.wait([
      clientA
          .send(
              host: '127.0.0.1',
              port: server.port,
              sources: [FileTransferSource(fileA)])
          .drain<void>(),
      clientB
          .send(
              host: '127.0.0.1',
              port: server.port,
              sources: [FileTransferSource(fileB)])
          .drain<void>(),
    ]);
    final first = File('${inbox.path}/sama.bin').readAsBytesSync();
    final second = File('${inbox.path}/sama (1).bin').readAsBytesSync();
    expect({first.first, second.first}, {1, 2});
    expect(first.length, 1024 * 1024);
    expect(second.length, 1024 * 1024);
  });

  test('session TTL slides with validated upload activity', () async {
    final sliding =
        testServer(inbox, sessionTtl: const Duration(milliseconds: 600));
    await sliding.start();
    try {
      final (_, offer) = await rawPost(
          sliding.port,
          '/transfer/offer',
          await signedOfferJson(sliding.port, [
            {'name': 'satu.txt', 'size': 1, 'mime': 'text/plain'},
            {'name': 'dua.txt', 'size': 1, 'mime': 'text/plain'},
          ]));
      Future<int> upload(String name) async {
        final (status, _) = await rawPost(
            sliding.port, '/transfer/upload', utf8.encode('x'),
            headers: await uploadHeaders(offer, name));
        return status;
      }

      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(await upload('satu.txt'), 200);
      // 800 ms after the offer (past the original 600 ms TTL) but only
      // 400 ms after the first upload: sliding TTL keeps it alive.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(await upload('dua.txt'), 200);
    } finally {
      await sliding.stop();
    }
  });

  test('stored name is capped so name + .part fits 255 bytes', () {
    int bytes(String s) => utf8.encode(s).length;
    for (var total = 251; total <= 255; total++) {
      final name = '${'a' * (total - 4)}.txt';
      expect(bytes(name), total);
      // The manifest name itself is valid...
      expect(LocalTransferServer.sanitizeFileName(name), name);
      // ...and the stored name leaves room for `.part`.
      final stored = LocalTransferServer.capStoredFileName(name);
      expect(bytes(stored), 250, reason: 'total=$total');
      expect(bytes('$stored.part'), 255, reason: 'total=$total');
      expect(stored.endsWith('.txt'), isTrue);
      // Collision candidates are re-capped, suffix included.
      final first =
          LocalTransferServer.capStoredFileName(name, counter: 1);
      expect(bytes(first), 250, reason: 'total=$total counter=1');
      expect(first.endsWith(' (1).txt'), isTrue);
      final tenth =
          LocalTransferServer.capStoredFileName(name, counter: 10);
      expect(bytes(tenth), 250, reason: 'total=$total counter=10');
      expect(tenth.endsWith(' (10).txt'), isTrue);
    }
    // Short names are untouched, with or without a collision suffix.
    expect(LocalTransferServer.capStoredFileName('a.txt'), 'a.txt');
    expect(LocalTransferServer.capStoredFileName('a.txt', counter: 1),
        'a (1).txt');
    // No extension: the whole name is the stem.
    expect(bytes(LocalTransferServer.capStoredFileName('a' * 255)), 250);
    // Multibyte characters are never split: 125 x 2-byte 'é' + '.txt'
    // is 254 bytes; the cap keeps 123 whole 'é' (246 bytes) + '.txt'.
    final multibyte = '${'é' * 125}.txt';
    final cappedMulti = LocalTransferServer.capStoredFileName(multibyte);
    expect(cappedMulti, '${'é' * 123}.txt');
    expect(bytes('$cappedMulti.part'), 255);
    // Odd boundary: 'a' + 125 x 'é' + '.txt' = 255 bytes; one more 'é'
    // would bust the stem budget, so the result is 249 bytes, valid.
    final odd = 'a${'é' * 125}.txt';
    final cappedOdd = LocalTransferServer.capStoredFileName(odd);
    expect(cappedOdd, 'a${'é' * 122}.txt');
    expect(bytes(cappedOdd), 249);
    // A cut landing after a dot must not leave a trailing dot
    // (Windows would strip it and silently rename the file).
    final dotted = '${'a' * 245}.${'b' * 5}.txt';
    expect(bytes(dotted), 255);
    final cappedDotted = LocalTransferServer.capStoredFileName(dotted);
    expect(cappedDotted, '${'a' * 245}.txt');
  });

  test('251-255 byte names upload fine, collision included', () async {
    int bytes(String s) => utf8.encode(s).length;
    final longName = '${'a' * 251}.txt'; // 255 bytes: .part used to 500
    Future<String> uploadLong(String content) async {
      final (offerStatus, offer) = await rawPost(
          server.port,
          '/transfer/offer',
          await signedOfferJson(server.port, [
            {'name': longName, 'size': content.length, 'mime': 'text/plain'}
          ]));
      expect(offerStatus, 200);
      final (status, result) = await rawPost(
          server.port, '/transfer/upload', utf8.encode(content),
          headers: await uploadHeaders(offer, longName));
      expect(status, 200, reason: 'long name must not 500 on .part');
      return result['savedAs'] as String;
    }

    final savedFirst = await uploadLong('satu');
    expect(bytes(savedFirst), 250);
    expect(savedFirst.endsWith('.txt'), isTrue);
    expect(File('${inbox.path}/$savedFirst').readAsStringSync(), 'satu');

    // Same long name again: collision candidate also fits with .part.
    final savedSecond = await uploadLong('dua!');
    expect(bytes(savedSecond), 250);
    expect(savedSecond.endsWith(' (1).txt'), isTrue);
    expect(File('${inbox.path}/$savedSecond').readAsStringSync(), 'dua!');
    expect(
        inbox.listSync().where((e) => e.path.endsWith('.part')), isEmpty);
  });
}
