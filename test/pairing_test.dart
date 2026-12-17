import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

// Sesuaikan path ini dengan nama package final / posisi file test.
// Asumsi: test ini di test/pairing/, modul di lib/features/pairing/.
import 'package:lan_file_drop_mesh/features/pairing/pairing_service.dart';
import 'package:lan_file_drop_mesh/features/pairing/trusted_device_store.dart';

// DER pura-pura untuk tes; fingerprint-nya SHA-256 asli dari byte ini,
// supaya validasi sha256(DER) == fingerprint benar-benar teruji.
final derA = utf8.encode('fake-der-certificate-a');
final derB = utf8.encode('fake-der-certificate-b');
const fpA =
    'a4e6a3225efdf55446c7677423f6ef04d17a4080e8c9f31541f21dc2b3eec130';
const fpB =
    '95c014ec276cbaab0a296b56e67a48a0568a0e5625a418ef0bb6b12541582413';

TrustedDevice device({
  String id = 'peer-1',
  String name = 'Laptop Matt',
  String fingerprint = fpA,
  List<int>? certificateDer,
  int pairedAtMs = 1000,
}) {
  return TrustedDevice(
    deviceId: id,
    name: name,
    fingerprint: fingerprint,
    certificateDer:
        certificateDer ?? (fingerprint == fpB ? derB : derA),
    pairedAtMs: pairedAtMs,
  );
}

