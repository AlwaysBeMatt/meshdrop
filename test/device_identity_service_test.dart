// Tes modul identitas Aoi, dikembalikan ke paket di v0.2.1 (sempat
// hilang dari zip v0.2.0 — temuan checker Roxy) dan disesuaikan:
// `privateKeyPem` sekarang field privat, jadi tes tidak lagi membaca
// private key mentah; kesamaan identitas dibuktikan lewat
// fingerprint + tanda tangan. Belum dijalankan (mesin tim belum
// punya Flutter/Dart SDK) — antrean verifikasi di mesin Matt.

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_file_drop_mesh/core/platform/device_identity_service.dart';

class _MemoryStore implements IdentitySecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _FailingStore implements IdentitySecretStore {
  @override
  Future<String?> read(String key) async =>
      throw StateError('keyring tidak tersedia');

  @override
  Future<void> write(String key, String value) async =>
      throw StateError('keyring tidak tersedia');

  @override
  Future<void> delete(String key) async =>
      throw StateError('keyring tidak tersedia');
}

void main() {
  group('fingerprint helpers', () {
    test('fingerprintOfDer adalah SHA-256 hex', () {
      final der = utf8.encode('sertifikat-contoh');
      expect(fingerprintOfDer(der), sha256.convert(der).toString());
      expect(fingerprintOfDer(der).length, 64);
    });

    test('normalize + matches toleran format, ketat isi', () {
      final pin = 'ab' * 32;
      expect(fingerprintMatches(pin.toUpperCase(), pin), isTrue);
      expect(
        fingerprintMatches(
          pin.replaceAllMapped(
            RegExp(r'..'),
            (m) => '${m.group(0)}:',
          ),
          pin,
        ),
        isTrue,
      );
      expect(fingerprintMatches('cd' * 32, pin), isFalse);
      expect(fingerprintMatches('', pin), isFalse);
      expect(fingerprintMatches(pin, ''), isFalse);
      expect(fingerprintMatches('ab', 'ab'), isFalse); // bukan SHA-256
    });

    test('formatFingerprint mengelompokkan 4 hex huruf besar', () {
      expect(formatFingerprint('abcdef0123456789'), 'ABCD EF01 2345 6789');
    });

    test('pemToDer membuang header/footer dan decode base64', () {
      final der = [1, 2, 3, 250, 251];
      final pem = '-----BEGIN CERTIFICATE-----\n'
          '${base64.encode(der)}\n'
          '-----END CERTIFICATE-----\n';
      expect(pemToDer(pem), der);
      expect(() => pemToDer(''), throwsFormatException);
    });
  });

  group('DeviceIdentityService', () {
    test('generate sekali, lalu load mengembalikan fingerprint sama',
        () async {
      final store = _MemoryStore();
      final service = DeviceIdentityService(store: store);

      final first = await service.loadOrCreate('device-uuid-1');
      expect(first.certificatePem, contains('BEGIN CERTIFICATE'));
      // Private key tidak terekspos: yang keluar hanya tanda tangan.
      expect(await first.signPayload(utf8.encode('nonce')), isNotEmpty);
      expect(first.fingerprintSha256.length, 64);
      expect(
        first.fingerprintSha256,
        fingerprintOfDer(pemToDer(first.certificatePem)),
      );

      final second = await service.loadOrCreate('device-uuid-1');
      expect(second.fingerprintSha256, first.fingerprintSha256);
      expect(second.certificatePem, first.certificatePem);
    });

    test('resetIdentity memaksa identitas baru (fingerprint berubah)',
        () async {
      final store = _MemoryStore();
      final service = DeviceIdentityService(store: store);
      final first = await service.loadOrCreate('device-uuid-1');
      await service.resetIdentity();
      final second = await service.loadOrCreate('device-uuid-1');
      expect(second.fingerprintSha256, isNot(first.fingerprintSha256));
    });

    test('secure storage gagal = fail-closed, bukan fallback plaintext',
        () async {
      final service = DeviceIdentityService(store: _FailingStore());
      await expectLater(
        service.loadOrCreate('device-uuid-1'),
        throwsStateError,
      );
    });
  });

  group('pinning guards', () {
    test('pinnedHttpClient menolak pin kosong/tidak valid', () {
      expect(() => pinnedHttpClient(''), throwsArgumentError);
      expect(() => pinnedHttpClient('abcd'), throwsArgumentError);
    });

    test('connectPinnedWebSocket menolak ws:// plaintext', () async {
      await expectLater(
        connectPinnedWebSocket(
          Uri.parse('ws://192.168.1.10:1234/clipboard'),
          'ab' * 32,
        ),
        throwsArgumentError,
      );
    });
  });
}
