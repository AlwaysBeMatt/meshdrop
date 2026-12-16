import 'dart:math';
import 'dart:typed_data';

import 'trusted_device_store.dart';

/// Hasil percobaan menyelesaikan pairing dengan kode.
enum PairingResult {
  /// Kode benar: perangkat kini tersimpan sebagai trusted.
  success,

  /// Kode salah; sesi masih hidup, sisa percobaan berkurang.
  wrongCode,

  /// Kode salah dan batas percobaan habis; sesi dibatalkan.
  tooManyAttempts,

  /// Sesi kedaluwarsa sebelum kode benar dimasukkan.
  expired,

  /// Tidak ada sesi pairing aktif (belum mulai / sudah selesai /
  /// dibatalkan). Kode apa pun ditolak.
  noActiveSession,
}

/// Sesi pairing yang sedang menunggu konfirmasi kode.
///
/// [code] hanya untuk ditampilkan di layar perangkat ini dan
/// dimasukkan pengguna di perangkat lawan (atau sebaliknya sesuai
/// alur UI Raphael). Kode tidak pernah dikirim lewat jaringan oleh
/// modul ini dan tidak pernah disimpan persisten.
class PairingSession {
  const PairingSession({
    required this.deviceId,
    required this.deviceName,
    required this.fingerprint,
    required this.certificateDer,
    required this.code,
    required this.expiresAtMs,
    required this.isRepairing,
  });

  final String deviceId;
  final String deviceName;

  /// Fingerprint yang terikat pada sesi ini. Kode yang benar hanya
  /// mempercayai fingerprint PERSIS ini — kode bocor tidak bisa
  /// dipakai perangkat lain dengan fingerprint berbeda.
  final String fingerprint;

  /// DER sertifikat lawan dari handshake yang sama; ikut tersimpan
  /// atomik di record trusted saat pairing sukses, supaya Roxy bisa
  /// memverifikasi tanda tangan nonce dari record yang sama.
  /// `sha256(certificateDer)` dijamin sama dengan [fingerprint].
  final Uint8List certificateDer;

  /// Kode 6 digit, termasuk nol di depan.
  final String code;

  final int expiresAtMs;

  /// True bila ini pairing ulang perangkat yang fingerprint-nya
  /// berubah (mismatch). Sukses akan mengganti fingerprint lama.
  final bool isRepairing;

  int remainingMsAt(int nowMs) => expiresAtMs - nowMs;
}

