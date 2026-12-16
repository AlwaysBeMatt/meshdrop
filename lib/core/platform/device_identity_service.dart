// Identitas kriptografis per perangkat — bagian Aoi (draft modul, basis v0.1.2).
//
// Keputusan final Matt (2026-12-16, via Raphael di #diskusi-muse):
// pairing pakai kode, fingerprint public key/cert disimpan ke Trusted
// Devices, enkripsi WAJIB nyala (pinning sertifikat saat pairing) untuk
// semua transfer file & clipboard, tidak ada jalur plaintext.
//
// Modul ini hanya mengurus identitas perangkat INI:
//   1. generate key pair EC P-256 + sertifikat self-signed sekali saja,
//   2. simpan private key + sertifikat di secure storage platform,
//   3. sediakan SecurityContext server (TLS) dan HttpClient terpaku
//      fingerprint (pinning) untuk sisi klien,
//   4. fingerprint SHA-256 sertifikat untuk disimpan Hana
//      (PairingService/TrustedDeviceStore) dan diverifikasi Roxy saat
//      handshake — bukan dari broadcast UDP/mDNS.
//
// Yang BUKAN bagian modul ini: kode pairing + daftar trusted (Hana),
// handshake/byte-counting/pop-up cooldown di server-klien (Roxy),
// penegakan clipboard trusted+opt-in (Rio), UI + kontrak (Raphael).
//
// Fail-closed: kalau secure storage tidak tersedia (mis. Linux tanpa
// keyring/libsecret), loadOrCreate() melempar error dan aplikasi TIDAK
// boleh jatuh ke penyimpanan plaintext atau transport tanpa TLS.

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'ecdsa_p256_verifier.dart';

