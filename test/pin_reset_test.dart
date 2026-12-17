import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_file_drop_mesh/features/pairing/pairing_service.dart';
import 'package:lan_file_drop_mesh/features/pairing/trusted_device_store.dart';

// Test logika reset PIN 5 menit (Poin 3 + DoD spek Matt, 2026-12-17).
// Timer diganti pabrik palsu: callback ditangkap dan ditembakkan
// manual, jadi test tidak menunggu 5 menit beneran.

final derA = utf8.encode('fake-der-certificate-a');
const fpA =
    'a4e6a3225efdf55446c7677423f6ef04d17a4080e8c9f31541f21dc2b3eec130';

class _FakeTimer implements Timer {
  _FakeTimer(this.duration, this.callback);

  final Duration duration;
  final void Function() callback;
  bool _cancelled = false;

  @override
  void cancel() => _cancelled = true;

  @override
  bool get isActive => !_cancelled;

  @override
  int get tick => 0;

  void fire() {
    if (!_cancelled) callback();
  }
}

void main() {
  group('auto-reset PIN 5 menit', () {
    late TrustedDeviceStore store;
    late int now;
    late List<_FakeTimer> timers;
    late List<PairingSession> regenerated;
    late PairingService pairing;

    setUp(() {
      store = TrustedDeviceStore(InMemoryTrustedDeviceStorage());
      now = 100000;
      timers = [];
      regenerated = [];
      pairing = PairingService(
        store,
        nowMs: () => now,
        random: Random(7),
        onPinRegenerated: regenerated.add,
        timerFactory: (duration, callback) {
          final timer = _FakeTimer(duration, callback);
          timers.add(timer);
          return timer;
        },
      );
    });

    tearDown(() => pairing.dispose());

    PairingSession start() => pairing.startPairing(
          deviceId: 'peer-1',
          deviceName: 'Laptop Matt',
          verifiedFingerprint: fpA,
          verifiedCertificateDer: derA,
        );

    test('startPairing memasang timer tepat 5 menit + pinExpiresAt', () {
      final session = start();
      expect(timers, hasLength(1));
      expect(timers.single.duration, const Duration(minutes: 5));
      expect(
        session.pinExpiresAt.millisecondsSinceEpoch,
        now + const Duration(minutes: 5).inMilliseconds,
      );
      expect(pairing.pinExpiresAt, session.pinExpiresAt);
    });

    test('timer menembak: kode lama hangus, kode baru + timer baru', () async {
      final session = start();
      now += const Duration(minutes: 5).inMilliseconds;
      timers.single.fire();

      expect(regenerated, hasLength(1));
      final renewed = pairing.activeSession;
      expect(renewed, isNotNull);
      expect(renewed!.fingerprint, fpA);
      expect(
        renewed.expiresAtMs,
        now + const Duration(minutes: 5).inMilliseconds,
      );
      // Timer berikutnya sudah terpasang untuk siklus berikutnya.
      expect(timers, hasLength(2));
      expect(timers.last.isActive, isTrue);
      // Kode lama tidak diterima lagi.
      if (renewed.code != session.code) {
        expect(
          await pairing.completePairing(session.code),
          PairingResult.wrongCode,
        );
      }
      expect(store.isTrusted('peer-1', fpA), isFalse);
    });

    test('regenerate manual: kode berganti, sisa percobaan tidak reset',
        () async {
      final session = start();
      expect(await pairing.completePairing('xxxxxx'),
          PairingResult.wrongCode);
      final attemptsBefore = pairing.attemptsLeft;

      final renewed = pairing.regeneratePin();
      expect(renewed, isNotNull);
      expect(regenerated, hasLength(1));
      expect(pairing.attemptsLeft, attemptsBefore);
      expect(
        renewed!.expiresAtMs,
        now + const Duration(minutes: 5).inMilliseconds,
      );
      // Timer lama dibatalkan, timer baru aktif.
      expect(timers.first.isActive, isFalse);
      expect(timers.last.isActive, isTrue);
      expect(session.code, isNotEmpty);
    });

    test(
        'attempts habis -> auto-reset/regenerate tetap habis + '
        'cooldown fingerprint jalan', () async {
      start();
      // Habiskan seluruh jatah (maxAttempts = 5).
      for (var i = 0; i < 4; i++) {
        expect(await pairing.completePairing('xxxxxx'),
            PairingResult.wrongCode);
      }
      expect(pairing.attemptsLeft, 1);
      expect(await pairing.completePairing('xxxxxx'),
          PairingResult.tooManyAttempts);
      expect(pairing.attemptsLeft, 0);
      expect(pairing.activeSession, isNull);
      expect(pairing.pinExpiresAt, isNull);
      expect(timers.single.isActive, isFalse);

      // Jalur auto-reset: callback timer lama ditembakkan manual
      // (timer sudah dibatalkan saat attempts habis) dan regenerate
      // manual dicoba — keduanya tidak boleh menghidupkan sesi
      // atau mengembalikan jatah percobaan.
      now += const Duration(minutes: 1).inMilliseconds;
      timers.single.fire();
      expect(pairing.regeneratePin(), isNull);
      expect(regenerated, isEmpty);
      expect(pairing.activeSession, isNull);
      expect(pairing.attemptsLeft, 0);

      // Cooldown fingerprint tetap jalan: start ulang fingerprint
      // yang sama ditolak selama cooldown (5 menit sejak attempts
      // habis), termasuk sesaat sebelum cooldown berakhir.
      expect(start, throwsStateError);
      now += const Duration(minutes: 3, seconds: 59).inMilliseconds;
      expect(start, throwsStateError);
      expect(pairing.attemptsLeft, 0);

      // Lewat cooldown, pairing baru untuk fingerprint itu boleh
      // mulai lagi dengan jatah penuh.
      now += const Duration(seconds: 2).inMilliseconds;
      final renewed = start();
      expect(renewed.fingerprint, fpA);
      expect(pairing.attemptsLeft, 5);
    });

    test(
        'auto-reset saat attempts sisa 1 tidak mengembalikan jatah, '
        'attempt terakhir memicu cooldown', () async {
      start();
      for (var i = 0; i < 4; i++) {
        expect(await pairing.completePairing('xxxxxx'),
            PairingResult.wrongCode);
      }
      expect(pairing.attemptsLeft, 1);

      // Auto-reset 5 menit: PIN berganti, attemptsLeft TIDAK reset.
      now += const Duration(minutes: 5).inMilliseconds;
      timers.single.fire();
      expect(regenerated, hasLength(1));
      expect(pairing.activeSession, isNotNull);
      expect(pairing.attemptsLeft, 1);

      // Satu tebakan salah lagi menghabiskan jatah dan menyalakan
      // cooldown fingerprint; regenerate sesudahnya tidak
      // menghidupkan sesi/jatah.
      expect(await pairing.completePairing('xxxxxx'),
          PairingResult.tooManyAttempts);
      expect(pairing.attemptsLeft, 0);
      expect(pairing.regeneratePin(), isNull);
      expect(regenerated, hasLength(1));
      expect(start, throwsStateError);
    });

    test('pairing sukses membatalkan timer, tidak ada reset sesudahnya',
        () async {
      final session = start();
      expect(await pairing.completePairing(session.code),
          PairingResult.success);
      expect(timers.single.isActive, isFalse);
      now += const Duration(minutes: 10).inMilliseconds;
      timers.single.fire();
      expect(regenerated, isEmpty);
      expect(pairing.activeSession, isNull);
      expect(pairing.pinExpiresAt, isNull);
    });

    test('cancelPairing membatalkan timer + sesi', () {
      start();
      pairing.cancelPairing();
      expect(timers.single.isActive, isFalse);
      expect(pairing.activeSession, isNull);
      expect(pairing.regeneratePin(), isNull);
    });
  });
}
