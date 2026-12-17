/// Tes integrasi Raphael v0.2.0: endpoint pairing (kode hanya tampil
/// di layar penerima) + autentikasi clipboard masuk (bukti tanda
/// tangan nonce, trusted-only) di LocalTransferServer.
///
/// Loopback plaintext hanya lewat allowPlaintextForTests; produksi
/// wajib TLS terpaku. Identitas palsu dari fake_identity.dart.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart';

import 'package:lan_file_drop_mesh/core/server/local_transfer_server.dart';
import 'package:lan_file_drop_mesh/features/pairing/pairing_service.dart';
import 'package:lan_file_drop_mesh/features/pairing/trusted_device_store.dart'
    hide normalizeFingerprint;
import 'package:lan_file_drop_mesh/features/transfer/transfer_models.dart';
import 'package:lan_file_drop_mesh/features/transfer/transfer_security.dart';

import 'fake_identity.dart';

class _StoreLookup implements TrustedPeerLookup {
  _StoreLookup(this.store);
  final TrustedDeviceStore store;
  @override
  Future<TrustedPeerRecord?> byFingerprint(String fingerprint) async {
    final device = store.deviceForFingerprint(fingerprint);
    if (device == null) return null;
    return TrustedPeerRecord(
      id: device.deviceId,
      name: device.name,
      fingerprint: device.fingerprint,
      certificateDerBytes: device.certificateDer,
    );
  }
}

void main() {
  final receiver = FakeIdentitySigner('receiver');
  final sender = FakeIdentitySigner('sender');

  late Directory inbox;
  late TrustedDeviceStore store;
  late PairingService pairing;
  late LocalTransferServer server;
  late int port;
  PairingSession? shownSession;

  Future<Map<String, dynamic>> postJson(
      String path, Map<String, Object?> body) async {
    final client = HttpClient();
    try {
      final request =
          await client.postUrl(Uri.parse('http://127.0.0.1:$port$path'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      return {
        'status': response.statusCode,
        ...jsonDecode(text) as Map<String, dynamic>,
      };
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, Object?>> signedBody(
    List<int> Function(String nonce) payloadFor, {
    Map<String, Object?> extra = const {},
  }) async {
    final handshake = await postJson(
        '/peer/handshake', {'fromFingerprint': sender.fingerprint});
    final nonce = handshake['nonce'] as String;
    final signature = await sender.sign(payloadFor(nonce));
    return {
      'fromId': 'sender-1',
      'fromName': 'Sender',
      'fromFingerprint': sender.fingerprint,
      'certificate': base64.encode(sender.certificateDerBytes),
      'nonce': nonce,
      'signature': base64.encode(signature),
      ...extra,
    };
  }

  setUp(() async {
    inbox = await Directory.systemTemp.createTemp('lanmesh-pair-in-');
    store = TrustedDeviceStore(InMemoryTrustedDeviceStorage());
    await store.load();
    pairing = PairingService(store);
    shownSession = null;
    server = LocalTransferServer(
      device: DeviceInfo(
        id: 'receiver-1',
        name: 'Receiver',
        os: 'linux',
        appVersion: '0.2.0',
        fingerprint: receiver.fingerprint,
      ),
      downloadDirectory: inbox,
      ownFingerprint: receiver.fingerprint,
      verifier: FakeIdentityVerifier(),
      trustedPeers: _StoreLookup(store),
      allowPlaintextForTests: true,
      pairingService: pairing,
      onPairingSession: (session) => shownSession = session,
      clipboardHandler: (request) async {
        final identity = request.context[
                LocalTransferServer.clipboardIdentityContextKey]
            as VerifiedPeerIdentity?;
        return Response.ok(jsonEncode({'peer': identity?.id}),
            headers: {'content-type': 'application/json'});
      },
    );
    port = await server.start();
  });

  tearDown(() async {
    pairing.dispose();
    await server.stop();
    await inbox.delete(recursive: true);
  });

  test('pairing: kode tidak dikirim lewat jaringan, kode benar = trusted',
      () async {
    final start = await postJson(
      '/pairing/start',
      await signedBody((nonce) => pairingProofPayload(
            action: 'start',
            receiverFingerprint: receiver.fingerprint,
            nonceBase64: nonce,
            senderFingerprint: sender.fingerprint,
          )),
    );
    expect(start['status'], 200);
    expect(start.containsKey('code'), isFalse);
    expect(shownSession, isNotNull);
    final code = shownSession!.code;
    expect(code, hasLength(6));

    final wrong = code == '000000' ? '000001' : '000000';
    final wrongResult = await postJson(
      '/pairing/complete',
      await signedBody(
        (nonce) => pairingProofPayload(
          action: 'complete',
          receiverFingerprint: receiver.fingerprint,
          nonceBase64: nonce,
          senderFingerprint: sender.fingerprint,
          code: wrong,
        ),
        extra: {'code': wrong},
      ),
    );
    expect(wrongResult['status'], 403);
    expect(store.deviceForFingerprint(sender.fingerprint), isNull);

    final okResult = await postJson(
      '/pairing/complete',
      await signedBody(
        (nonce) => pairingProofPayload(
          action: 'complete',
          receiverFingerprint: receiver.fingerprint,
          nonceBase64: nonce,
          senderFingerprint: sender.fingerprint,
          code: code,
        ),
        extra: {'code': code},
      ),
    );
    expect(okResult['status'], 200);
    expect(okResult['paired'], isTrue);
    final record = store.deviceForFingerprint(sender.fingerprint);
    expect(record, isNotNull);
    expect(record!.certificateDer, sender.certificateDerBytes);
  });

  test('clipboard masuk: tanpa bukti/asing ditolak, trusted lolos',
      () async {
    Future<int> clipboardStatus(Map<String, String> headers) async {
      final client = HttpClient();
      try {
        final request = await client
            .getUrl(Uri.parse('http://127.0.0.1:$port/clipboard'));
        headers.forEach(request.headers.set);
        final response = await request.close();
        await response.drain<void>();
        return response.statusCode;
      } finally {
        client.close(force: true);
      }
    }

    expect(await clipboardStatus(const {}), 403);

    Future<Map<String, String>> proofHeaders() async {
      final body = await signedBody((nonce) => clipboardProofPayload(
            receiverFingerprint: receiver.fingerprint,
            nonceBase64: nonce,
            senderFingerprint: sender.fingerprint,
          ));
      return {
        'x-peer-id': body['fromId']! as String,
        'x-peer-name': body['fromName']! as String,
        'x-peer-fingerprint': body['fromFingerprint']! as String,
        'x-peer-certificate': body['certificate']! as String,
        'x-peer-nonce': body['nonce']! as String,
        'x-peer-signature': body['signature']! as String,
      };
    }

    // Bukti valid tapi belum trusted: tetap ditolak.
    expect(await clipboardStatus(await proofHeaders()), 403);

    await store.trust(TrustedDevice(
      deviceId: 'sender-1',
      name: 'Sender',
      fingerprint: sender.fingerprint,
      certificateDer: sender.certificateDerBytes,
      pairedAtMs: 1,
    ));
    expect(await clipboardStatus(await proofHeaders()), 200);
  });
}