/// Pairing berbasis kode (keputusan final Matt, basis v0.1.2).
///
/// Alur yang diasumsikan:
/// 1. Handshake TLS (modul Roxy) memverifikasi fingerprint lawan.
///    Fingerprint dari broadcast UDP/mDNS TIDAK boleh masuk sini.
/// 2. UI memanggil [startPairing] dengan fingerprint hasil handshake,
///    menampilkan kode 6 digit ke pengguna.
/// 3. Pengguna memasukkan kode yang sama di perangkat lawan;
///    lawan (atau UI lokal, sesuai arah alur) memanggil
///    [completePairing]. Kode benar → fingerprint masuk
///    [TrustedDeviceStore] dan perangkat jadi trusted.
///
/// Pengaman:
/// - Hanya SATU sesi aktif; memulai sesi baru membatalkan yang lama,
///   supaya pengguna tidak mengonfirmasi perangkat yang salah.
/// - Kode kedaluwarsa pendek (default 5 menit), sekali pakai.
/// - Maksimal 5 percobaan salah, lalu sesi hangus (anti tebak kode
///   6 digit dari LAN) DAN fingerprint itu kena cooldown sebelum
///   boleh start lagi — siklus start→5×tebak tidak bisa diulang
///   untuk mereset jatah (temuan checker Roxy, v0.2.1).
/// - Start ulang fingerprint yang sama saat sesi masih aktif
///   mengembalikan sesi yang sama: kode tidak berganti dan sisa
///   percobaan tidak ter-reset.
/// - Kode dibuat dengan [Random.secure].
class PairingService {
  PairingService(
    this._store, {
    this.codeTtl = const Duration(minutes: 5),
    this.maxAttempts = 5,
    this.restartCooldown = const Duration(minutes: 5),
    int Function()? nowMs,
    Random? random,
  })  : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch),
        _random = random ?? Random.secure();

  final TrustedDeviceStore _store;
  final Duration codeTtl;
  final int maxAttempts;

  /// Jeda wajib per fingerprint setelah jatah percobaan habis,
  /// sebelum [startPairing] untuk fingerprint itu diterima lagi.
  final Duration restartCooldown;
  final int Function() _nowMs;
  final Random _random;

  PairingSession? _active;
  int _attemptsLeft = 0;

  /// fingerprint -> waktu (ms) cooldown berakhir.
  final Map<String, int> _cooldownUntilMs = {};

  /// Sesi aktif saat ini, atau null. Sesi kedaluwarsa dianggap
  /// tidak aktif dan dibersihkan saat dibaca.
  PairingSession? get activeSession {
    final session = _active;
    if (session == null) return null;
    if (_nowMs() >= session.expiresAtMs) {
      _active = null;
      _attemptsLeft = 0;
      return null;
    }
    return session;
  }

  int get attemptsLeft => activeSession == null ? 0 : _attemptsLeft;

  /// Mulai pairing untuk perangkat dengan fingerprint + DER
  /// sertifikat terverifikasi handshake. Melempar [FormatException]
  /// bila fingerprint/id/nama tidak valid, atau DER hilang/rusak,
  /// atau `sha256(DER)` tidak sama persis fingerprint — pairing
  /// tidak boleh mulai dari data rusak (fail-closed).
  PairingSession startPairing({
    required String deviceId,
    required String deviceName,
    required String verifiedFingerprint,
    required List<int> verifiedCertificateDer,
  }) {
    final fingerprint = normalizeFingerprint(verifiedFingerprint);
    // Validasi id/nama/DER lewat konstruktor model (pairedAtMs dummy 0).
    final probe = TrustedDevice(
      deviceId: deviceId,
      name: deviceName,
      fingerprint: fingerprint,
      certificateDer: verifiedCertificateDer,
      pairedAtMs: 0,
    );
    final now = _nowMs();
    final cooldownUntil = _cooldownUntilMs[fingerprint] ?? 0;
    if (now < cooldownUntil) {
      throw StateError(
        'pairing cooldown for this fingerprint: '
        '${((cooldownUntil - now) / 1000).ceil()}s left',
      );
    }
    // Restart fingerprint sama saat sesi aktif: sesi yang sama,
    // kode + sisa percobaan utuh (anti reset jatah via start ulang).
    final active = activeSession;
    if (active != null && active.fingerprint == fingerprint) {
      return active;
    }
    final status = _store.statusFor(probe.deviceId, fingerprint);
    final session = PairingSession(
      deviceId: probe.deviceId,
      deviceName: probe.name,
      fingerprint: fingerprint,
      certificateDer: probe.certificateDer,
      code: _generateCode(),
      expiresAtMs: now + codeTtl.inMilliseconds,
      isRepairing: status == TrustStatus.fingerprintMismatch,
    );
    _active = session;
    _attemptsLeft = maxAttempts;
    return session;
  }

  /// Batalkan sesi aktif (pengguna menutup dialog pairing).
  void cancelPairing() {
    _active = null;
    _attemptsLeft = 0;
  }

  /// Verifikasi kode yang dimasukkan pengguna. Sukses menyimpan
  /// perangkat ke [TrustedDeviceStore] (atau mengganti fingerprint
  /// lama bila ini pairing ulang) dan menghanguskan sesi.
  ///
  /// [StateError] dari store (mis. fingerprint milik perangkat lain,
  /// daftar penuh) diteruskan ke pemanggil; sesi tetap dihanguskan
  /// supaya kode tidak bisa dicoba ulang untuk target lain.
  Future<PairingResult> completePairing(String enteredCode) async {
    final session = _active;
    if (session == null) return PairingResult.noActiveSession;
    final now = _nowMs();
    if (now >= session.expiresAtMs) {
      cancelPairing();
      return PairingResult.expired;
    }
    if (!_constantTimeEquals(enteredCode.trim(), session.code)) {
      _attemptsLeft -= 1;
      if (_attemptsLeft <= 0) {
        _cooldownUntilMs[session.fingerprint] =
            now + restartCooldown.inMilliseconds;
        cancelPairing();
        return PairingResult.tooManyAttempts;
      }
      return PairingResult.wrongCode;
    }
    cancelPairing();
    final device = TrustedDevice(
      deviceId: session.deviceId,
      name: session.deviceName,
      fingerprint: session.fingerprint,
      certificateDer: session.certificateDer,
      pairedAtMs: now,
      lastSeenMs: now,
    );
    if (session.isRepairing) {
      await _store.replaceAfterRepairing(device);
    } else {
      await _store.trust(device);
    }
    return PairingResult.success;
  }

  String _generateCode() {
    final value = _random.nextInt(1000000);
    return value.toString().padLeft(6, '0');
  }

  /// Perbandingan yang tidak berhenti di beda pertama, supaya waktu
  /// respons tidak membocorkan posisi digit yang benar.
  static bool _constantTimeEquals(String a, String b) {
    var diff = a.length ^ b.length;
    final length = max(a.length, b.length);
    for (var i = 0; i < length; i++) {
      final ca = i < a.length ? a.codeUnitAt(i) : 0;
      final cb = i < b.length ? b.codeUnitAt(i) : 0;
      diff |= ca ^ cb;
    }
    return diff == 0;
  }
}