void main() {
  group('normalizeFingerprint', () {
    test('menerima huruf besar dan pemisah, hasil kanonis', () {
      final grouped = List<String>.filled(32, 'AA').join(':');
      expect(normalizeFingerprint(grouped), 'a' * 64);
      expect(normalizeFingerprint(' ${fpA.toUpperCase()} '), fpA);
    });

    test('menolak panjang salah dan non-hex', () {
      expect(() => normalizeFingerprint('abcd'), throwsFormatException);
      expect(
        () => normalizeFingerprint('z' * 64),
        throwsFormatException,
      );
    });

    test('format tampilan berkelompok 4', () {
      expect(formatFingerprintForDisplay(fpA).split(' '), hasLength(16));
    });
  });

  group('TrustedDeviceStore', () {
    test('asing sebelum pairing, trusted sesudah, asing lagi sesudah cabut',
        () async {
      final store = TrustedDeviceStore(InMemoryTrustedDeviceStorage());
      await store.load();
      expect(store.statusFor('peer-1', fpA), TrustStatus.unknown);
      expect(store.canAutoAccept('peer-1', fpA), isFalse);

      await store.trust(device());
      expect(store.statusFor('peer-1', fpA), TrustStatus.trusted);
      expect(store.canAutoAccept('peer-1', fpA), isTrue);

      expect(await store.revoke('peer-1'), isTrue);
      expect(store.statusFor('peer-1', fpA), TrustStatus.unknown);
      expect(await store.revoke('peer-1'), isFalse);
    });

    test('fingerprint beda untuk id dikenal = mismatch, bukan trusted',
        () async {
      final store = TrustedDeviceStore(InMemoryTrustedDeviceStorage());
      await store.trust(device());
      expect(
        store.statusFor('peer-1', fpB),
        TrustStatus.fingerprintMismatch,
      );
      expect(store.canAutoAccept('peer-1', fpB), isFalse);
      // trust() biasa tidak boleh menimpa fingerprint diam-diam.
      await expectLater(
        store.trust(device(fingerprint: fpB)),
        throwsStateError,
      );
      expect(store.statusFor('peer-1', fpA), TrustStatus.trusted);
    });

    test('fingerprint ter-pin trusted walau deviceId berubah', () async {
      final store = TrustedDeviceStore(InMemoryTrustedDeviceStorage());
      await store.trust(device());
      // Kontrak: fingerprint = identitas; deviceId cuma petunjuk.
      expect(store.statusFor('peer-baru', fpA), TrustStatus.trusted);
      expect(store.canAutoAccept('peer-baru', fpA), isTrue);
      // Sebaliknya deviceId dikenal tanpa fingerprint ter-pin tidak cukup.
      expect(store.canAutoAccept('peer-1', fpB), isFalse);
    });

    test('fingerprint milik perangkat lain ditolak', () async {
      final store = TrustedDeviceStore(InMemoryTrustedDeviceStorage());
      await store.trust(device());
      await expectLater(
        store.trust(device(id: 'peer-2')),
        throwsStateError,
      );
    });

    test('fingerprint tidak valid fail-closed jadi unknown', () async {
      final store = TrustedDeviceStore(InMemoryTrustedDeviceStorage());
      await store.trust(device());
      expect(store.statusFor('peer-1', 'bukan-fingerprint'),
          TrustStatus.unknown);
      expect(store.canAutoAccept('peer-1', ''), isFalse);
    });

    test('persist + load roundtrip', () async {
      final storage = InMemoryTrustedDeviceStorage();
      final store = TrustedDeviceStore(storage);
      await store.trust(device());
      await store.trust(device(id: 'peer-2', name: 'HP', fingerprint: fpB));

      final restored = TrustedDeviceStore(storage);
      await restored.load();
      expect(restored.devices, hasLength(2));
      expect(restored.isTrusted('peer-2', fpB), isTrue);
      expect(jsonDecode(storage.contents!)['version'], 2);
    });

    test('data rusak: load melempar dan daftar tetap kosong', () async {
      final store =
          TrustedDeviceStore(InMemoryTrustedDeviceStorage('{"version":99}'));
      await expectLater(store.load(), throwsFormatException);
      expect(store.isEmpty, isTrue);
      expect(store.canAutoAccept('peer-1', fpA), isFalse);
    });

    test('duplikat di data tersimpan ditolak', () async {
      final payload = jsonEncode(<String, dynamic>{
        'version': 2,
        'devices': <dynamic>[device().toJson(), device().toJson()],
      });
      final store =
          TrustedDeviceStore(InMemoryTrustedDeviceStorage(payload));
      await expectLater(store.load(), throwsFormatException);
    });

    test('batas jumlah perangkat ditegakkan', () async {
      final store =
          TrustedDeviceStore(InMemoryTrustedDeviceStorage(), maxDevices: 1);
      await store.trust(device());
      await expectLater(
        store.trust(device(id: 'peer-2', fingerprint: fpB)),
        throwsStateError,
      );
    });

    test('trust ulang fingerprint sama mempertahankan pairedAtMs', () async {
      final store = TrustedDeviceStore(InMemoryTrustedDeviceStorage());
      await store.trust(device(pairedAtMs: 1000));
      final again =
          await store.trust(device(name: 'Nama Baru', pairedAtMs: 9999));
      expect(again.pairedAtMs, 1000);
      expect(again.name, 'Nama Baru');
    });
  });

  group('certificateDer (revisi integrasi 2026-12-16)', () {
    test('DER cocok: tersimpan atomik, roundtrip, bisa dibaca Roxy',
        () async {
      final storage = InMemoryTrustedDeviceStorage();
      final store = TrustedDeviceStore(storage);
      await store.trust(device());

      // Record persisten membawa DER (base64) bareng fingerprint.
      final payload = jsonDecode(storage.contents!) as Map<String, dynamic>;
      final record =
          (payload['devices'] as List<dynamic>).single as Map<String, dynamic>;
      expect(record['fingerprint'], fpA);
      expect(base64Decode(record['certificateDer'] as String), derA);

      // Roxy membaca DER dari record pemilik fingerprint ter-pin.
      expect(store.deviceForFingerprint(fpA)?.certificateDer, derA);
      expect(store.deviceForFingerprint(fpB), isNull);
      expect(store.deviceForFingerprint('rusak'), isNull);

      final restored = TrustedDeviceStore(storage);
      await restored.load();
      expect(restored.deviceForFingerprint(fpA)?.certificateDer, derA);
      expect(restored.canAutoAccept('peer-1', fpA), isTrue);
    });

    test('DER tidak cocok dengan fingerprint ditolak fail-closed', () {
      expect(
        () => device(certificateDer: derB),
        throwsFormatException,
      );
      final json = device().toJson()
        ..['certificateDer'] = base64Encode(derB);
      expect(() => TrustedDevice.fromJson(json), throwsFormatException);
    });

    test('DER hilang/rusak ditolak, tidak ada auto-accept', () async {
      final missing = device().toJson()..remove('certificateDer');
      expect(() => TrustedDevice.fromJson(missing), throwsFormatException);

      final corrupt = device().toJson()
        ..['certificateDer'] = 'bukan-base64!!!';
      expect(() => TrustedDevice.fromJson(corrupt), throwsFormatException);

      final empty = device().toJson()..['certificateDer'] = '';
      expect(() => TrustedDevice.fromJson(empty), throwsFormatException);

      expect(() => device(certificateDer: const <int>[]),
          throwsFormatException);

      // Payload tersimpan tanpa DER (skema lama) gagal load dan
      // daftar tetap kosong: semua asing, wajib pairing ulang.
      final legacy = jsonEncode(<String, dynamic>{
        'version': 2,
        'devices': <dynamic>[missing],
      });
      final store = TrustedDeviceStore(InMemoryTrustedDeviceStorage(legacy));
      await expectLater(store.load(), throwsFormatException);
      expect(store.isEmpty, isTrue);
      expect(store.canAutoAccept('peer-1', fpA), isFalse);
      expect(store.deviceForFingerprint(fpA), isNull);
    });
  });

  group('PairingService', () {
    late TrustedDeviceStore store;
    late int now;
    late PairingService pairing;

    setUp(() {
      store = TrustedDeviceStore(InMemoryTrustedDeviceStorage());
      now = 100000;
      pairing = PairingService(
        store,
        nowMs: () => now,
        random: Random(42),
      );
    });

    // Timer auto-reset PIN 5 menit tidak boleh menggantung test.
    tearDown(() => pairing.dispose());

    test('kode benar -> trusted dan sesi hangus (sekali pakai)', () async {
      final session = pairing.startPairing(
        deviceId: 'peer-1',
        deviceName: 'Laptop Matt',
        verifiedFingerprint: fpA,
        verifiedCertificateDer: derA,
      );
      expect(session.code, matches(RegExp(r'^\d{6}$')));
      expect(session.isRepairing, isFalse);
      expect(store.isTrusted('peer-1', fpA), isFalse);

      expect(
        await pairing.completePairing(session.code),
        PairingResult.success,
      );
      expect(store.isTrusted('peer-1', fpA), isTrue);
      // DER dari handshake ikut tersimpan di record trusted.
      expect(store.deviceForFingerprint(fpA)?.certificateDer, derA);
      expect(
        await pairing.completePairing(session.code),
        PairingResult.noActiveSession,
      );
    });

    test('kode salah mengurangi percobaan, batas habis menghanguskan',
        () async {
      final session = pairing.startPairing(
        deviceId: 'peer-1',
        deviceName: 'Laptop Matt',
        verifiedFingerprint: fpA,
        verifiedCertificateDer: derA,
      );
      final wrong = session.code == '000000' ? '111111' : '000000';
      for (var i = 0; i < 4; i++) {
        expect(
          await pairing.completePairing(wrong),
          PairingResult.wrongCode,
        );
      }
      expect(pairing.attemptsLeft, 1);
      expect(
        await pairing.completePairing(wrong),
        PairingResult.tooManyAttempts,
      );
      expect(
        await pairing.completePairing(session.code),
        PairingResult.noActiveSession,
      );
      expect(store.isTrusted('peer-1', fpA), isFalse);
    });

    test('kode kedaluwarsa hangus dan diganti auto-reset 5 menit',
        () async {
      // Perilaku berubah sesuai Poin 3 spek Matt (2026-12-17):
      // dulu sesi mati saat kedaluwarsa, sekarang kode lama hangus
      // dan otomatis diganti kode baru untuk sesi yang sama.
      final session = pairing.startPairing(
        deviceId: 'peer-1',
        deviceName: 'Laptop Matt',
        verifiedFingerprint: fpA,
        verifiedCertificateDer: derA,
      );
      now += const Duration(minutes: 5).inMilliseconds;
      // Kode lama tidak lagi diterima.
      expect(
        await pairing.completePairing(session.code),
        isNot(PairingResult.success),
      );
      expect(store.isTrusted('peer-1', fpA), isFalse);
      // Sesi yang sama hidup dengan PIN + masa berlaku baru.
      final renewed = pairing.activeSession;
      expect(renewed, isNotNull);
      expect(renewed!.fingerprint, fpA);
      expect(renewed.expiresAtMs,
          now + const Duration(minutes: 5).inMilliseconds);
      expect(pairing.pinExpiresAt, renewed.pinExpiresAt);
    });

    test('sesi baru membatalkan sesi lama', () async {
      final first = pairing.startPairing(
        deviceId: 'peer-1',
        deviceName: 'Laptop Matt',
        verifiedFingerprint: fpA,
        verifiedCertificateDer: derA,
      );
      final second = pairing.startPairing(
        deviceId: 'peer-2',
        deviceName: 'HP Matt',
        verifiedFingerprint: fpB,
        verifiedCertificateDer: derB,
      );
      // Kode sesi pertama tidak mempercayai perangkat kedua.
      if (first.code != second.code) {
        expect(
          await pairing.completePairing(first.code),
          PairingResult.wrongCode,
        );
      }
      expect(
        await pairing.completePairing(second.code),
        PairingResult.success,
      );
      expect(store.isTrusted('peer-2', fpB), isTrue);
      expect(store.isTrusted('peer-1', fpA), isFalse);
    });

    test('pairing ulang mismatch mengganti fingerprint lama', () async {
      await store.trust(device());
      final session = pairing.startPairing(
        deviceId: 'peer-1',
        deviceName: 'Laptop Matt',
        verifiedFingerprint: fpB,
        verifiedCertificateDer: derB,
      );
      expect(session.isRepairing, isTrue);
      expect(
        await pairing.completePairing(session.code),
        PairingResult.success,
      );
      expect(store.isTrusted('peer-1', fpB), isTrue);
      expect(
        store.statusFor('peer-1', fpA),
        TrustStatus.fingerprintMismatch,
      );
    });

    test('DER tidak cocok tidak bisa memulai pairing', () {
      expect(
        () => pairing.startPairing(
          deviceId: 'peer-1',
          deviceName: 'Laptop Matt',
          verifiedFingerprint: fpA,
          verifiedCertificateDer: derB,
        ),
        throwsFormatException,
      );
      expect(pairing.activeSession, isNull);
      expect(store.isTrusted('peer-1', fpA), isFalse);
    });

    test('fingerprint rusak tidak bisa memulai pairing', () {
      expect(
        () => pairing.startPairing(
          deviceId: 'peer-1',
          deviceName: 'Laptop Matt',
          verifiedFingerprint: 'dari-broadcast-udp',
          verifiedCertificateDer: derA,
        ),
        throwsFormatException,
      );
      expect(pairing.activeSession, isNull);
    });

    test('start ulang fingerprint sama tidak mereset kode/jatah',
        () async {
      final first = pairing.startPairing(
        deviceId: 'peer-1',
        deviceName: 'Laptop Matt',
        verifiedFingerprint: fpA,
        verifiedCertificateDer: derA,
      );
      final wrong = first.code == '000000' ? '111111' : '000000';
      expect(await pairing.completePairing(wrong),
          PairingResult.wrongCode);
      expect(pairing.attemptsLeft, 4);
      final again = pairing.startPairing(
        deviceId: 'peer-1',
        deviceName: 'Laptop Matt',
        verifiedFingerprint: fpA,
        verifiedCertificateDer: derA,
      );
      expect(again.code, first.code);
      expect(pairing.attemptsLeft, 4);
    });

    test('jatah habis -> cooldown per fingerprint sebelum start lagi',
        () async {
      final session = pairing.startPairing(
        deviceId: 'peer-1',
        deviceName: 'Laptop Matt',
        verifiedFingerprint: fpA,
        verifiedCertificateDer: derA,
      );
      final wrong = session.code == '000000' ? '111111' : '000000';
      for (var i = 0; i < 5; i++) {
        await pairing.completePairing(wrong);
      }
      // Fingerprint sama ditolak selama cooldown...
      expect(
        () => pairing.startPairing(
          deviceId: 'peer-1',
          deviceName: 'Laptop Matt',
          verifiedFingerprint: fpA,
          verifiedCertificateDer: derA,
        ),
        throwsStateError,
      );
      // ...fingerprint lain tidak ikut kena...
      final other = pairing.startPairing(
        deviceId: 'peer-2',
        deviceName: 'HP Matt',
        verifiedFingerprint: fpB,
        verifiedCertificateDer: derB,
      );
      expect(other.fingerprint, fpB);
      pairing.cancelPairing();
      // ...dan setelah cooldown lewat boleh start lagi.
      now += const Duration(minutes: 5).inMilliseconds;
      final retry = pairing.startPairing(
        deviceId: 'peer-1',
        deviceName: 'Laptop Matt',
        verifiedFingerprint: fpA,
        verifiedCertificateDer: derA,
      );
      expect(retry.fingerprint, fpA);
      expect(pairing.attemptsLeft, 5);
    });

    test('cancel menghanguskan kode', () async {
      final session = pairing.startPairing(
        deviceId: 'peer-1',
        deviceName: 'Laptop Matt',
        verifiedFingerprint: fpA,
        verifiedCertificateDer: derA,
      );
      pairing.cancelPairing();
      expect(
        await pairing.completePairing(session.code),
        PairingResult.noActiveSession,
      );
    });
  });
}
