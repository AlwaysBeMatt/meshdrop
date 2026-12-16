import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Status kepercayaan sebuah perangkat terhadap fingerprint yang
/// benar-benar terverifikasi lewat handshake TLS (bukan dari broadcast
/// UDP/mDNS — keputusan final Matt, basis v0.1.2).
enum TrustStatus {
  /// Fingerprint cocok dengan daftar Trusted Devices.
  /// Hanya status ini yang boleh auto-accept transfer & clipboard.
  trusted,

  /// Perangkat belum pernah dipasangkan. Wajib pop-up manual;
  /// tidak boleh auto-accept, tidak boleh clipboard.
  unknown,

  /// ID perangkat dikenal, tapi fingerprint-nya BERBEDA dari yang
  /// tersimpan. Ini bukan "asing biasa": bisa berarti perangkat
  /// memasang ulang sertifikat, bisa juga penyamaran. Perlakukan
  /// seperti asing (pop-up manual) dan jangan pernah auto-accept
  /// sampai pengguna memasangkan ulang secara eksplisit.
  fingerprintMismatch,
}

/// Normalisasi + validasi fingerprint public key / sertifikat.
///
/// Format kanonis internal: SHA-256 hex huruf kecil, 64 karakter,
/// tanpa pemisah. Masukan boleh berhuruf besar dan berpemisah `:`,
/// spasi, atau `-` (format tampilan umum), semuanya dilucuti dulu.
String normalizeFingerprint(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'[:\s-]'), '').toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(cleaned)) {
    throw const FormatException(
      'Fingerprint harus SHA-256 hex 64 karakter',
    );
  }
  return cleaned;
}

/// Bentuk tampilan berkelompok untuk dibandingkan manusia, mis.
/// `ab12 cd34 ...` (grup 4 hex). Jangan pakai ini sebagai kunci simpan.
String formatFingerprintForDisplay(String fingerprint) {
  final normalized = normalizeFingerprint(fingerprint);
  final groups = <String>[];
  for (var i = 0; i < normalized.length; i += 4) {
    groups.add(normalized.substring(i, i + 4));
  }
  return groups.join(' ');
}

/// Fingerprint kanonis dari DER sertifikat: SHA-256 hex huruf kecil.
///
/// Ini satu-satunya cara fingerprint diturunkan dari DER di modul ini,
/// supaya record trusted dan verifikasi tanda tangan nonce (Roxy)
/// selalu membaca DER yang sama dengan fingerprint ter-pin.
String fingerprintForCertificateDer(List<int> certificateDer) {
  if (certificateDer.isEmpty ||
      certificateDer.length > TrustedDevice.maxCertificateDerLength) {
    throw const FormatException('certificateDer kosong / terlalu besar');
  }
  for (final byte in certificateDer) {
    if (byte < 0 || byte > 255) {
      throw const FormatException('certificateDer bukan byte DER valid');
    }
  }
  return sha256.convert(certificateDer).toString();
}

/// Satu perangkat tepercaya hasil pairing.
///
/// Record wajib membawa [certificateDer] sertifikat lawan hasil
/// pairing (keputusan integrasi Raphael 2026-12-16): fingerprint
/// tetap identitasnya, tapi DER dibutuhkan Roxy untuk verifikasi
/// tanda tangan nonce. Fail-closed: DER hilang/rusak, atau
/// `sha256(DER)` tidak sama persis dengan [fingerprint] ter-pin,
/// record ditolak — tidak pernah auto-accept.
class TrustedDevice {
  TrustedDevice({
    required String deviceId,
    required String name,
    required String fingerprint,
    required List<int> certificateDer,
    required this.pairedAtMs,
    this.lastSeenMs,
  })  : deviceId = _validateId(deviceId),
        name = _validateName(name),
        fingerprint = normalizeFingerprint(fingerprint),
        certificateDer = _validateCertificateDer(
          certificateDer,
          normalizeFingerprint(fingerprint),
        ) {
    if (pairedAtMs < 0) {
      throw const FormatException('pairedAtMs harus >= 0');
    }
    if (lastSeenMs != null && lastSeenMs! < 0) {
      throw const FormatException('lastSeenMs harus >= 0');
    }
  }

  /// ID perangkat stabil (UUID dari model Peer).
  final String deviceId;

  /// Nama tampilan saat pairing (boleh diperbarui saat terlihat lagi).
  final String name;

  /// Fingerprint kanonis (lihat [normalizeFingerprint]).
  final String fingerprint;

