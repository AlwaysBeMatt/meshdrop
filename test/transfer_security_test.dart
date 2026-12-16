/// v0.1.2 security tests: handshake proof, pending-offer gate,
/// byte-counting auto-abort, TLS pinning helpers.
///
/// Run from the Flutter app root:
///   flutter test test/transfer_security_test.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:lan_file_drop_mesh/core/server/local_transfer_server.dart';
import 'package:lan_file_drop_mesh/features/transfer/file_transfer_client.dart';
import 'package:lan_file_drop_mesh/features/transfer/transfer_models.dart';
import 'package:lan_file_drop_mesh/features/transfer/transfer_security.dart';

import 'fake_identity.dart';

void main() {
  final receiver = FakeIdentitySigner('receiver');
  final sender = FakeIdentitySigner('sender');
  final stranger = FakeIdentitySigner('stranger');

  group('fingerprint helpers', () {
    test('normalize accepts colon/space/uppercase, rejects junk', () {
      final fp = sender.fingerprint;
      expect(normalizeFingerprint(formatFingerprint(fp)), fp);
      expect(normalizeFingerprint(fp.toUpperCase()), fp);
      expect(normalizeFingerprint('bukan-fingerprint'), isNull);
      expect(normalizeFingerprint('ab' * 31), isNull);
    });

    test('pinning check is exact SHA-256 of DER', () {
      final der = utf8.encode('fake-der-bytes');
      expect(isPinnedCertificate(der, sha256Hex(der)), isTrue);
      expect(isPinnedCertificate(der, sender.fingerprint), isFalse);
      expect(isPinnedCertificate(der, 'junk'), isFalse);
    });
  });

  group('PendingOfferGate', () {
    test('one pending per peer, cooldown after rejection', () {
      var now = DateTime(2026, 12, 16, 11);
      final gate = PendingOfferGate(
        cooldown: const Duration(seconds: 60),
        clock: () => now,
      );
      expect(gate.tryAcquire(sender.fingerprint).allowed, isTrue);
      expect(gate.tryAcquire(sender.fingerprint).decision,
          PendingGateDecision.alreadyPending);
      // A different peer is unaffected.
      expect(gate.tryAcquire(stranger.fingerprint).allowed, isTrue);
      gate.complete(stranger.fingerprint, accepted: true);

      gate.complete(sender.fingerprint, accepted: false);
      final cooling = gate.tryAcquire(sender.fingerprint);
      expect(cooling.decision, PendingGateDecision.coolingDown);
      expect(cooling.retryAfter, const Duration(seconds: 60));

      now = now.add(const Duration(seconds: 61));
      expect(gate.tryAcquire(sender.fingerprint).allowed, isTrue);
      gate.complete(sender.fingerprint, accepted: true);
      // Acceptance clears cooldown: immediate re-acquire works.
      expect(gate.tryAcquire(sender.fingerprint).allowed, isTrue);
    });

    test('global pending cap', () {
      final gate = PendingOfferGate(maxPendingTotal: 2);
      expect(gate.tryAcquire(FakeIdentitySigner('a').fingerprint).allowed,
          isTrue);
      expect(gate.tryAcquire(FakeIdentitySigner('b').fingerprint).allowed,
          isTrue);
      expect(gate.tryAcquire(FakeIdentitySigner('c').fingerprint).decision,
          PendingGateDecision.tooManyPending);
    });
  });

  group('PeerAuthenticator', () {
    PeerAuthenticator auth({DateTime Function()? clock}) => PeerAuthenticator(
          ownFingerprint: receiver.fingerprint,
          verifier: FakeIdentityVerifier(),
          trustedPeers: MapTrustedPeerLookup([
            trustedRecord(id: 'sender-1', name: 'Sender', identity: sender),
          ]),
          clock: clock,
        );

    Future<VerifiedPeerIdentity?> prove(
      PeerAuthenticator a,
      FakeIdentitySigner identity, {
      String claimedId = 'sender-1',
      String? nonceOverride,
      bool tamperManifest = false,
    }) async {
      final nonce = a.issueChallenge(identity.fingerprint)!;
      final payload = offerProofPayload(
        receiverFingerprint: receiver.fingerprint,
        nonceBase64: nonce,
        senderFingerprint: identity.fingerprint,
        manifestHashHex: tamperManifest ? 'ff' * 32 : 'aa' * 32,
      );
      final signature = await identity.sign(payload);
      return a.verifyProof(
        claimedId: claimedId,
        claimedName: 'Sender',
        claimedFingerprint: identity.fingerprint,
        certificateDerBytes: identity.certificateDerBytes,
        nonceBase64: nonceOverride ?? nonce,
        signature: signature,
        payloadFor: (n) => offerProofPayload(
          receiverFingerprint: receiver.fingerprint,
          nonceBase64: n,
          senderFingerprint: identity.fingerprint,
          manifestHashHex: 'aa' * 32,
        ),
      );
    }

    test('trusted proof verifies; nonce is single-use (no replay)',
        () async {
      final a = auth();
      final identity = await prove(a, sender);
      expect(identity?.trusted, isTrue);
      // Same nonce again: consumed, even with a valid signature.
      final nonce = a.issueChallenge(sender.fingerprint)!;
      final payload = offerProofPayload(
        receiverFingerprint: receiver.fingerprint,
        nonceBase64: nonce,
        senderFingerprint: sender.fingerprint,
        manifestHashHex: 'aa' * 32,
      );
      final signature = await sender.sign(payload);
      Future<VerifiedPeerIdentity?> verify() => a.verifyProof(
            claimedId: 'sender-1',
            claimedName: 'Sender',
            claimedFingerprint: sender.fingerprint,
            certificateDerBytes: sender.certificateDerBytes,
            nonceBase64: nonce,
            signature: signature,
            payloadFor: (_) => payload,
          );
      expect(await verify(), isNotNull);
      expect(await verify(), isNull, reason: 'replayed nonce must fail');
    });

    test('foreign proof verifies as untrusted; spoofed trusted id '
        'with a foreign key is not auto-trusted', () async {
      final a = auth();
      final foreign = await prove(a, stranger, claimedId: 'stranger');
      expect(foreign?.trusted, isFalse);
      // Stranger claims the trusted device id: proof is for the
      // stranger key, so this must come back untrusted (pop-up path),
      // never auto-accepted.
      final spoof = await prove(a, stranger, claimedId: 'sender-1');
      expect(spoof?.trusted, isFalse);
    });

    test('tampered manifest and expired nonce fail', () async {
      final a = auth();
      expect(await prove(a, sender, tamperManifest: true), isNull);

      var now = DateTime(2026, 12, 16, 11);
      final expiring = auth(clock: () => now);
      final nonce = expiring.issueChallenge(sender.fingerprint)!;
      now = now.add(const Duration(seconds: 61));
      final payload = offerProofPayload(
        receiverFingerprint: receiver.fingerprint,
        nonceBase64: nonce,
        senderFingerprint: sender.fingerprint,
        manifestHashHex: 'aa' * 32,
      );
      final result = await expiring.verifyProof(
        claimedId: 'sender-1',
        claimedName: 'Sender',
        claimedFingerprint: sender.fingerprint,
        certificateDerBytes: sender.certificateDerBytes,
        nonceBase64: nonce,
        signature: await sender.sign(payload),
        payloadFor: (_) => payload,
      );
      expect(result, isNull);
    });
  });

  group('server integration (loopback, plaintext test flag)', () {
    late Directory inbox;
    late Directory outbox;

    LocalTransferServer makeServer({
      OfferApprovalCallback? onOfferRequest,
      int? maxSessionBytes,
    }) =>
        LocalTransferServer(
          device: DeviceInfo(
            id: 'receiver-1',
            name: 'Receiver',
            os: 'linux',
            appVersion: '0.1.2',
            fingerprint: receiver.fingerprint,
          ),
          downloadDirectory: inbox,
          ownFingerprint: receiver.fingerprint,
          verifier: FakeIdentityVerifier(),
          trustedPeers: MapTrustedPeerLookup([
            trustedRecord(id: 'sender-1', name: 'Sender', identity: sender),
          ]),
          allowPlaintextForTests: true,
          onOfferRequest: onOfferRequest,
          maxSessionBytes: maxSessionBytes,
        );

    FileTransferClient makeClient(FakeIdentitySigner identity,
            {String id = 'sender-1', String name = 'Sender'}) =>
        FileTransferClient(
          selfId: id,
          selfName: name,
          signer: identity,
          allowPlaintextForTests: true,
        );

    setUp(() async {
      inbox = await Directory.systemTemp.createTemp('lanmesh-sec-in-');
      outbox = await Directory.systemTemp.createTemp('lanmesh-sec-out-');
    });

    tearDown(() async {
      await inbox.delete(recursive: true);
      await outbox.delete(recursive: true);
    });

    test('server refuses plaintext without the test flag', () async {
      final server = LocalTransferServer(
        device: const DeviceInfo(
            id: 'r', name: 'R', os: 'linux', appVersion: '0.1.2'),
        downloadDirectory: inbox,
        ownFingerprint: receiver.fingerprint,
        verifier: FakeIdentityVerifier(),
      );
      await expectLater(server.start(), throwsStateError);
    });

    test('client refuses to dial without pin or first-contact callback',
        () async {
      final client = FileTransferClient(
        selfId: 'sender-1',
        selfName: 'Sender',
        signer: sender,
      );
      final file = File('${outbox.path}/a.txt')..writeAsStringSync('x');
      await expectLater(
        client.send(
            host: '127.0.0.1', port: 1, sources: [FileTransferSource(file)]),
        emitsError(isA<TransferException>()),
      );
    });

    test('unsigned offer gets 401, no pop-up, no session', () async {
      var prompted = false;
      final server = makeServer(onOfferRequest: (_) async {
        prompted = true;
        return true;
      });
      await server.start();
      try {
        final http = HttpClient();
        final request =
            await http.post('127.0.0.1', server.port, '/transfer/offer');
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode({
          'fromId': 'sender-1',
          'fromName': 'Sender',
          'files': [
            {'name': 'a.txt', 'size': 1, 'mime': 'text/plain'}
          ],
        }));
        final response = await request.close();
        await response.drain<void>();
        http.close(force: true);
        expect(response.statusCode, 401);
        expect(prompted, isFalse);
        expect(inbox.listSync(), isEmpty);
      } finally {
        await server.stop();
      }
    });

    test('foreign device: pop-up once, second offer while pending '
        'gets 429, rejection starts cooldown', () async {
      final promptGate = Completer<bool>();
      var prompts = 0;
      final server = makeServer(onOfferRequest: (_) {
        prompts++;
        return promptGate.future;
      });
      await server.start();
      try {
        final file = File('${outbox.path}/halo.txt')
          ..writeAsStringSync('halo');
        final strangerClient =
            makeClient(stranger, id: 'stranger', name: 'Stranger');
        final first = strangerClient
            .send(
                host: '127.0.0.1',
                port: server.port,
                sources: [FileTransferSource(file)])
            .drain<void>();
        // Wait until the pop-up is actually pending.
        while (prompts == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await expectLater(
          strangerClient.send(
              host: '127.0.0.1',
              port: server.port,
              sources: [FileTransferSource(file)]),
          emitsError(isA<TransferException>()),
          reason: 'second pending offer from same peer must be 429',
        );
        expect(prompts, 1, reason: 'only one pop-up may be shown');

        promptGate.complete(false); // user rejects
        await expectLater(first, throwsA(isA<TransferException>()));

        // Cooldown: an immediate retry is refused without a pop-up.
        await expectLater(
          strangerClient.send(
              host: '127.0.0.1',
              port: server.port,
              sources: [FileTransferSource(file)]),
          emitsError(isA<TransferException>()),
        );
        expect(prompts, 1);
        expect(inbox.listSync(), isEmpty);
      } finally {
        await server.stop();
      }
    });

    test('foreign device accepted via pop-up can upload', () async {
      String? promptedFingerprint;
      final server = makeServer(onOfferRequest: (offer) async {
        promptedFingerprint = offer.fromFingerprint;
        return true;
      });
      await server.start();
      try {
        final file = File('${outbox.path}/halo.txt')
          ..writeAsStringSync('halo');
        await makeClient(stranger, id: 'stranger', name: 'Stranger')
            .send(
                host: '127.0.0.1',
                port: server.port,
                sources: [FileTransferSource(file)])
            .drain<void>();
        expect(promptedFingerprint, stranger.fingerprint);
        expect(File('${inbox.path}/halo.txt').readAsStringSync(), 'halo');
      } finally {
        await server.stop();
      }
    });

    test('chunked oversend beyond declared size is aborted, '
        'nothing is kept, slot survives for retry', () async {
      final server = makeServer();
      await server.start();
      try {
        // Signed offer for a 3-byte file via the real client path is
        // awkward to oversend with, so drive raw HTTP with proof.
        Future<(int, Map<String, dynamic>)> raw(
            String path, Object body,
            {Map<String, String> headers = const {},
            bool chunked = false}) async {
          final http = HttpClient();
          try {
            final request = await http.post('127.0.0.1', server.port, path);
            headers.forEach(request.headers.set);
            if (body is String) {
              request.headers.contentType = ContentType.json;
              request.write(body);
            } else {
              final bytes = body as List<int>;
              if (!chunked) request.contentLength = bytes.length;
              // Two writes with no content-length => chunked encoding.
              final half = bytes.length ~/ 2;
              request.add(bytes.sublist(0, half));
              await request.flush();
              request.add(bytes.sublist(half));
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

        final (_, hs) = await raw('/peer/handshake',
            jsonEncode({'fromFingerprint': sender.fingerprint}));
        final manifest = TransferOffer(
          fromId: 'sender-1',
          fromName: 'Sender',
          files: const [
            TransferFileManifest(name: 'kecil.txt', size: 3, mime: 'text/plain')
          ],
        );
        final signature = await sender.sign(offerProofPayload(
          receiverFingerprint: receiver.fingerprint,
          nonceBase64: hs['nonce'] as String,
          senderFingerprint: sender.fingerprint,
          manifestHashHex: manifest.manifestHashHex,
        ));
        final (offerStatus, offer) = await raw(
            '/transfer/offer',
            jsonEncode(TransferOffer(
              fromId: manifest.fromId,
              fromName: manifest.fromName,
              files: manifest.files,
              fromFingerprint: sender.fingerprint,
              certificateBase64: base64.encode(sender.certificateDerBytes),
              nonceBase64: hs['nonce'] as String,
              signatureBase64: base64.encode(signature),
            ).toJson()));
        expect(offerStatus, 200);

        Future<Map<String, String>> headers() async {
          final sig = await sender.sign(uploadProofPayload(
            sessionId: offer['sessionId'] as String,
            uploadNonceBase64: offer['uploadNonce'] as String,
            senderFingerprint: sender.fingerprint,
            fileName: 'kecil.txt',
          ));
          return {
            'x-session-token': offer['sessionToken'] as String,
            'x-file-name': Uri.encodeComponent('kecil.txt'),
            'x-peer-fingerprint': sender.fingerprint,
            'x-peer-signature': base64.encode(sig),
          };
        }

        // Declared 3 bytes, stream 10 chunked: abort with 413.
        final (overStatus, _) = await raw(
            '/transfer/upload', utf8.encode('0123456789'),
            headers: await headers(), chunked: true);
        expect(overStatus, 413);
        expect(inbox.listSync(), isEmpty,
            reason: 'overshoot must not leave a file or .part behind');

        // Slot survived: the honest 3-byte retry succeeds.
        final (okStatus, _) = await raw(
            '/transfer/upload', utf8.encode('abc'),
            headers: await headers());
        expect(okStatus, 200);
        expect(File('${inbox.path}/kecil.txt').readAsStringSync(), 'abc');
      } finally {
        await server.stop();
      }
    });

    test('session byte cap bounds unknown-size uploads', () async {
      final server = makeServer(maxSessionBytes: 4);
      await server.start();
      try {
        final source = StreamTransferSource(
          name: 'stream.zip',
          openStream: () => Stream.value(utf8.encode('123456')),
        );
        // The cap is only hit mid-upload (unknown size), so progress
        // events legitimately precede the error; assert the terminal
        // error and its 413 instead of an error-first stream.
        await expectLater(
          makeClient(sender)
              .send(host: '127.0.0.1', port: server.port, sources: [source])
              .last,
          throwsA(isA<TransferException>()
              .having((e) => e.statusCode, 'statusCode', 413)),
        );
        expect(inbox.listSync(), isEmpty);
      } finally {
        await server.stop();
      }
    });
  });
}