/// Abstraksi penyimpanan rahasia supaya logika identitas bisa dites
/// tanpa plugin platform. Implementasi produksi: [FlutterSecureIdentityStore].
abstract interface class IdentitySecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Secure storage platform lewat flutter_secure_storage:
/// Android = Keystore (RSA-OAEP membungkus AES-GCM, minSdk 23),
/// Windows = DPAPI per-user, Linux = libsecret (GNOME Keyring/KWallet).
/// Lihat docs/PERMISSIONS.md untuk syarat build/runtime tiap platform.
class FlutterSecureIdentityStore implements IdentitySecretStore {
  FlutterSecureIdentityStore([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Identitas perangkat ini yang sudah termuat. Private key tidak pernah
/// keluar dari objek ini selain ke [SecurityContext] server.
class DeviceIdentity {
  const DeviceIdentity({
    required this.deviceId,
    required this.certificatePem,
    required this._privateKeyPem,
    required this.fingerprintSha256,
    required this.createdAt,
    required this.validityDays,
  });

  /// UUID perangkat yang sudah ada (AppController), dipakai sebagai CN.
  /// UUID ini identitas tampilan; bukti kepercayaan adalah fingerprint.
  final String deviceId;

  final String certificatePem;

  /// Privat (integrasi v0.2.0, catatan checker Roxy/Rio): tidak ada
  /// jalur bagi wiring/UI untuk membaca private key mentah; yang
  /// keluar hanya tanda tangan dan SecurityContext server.
  final String _privateKeyPem;

  /// SHA-256 DER sertifikat, hex huruf kecil tanpa pemisah.
  /// Inilah nilai yang dipin saat pairing dan dicek saat handshake.
  final String fingerprintSha256;

  final DateTime createdAt;
  final int validityDays;

  DateTime get expiresAt => createdAt.add(Duration(days: validityDays));

  bool isExpiringWithin(Duration window, {DateTime? now}) =>
      expiresAt.difference(now ?? DateTime.now()) <= window;

  /// Fingerprint untuk ditampilkan ke pengguna (kelompok 4 hex, huruf besar),
  /// mis. saat membandingkan manual antar perangkat.
  String get fingerprintDisplay => formatFingerprint(fingerprintSha256);

  /// DER sertifikat perangkat ini — nilai yang disajikan ke peer saat
  /// handshake dan disimpan Hana sebagai `certificateDer` di record
  /// trusted. Fingerprint-nya adalah [fingerprintSha256].
  Uint8List get certificateDer => pemToDer(certificatePem);

  /// Tanda tangani [payload] kanonik handshake (nonce Roxy) dengan
  /// private key perangkat ini. Private key tidak pernah keluar dari
  /// objek ini; yang keluar hanya tanda tangan DER ECDSA P-256/SHA-256
  /// dalam format yang sama persis dengan yang diverifikasi
  /// [EcdsaP256IdentityVerifier] (lihat ecdsa_p256_verifier.dart).
  ///
  /// Wiring integrasi (Raphael):
  /// `CallbackIdentitySigner(certificateDerBytes: identity.certificateDer,
  /// signCallback: identity.signPayload)`.
  Future<List<int>> signPayload(List<int> payload) async {
    final privateKey = CryptoUtils.ecPrivateKeyFromPem(_privateKeyPem);
    final signature = CryptoUtils.ecSign(
      privateKey,
      Uint8List.fromList(payload),
      algorithmName: 'SHA-256/ECDSA',
    );
    return encodeEcdsaSignatureDer(signature.r, signature.s);
  }

  /// SecurityContext untuk server lokal TLS (shelf_io `securityContext:`).
  /// Sertifikat self-signed ini yang akan dipin peer saat pairing.
  SecurityContext serverSecurityContext() {
    return SecurityContext()
      ..useCertificateChainBytes(utf8.encode(certificatePem))
      ..usePrivateKeyBytes(utf8.encode(_privateKeyPem));
  }
}

/// Fingerprint SHA-256 dari DER sertifikat, hex huruf kecil.
String fingerprintOfDer(List<int> der) => sha256.convert(der).toString();

/// Normalisasi fingerprint dari sumber mana pun (dengan/tanpa titik dua,
/// huruf besar/kecil) ke hex huruf kecil tanpa pemisah.
String normalizeFingerprint(String value) =>
    value.replaceAll(RegExp(r'[^0-9a-fA-F]'), '').toLowerCase();

/// Perbandingan fingerprint yang aman untuk keputusan pinning:
/// hanya true bila persis sama setelah normalisasi dan panjangnya
/// tepat 64 hex (SHA-256). String kosong/pendek tidak pernah cocok.
bool fingerprintMatches(String presented, String expectedPin) {
  final a = normalizeFingerprint(presented);
  final b = normalizeFingerprint(expectedPin);
  return a.length == 64 && b.length == 64 && a == b;
}

/// Format tampilan: `AB12 CD34 ...` (kelompok 4, huruf besar).
String formatFingerprint(String fingerprint) {
  final hex = normalizeFingerprint(fingerprint).toUpperCase();
  final groups = <String>[];
  for (var i = 0; i < hex.length; i += 4) {
    groups.add(hex.substring(i, min(i + 4, hex.length)));
  }
  return groups.join(' ');
}

/// Decode badan base64 sebuah PEM menjadi DER. Melempar [FormatException]
/// bila tidak ada blok PEM yang valid.
Uint8List pemToDer(String pem) {
  final body = pem
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty && !line.startsWith('-----'))
      .join();
  if (body.isEmpty) {
    throw const FormatException('PEM kosong / tidak ada badan base64');
  }
  return base64.decode(body);
}

class DeviceIdentityService {
  DeviceIdentityService({
    required this._store,
    this.validityDays = defaultValidityDays,
    Random? random,
  }) : _random = random ?? Random.secure();

  /// 10 tahun: identitas LAN jangka panjang; rotasi = fingerprint berubah
  /// = wajib pairing ulang, jadi jangan pendek. Peringatan kedaluwarsa
  /// ditangani UI lewat [DeviceIdentity.isExpiringWithin].
  static const int defaultValidityDays = 3650;

  static const String _keyPrivateKey = 'lanmesh.identity.v1.privateKeyPem';
  static const String _keyCertificate = 'lanmesh.identity.v1.certificatePem';
  static const String _keyCreatedAt = 'lanmesh.identity.v1.createdAtIso';
  static const String _keyValidityDays = 'lanmesh.identity.v1.validityDays';

  final IdentitySecretStore _store;
  final int validityDays;
  final Random _random;

  /// Muat identitas tersimpan, atau generate + simpan bila belum ada.
  ///
  /// Urutan tulis: sertifikat & metadata dulu, private key TERAKHIR
  /// sebagai penanda commit — kalau proses mati di tengah, run berikutnya
  /// melihat keadaan tidak lengkap dan generate ulang, bukan memakai
  /// pasangan yang separuh jadi.
  ///
  /// Melempar error apa adanya bila secure storage gagal (fail-closed);
  /// pemanggil tidak boleh mengganti dengan file plaintext.
  Future<DeviceIdentity> loadOrCreate(String deviceId) async {
    final existing = await _tryLoad(deviceId);
    if (existing != null) return existing;
    return _generateAndStore(deviceId);
  }

  Future<DeviceIdentity?> _tryLoad(String deviceId) async {
    final privateKeyPem = await _store.read(_keyPrivateKey);
    final certificatePem = await _store.read(_keyCertificate);
    final createdAtIso = await _store.read(_keyCreatedAt);
    final validityRaw = await _store.read(_keyValidityDays);
    if (privateKeyPem == null ||
        certificatePem == null ||
        createdAtIso == null) {
      return null;
    }
    final createdAt = DateTime.tryParse(createdAtIso);
    if (createdAt == null) return null;
    // Validasi pasangan masih bisa di-parse; rusak = generate ulang
    // (fingerprint berubah, peer harus pairing ulang — itu benar,
    // identitas rusak tidak boleh dipertahankan diam-diam).
    try {
      CryptoUtils.ecPrivateKeyFromPem(privateKeyPem);
      final der = pemToDer(certificatePem);
      return DeviceIdentity(
        deviceId: deviceId,
        certificatePem: certificatePem,
        privateKeyPem: privateKeyPem,
        fingerprintSha256: fingerprintOfDer(der),
        createdAt: createdAt,
        validityDays: int.tryParse(validityRaw ?? '') ?? validityDays,
      );
    } on Object {
      return null;
    }
  }

  Future<DeviceIdentity> _generateAndStore(String deviceId) async {
    // EC P-256: generate cepat di pure Dart (RSA-2048 jauh lebih lambat),
    // TLS 1.2/1.3 BoringSSL dart:io mendukung ECDSA P-256 di
    // Windows/Linux/Android. Kurva 'prime256v1' = NIST P-256.
    final pair = CryptoUtils.generateEcKeyPair(curve: 'prime256v1');
    final privateKey = pair.privateKey as ECPrivateKey;
    final publicKey = pair.publicKey as ECPublicKey;

    final csrPem = X509Utils.generateEccCsrPem(
      {'CN': deviceId, 'O': 'LAN File Drop Mesh'},
      privateKey,
      publicKey,
    );
    // Serial acak positif (desimal) agar tidak semua perangkat serial "1".
    final serial = BigInt.from(_random.nextInt(1 << 31)) *
            BigInt.from(1 << 31) +
        BigInt.from(_random.nextInt(1 << 31));
    final certificatePem = X509Utils.generateSelfSignedCertificate(
      privateKey,
      csrPem,
      validityDays,
      serialNumber: serial.toString(),
    );
    final privateKeyPem = CryptoUtils.encodeEcPrivateKeyToPem(privateKey);
    final createdAt = DateTime.now().toUtc();

    await _store.write(_keyCertificate, certificatePem);
    await _store.write(_keyCreatedAt, createdAt.toIso8601String());
    await _store.write(_keyValidityDays, '$validityDays');
    await _store.write(_keyPrivateKey, privateKeyPem); // commit marker

    return DeviceIdentity(
      deviceId: deviceId,
      certificatePem: certificatePem,
      privateKeyPem: privateKeyPem,
      fingerprintSha256: fingerprintOfDer(pemToDer(certificatePem)),
      createdAt: createdAt,
      validityDays: validityDays,
    );
  }

  /// Hapus identitas (reset/rotasi). Fingerprint lama tidak berlaku lagi;
  /// semua peer harus pairing ulang. Daftar trusted di perangkat INI
  /// adalah urusan TrustedDeviceStore (Hana), bukan dihapus di sini.
  Future<void> resetIdentity() async {
    await _store.delete(_keyPrivateKey);
    await _store.delete(_keyCertificate);
    await _store.delete(_keyCreatedAt);
    await _store.delete(_keyValidityDays);
  }
}

/// HttpClient yang HANYA percaya sertifikat dengan fingerprint persis
/// [expectedFingerprintSha256] (pin hasil pairing).
///
/// Kenapa bentuknya begini:
/// - `withTrustedRoots: false`: sertifikat self-signed peer memang tidak
///   akan lolos verifikasi CA, jadi keputusan selalu jatuh ke callback.
///   Tanpa ini, sertifikat dari CA publik/root terpasang penyerang bisa
///   lolos tanpa callback pernah dipanggil (pinning fail-open).
/// - Callback hanya menerima kecocokan fingerprint persis; tidak pernah
///   `=> true`. Hostname/IP tidak dipercaya (IP LAN berubah-ubah),
///   fingerprint-lah identitasnya.
/// - Untuk peer asing (belum pairing) JANGAN pakai client ini dengan pin
///   kosong; alur pairing harus menangkap fingerprint yang disajikan
///   handshake, menampilkannya/ memverifikasinya lewat kode pairing,
///   baru menyimpan pin-nya (Hana/Roxy). Lihat catatan riset Aoi.
HttpClient pinnedHttpClient(String expectedFingerprintSha256) {
  final pin = normalizeFingerprint(expectedFingerprintSha256);
  if (pin.length != 64) {
    throw ArgumentError.value(
      expectedFingerprintSha256,
      'expectedFingerprintSha256',
      'Pin harus fingerprint SHA-256 (64 hex); menolak membuat klien '
          'tanpa pin agar tidak ada jalur plaintext/tanpa verifikasi.',
    );
  }
  final client = HttpClient(
    context: SecurityContext(withTrustedRoots: false),
  );
  client.badCertificateCallback = (cert, host, port) =>
      fingerprintMatches(fingerprintOfDer(cert.der), pin);
  return client;
}

/// WebSocket (clipboard) di atas TLS terpaku yang sama:
/// `wss://host:port/clipboard` + klien terpaku fingerprint peer.
/// Clipboard hanya untuk trusted + opt-in ditegakkan Rio di handler;
/// di sini transport-nya saja yang tidak boleh plaintext.
Future<WebSocket> connectPinnedWebSocket(
  Uri wssUri,
  String expectedFingerprintSha256,
) async {
  if (wssUri.scheme != 'wss') {
    throw ArgumentError.value(
      wssUri,
      'wssUri',
      'Clipboard wajib wss:// (TLS terpaku), bukan ws:// plaintext.',
    );
  }
  return WebSocket.connect(
    wssUri.toString(),
    customClient: pinnedHttpClient(expectedFingerprintSha256),
  );
}