  /// DER sertifikat lawan, tersimpan atomik bareng record ini
  /// (satu string JSON di [TrustedDeviceStorage]). Salinan tak
  /// bisa diubah; `sha256(certificateDer)` dijamin sama persis
  /// dengan [fingerprint] oleh konstruktor.
  final Uint8List certificateDer;

  final int pairedAtMs;
  final int? lastSeenMs;

  static const int maxIdLength = 128;
  static const int maxNameLength = 128;

  /// Batas ukuran DER sertifikat (anti bloat storage).
  static const int maxCertificateDerLength = 16384;

  static Uint8List _validateCertificateDer(
    List<int> der,
    String fingerprint,
  ) {
    // fingerprintForCertificateDer menolak kosong/terlalu besar/
    // byte di luar 0..255. Ketidakcocokan hash = tolak fail-closed.
    if (fingerprintForCertificateDer(der) != fingerprint) {
      throw const FormatException(
        'sha256(certificateDer) tidak sama dengan fingerprint ter-pin',
      );
    }
    return Uint8List.fromList(der).asUnmodifiableView();
  }

  static String _validateId(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.length > maxIdLength) {
      throw const FormatException('deviceId harus 1..128 karakter');
    }
    return trimmed;
  }

  static String _validateName(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.length > maxNameLength) {
      throw const FormatException('name harus 1..128 karakter');
    }
    return trimmed;
  }

  /// Hanya nama/lastSeen yang boleh berubah; fingerprint dan
  /// [certificateDer] tidak pernah diganti lewat copyWith.
  TrustedDevice copyWith({String? name, int? lastSeenMs}) {
    return TrustedDevice(
      deviceId: deviceId,
      name: name ?? this.name,
      fingerprint: fingerprint,
      certificateDer: certificateDer,
      pairedAtMs: pairedAtMs,
      lastSeenMs: lastSeenMs ?? this.lastSeenMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'deviceId': deviceId,
        'name': name,
        'fingerprint': fingerprint,
        'certificateDer': base64Encode(certificateDer),
        'pairedAtMs': pairedAtMs,
        if (lastSeenMs != null) 'lastSeenMs': lastSeenMs,
      };

  factory TrustedDevice.fromJson(Map<String, dynamic> json) {
    final deviceId = json['deviceId'];
    final name = json['name'];
    final fingerprint = json['fingerprint'];
    final certificateDer = json['certificateDer'];
    final pairedAtMs = json['pairedAtMs'];
    final lastSeenMs = json['lastSeenMs'];
    if (deviceId is! String ||
        name is! String ||
        fingerprint is! String ||
        certificateDer is! String ||
        pairedAtMs is! int ||
        (lastSeenMs != null && lastSeenMs is! int)) {
      // Termasuk record lama tanpa certificateDer: ditolak
      // fail-closed, wajib pairing ulang. Tidak ada auto-accept.
      throw const FormatException('TrustedDevice JSON tidak valid');
    }
    final List<int> der;
    try {
      der = base64Decode(certificateDer);
    } on FormatException {
      throw const FormatException('certificateDer bukan base64 valid');
    }
    // Konstruktor memvalidasi sha256(DER) == fingerprint.
    return TrustedDevice(
      deviceId: deviceId,
      name: name,
      fingerprint: fingerprint,
      certificateDer: der,
      pairedAtMs: pairedAtMs,
      lastSeenMs: lastSeenMs as int?,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TrustedDevice &&
      deviceId == other.deviceId &&
      name == other.name &&
      fingerprint == other.fingerprint &&
      _bytesEqual(certificateDer, other.certificateDer) &&
      pairedAtMs == other.pairedAtMs &&
      lastSeenMs == other.lastSeenMs;

  @override
  int get hashCode => Object.hash(
        deviceId,
        name,
        fingerprint,
        Object.hashAll(certificateDer),
        pairedAtMs,
        lastSeenMs,
      );

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  String toString() => 'TrustedDevice($deviceId, $name)';
}

/// Penyimpanan persisten daftar trusted devices.
///
/// Implementasi nyata (secure storage per platform) bagian Aoi;
/// modul ini hanya butuh baca/tulis satu string JSON. Implementasi
/// WAJIB menulis secara atomik (tulis temp lalu rename / transaksi
/// secure storage) supaya crash di tengah tulis tidak merusak daftar.
abstract interface class TrustedDeviceStorage {
  /// Isi tersimpan, atau null bila belum pernah ada.
  Future<String?> read();

  Future<void> write(String contents);
}

/// Implementasi in-memory untuk tes dan pratinjau UI.
class InMemoryTrustedDeviceStorage implements TrustedDeviceStorage {
  InMemoryTrustedDeviceStorage([this.contents]);

  String? contents;

  @override
  Future<String?> read() async => contents;

  @override
  Future<void> write(String contents) async {
    this.contents = contents;
  }
}

/// Daftar Trusted Devices: simpan/cabut fingerprint dan jawab
/// status trusted/asing/mismatch untuk keputusan auto-accept.
///
/// Fail-closed: data tersimpan yang rusak membuat [load] melempar
/// [FormatException] dan daftar tetap kosong (semua perangkat
/// dianggap asing), tidak pernah diam-diam mempercayai apa pun.
class TrustedDeviceStore {
  TrustedDeviceStore(this._storage, {this.maxDevices = 64});

  final TrustedDeviceStorage _storage;

  /// Batas jumlah perangkat tepercaya (anti banjir pairing).
  final int maxDevices;

  /// v2: record wajib membawa certificateDer. Payload v1 (tanpa
  /// DER) ditolak saat load (fail-closed) dan wajib pairing ulang.
  static const int schemaVersion = 2;

  final Map<String, TrustedDevice> _byId = <String, TrustedDevice>{};
  final StreamController<List<TrustedDevice>> _changes =
      StreamController<List<TrustedDevice>>.broadcast();

  /// Emisi daftar terbaru setiap ada perubahan (untuk UI Riverpod).
  Stream<List<TrustedDevice>> get changes => _changes.stream;

  List<TrustedDevice> get devices {
    final list = _byId.values.toList()
      ..sort((a, b) {
        final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return byName != 0 ? byName : a.deviceId.compareTo(b.deviceId);
      });
    return List<TrustedDevice>.unmodifiable(list);
  }

  bool get isEmpty => _byId.isEmpty;

  TrustedDevice? operator [](String deviceId) => _byId[deviceId.trim()];

  /// Muat dari storage. Panggil sekali saat aplikasi mulai,
  /// sebelum server menerima transfer apa pun.
  Future<void> load() async {
    final raw = await _storage.read();
    _byId.clear();
    if (raw == null || raw.trim().isEmpty) {
      _emit();
      return;
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic> ||
        decoded['version'] != schemaVersion ||
        decoded['devices'] is! List) {
      throw const FormatException('Format TrustedDeviceStore tidak dikenal');
    }
    final loaded = <String, TrustedDevice>{};
    final fingerprints = <String>{};
    for (final entry in decoded['devices'] as List<dynamic>) {
      if (entry is! Map<String, dynamic>) {
        throw const FormatException('Entri trusted device tidak valid');
      }
      final device = TrustedDevice.fromJson(entry);
      if (loaded.containsKey(device.deviceId) ||
          !fingerprints.add(device.fingerprint)) {
        throw const FormatException(
          'Daftar trusted devices mengandung duplikat',
        );
      }
      loaded[device.deviceId] = device;
    }
    if (loaded.length > maxDevices) {
      throw const FormatException('Daftar trusted devices melebihi batas');
    }
    _byId.addAll(loaded);
    _emit();
  }

  /// Status untuk fingerprint terverifikasi handshake.
  ///
  /// Kontrak keamanan: fingerprint SHA-256 DER adalah identitas
  /// tepercaya; [deviceId] hanya petunjuk discovery untuk mendeteksi
  /// mismatch, tidak pernah cukup (dan tidak wajib cocok) untuk
  /// otorisasi. Jadi fingerprint ter-pin = trusted walau deviceId
  /// berubah, sedangkan deviceId dikenal dengan fingerprint asing
  /// yang belum ter-pin = mismatch.
  ///
  /// Fingerprint tidak valid = [TrustStatus.unknown] (fail-closed),
  /// bukan exception, supaya jalur handshake cukup bercabang sekali.
  TrustStatus statusFor(String deviceId, String fingerprint) {
    final String normalized;
    try {
      normalized = normalizeFingerprint(fingerprint);
    } on FormatException {
      return TrustStatus.unknown;
    }
    if (_ownerOfFingerprint(normalized) != null) {
      return TrustStatus.trusted;
    }
    final known = _byId[deviceId.trim()];
    if (known == null) return TrustStatus.unknown;
    return TrustStatus.fingerprintMismatch;
  }

  bool isTrusted(String deviceId, String fingerprint) =>
      statusFor(deviceId, fingerprint) == TrustStatus.trusted;

  /// Record trusted pemilik [fingerprint], atau null. Roxy membaca
  /// `certificateDer` dari record ini untuk verifikasi tanda tangan
  /// nonce — DER-nya dijamin `sha256(DER) == fingerprint` ter-pin.
  /// Fingerprint tidak valid = null (fail-closed).
  TrustedDevice? deviceForFingerprint(String fingerprint) {
    try {
      return _ownerOfFingerprint(normalizeFingerprint(fingerprint));
    } on FormatException {
      return null;
    }
  }

  /// Satu-satunya gerbang auto-accept transfer & clipboard.
  /// Asing dan mismatch selalu pop-up manual.
  bool canAutoAccept(String deviceId, String fingerprint) =>
      isTrusted(deviceId, fingerprint);

  /// Tambahkan hasil pairing yang sudah terverifikasi kode pairing.
  ///
  /// - deviceId baru: ditambahkan (menolak bila daftar penuh).
  /// - deviceId sama + fingerprint sama: perbarui nama, pertahankan
  ///   [TrustedDevice.pairedAtMs] asli.
  /// - deviceId sama + fingerprint BEDA: menolak dengan [StateError].
  ///   Mengganti fingerprint harus lewat [replaceAfterRepairing],
  ///   yang hanya boleh dipanggil setelah pairing ulang eksplisit,
  ///   supaya tidak ada jalur diam-diam menimpa kepercayaan.
  /// - fingerprint yang sudah milik deviceId lain: [StateError].
  Future<TrustedDevice> trust(TrustedDevice device) async {
    final owner = _ownerOfFingerprint(device.fingerprint);
    if (owner != null && owner.deviceId != device.deviceId) {
      throw StateError(
        'Fingerprint sudah terdaftar untuk perangkat ${owner.deviceId}',
      );
    }
    final existing = _byId[device.deviceId];
    if (existing != null && existing.fingerprint != device.fingerprint) {
      throw StateError(
        'Fingerprint perangkat ${device.deviceId} berubah; '
        'wajib pairing ulang eksplisit',
      );
    }
    if (existing == null && _byId.length >= maxDevices) {
      throw StateError('Daftar trusted devices penuh ($maxDevices)');
    }
    final stored = existing == null
        ? device
        : TrustedDevice(
            deviceId: device.deviceId,
            name: device.name,
            fingerprint: device.fingerprint,
            certificateDer: device.certificateDer,
            pairedAtMs: existing.pairedAtMs,
            lastSeenMs: device.lastSeenMs ?? existing.lastSeenMs,
          );
    _byId[device.deviceId] = stored;
    await _persist();
    return stored;
  }

  /// Ganti fingerprint setelah pengguna menyelesaikan pairing ulang
  /// untuk perangkat yang mismatch. Ini satu-satunya jalur penggantian.
  Future<TrustedDevice> replaceAfterRepairing(TrustedDevice device) async {
    final owner = _ownerOfFingerprint(device.fingerprint);
    if (owner != null && owner.deviceId != device.deviceId) {
      throw StateError(
        'Fingerprint sudah terdaftar untuk perangkat ${owner.deviceId}',
      );
    }
    if (!_byId.containsKey(device.deviceId) && _byId.length >= maxDevices) {
      throw StateError('Daftar trusted devices penuh ($maxDevices)');
    }
    _byId[device.deviceId] = device;
    await _persist();
    return device;
  }

  /// Cabut kepercayaan. Mengembalikan true bila ada yang dicabut.
  /// Setelah ini perangkat kembali asing: pop-up manual, tanpa
  /// auto-accept dan tanpa clipboard.
  Future<bool> revoke(String deviceId) async {
    if (_byId.remove(deviceId.trim()) == null) return false;
    await _persist();
    return true;
  }

  /// Perbarui nama/lastSeen perangkat tepercaya yang terlihat lagi.
  /// Tidak pernah mengubah fingerprint.
  Future<void> touch(
    String deviceId, {
    String? name,
    required int lastSeenMs,
  }) async {
    final existing = _byId[deviceId.trim()];
    if (existing == null) return;
    _byId[existing.deviceId] =
        existing.copyWith(name: name, lastSeenMs: lastSeenMs);
    await _persist();
  }

  TrustedDevice? _ownerOfFingerprint(String fingerprint) {
    for (final device in _byId.values) {
      if (device.fingerprint == fingerprint) return device;
    }
    return null;
  }

  Future<void> _persist() async {
    final payload = <String, dynamic>{
      'version': schemaVersion,
      'devices': devices.map((d) => d.toJson()).toList(),
    };
    await _storage.write(jsonEncode(payload));
    _emit();
  }

  void _emit() {
    if (!_changes.isClosed) _changes.add(devices);
  }

  Future<void> dispose() => _changes.close();
}
