// Verifier ECDSA P-256 untuk handshake identitas — bagian Aoi
// (integrasi v0.2.0, interface dari Roxy di transfer_security.dart).
//
// Kontrak tanda tangan (dikunci di sini, dipakai signer + verifier):
// - Algoritma: ECDSA di atas kurva NIST P-256 (prime256v1/secp256r1)
//   dengan digest SHA-256 atas payload kanonik apa adanya.
// - Encoding tanda tangan: DER ASN.1 `SEQUENCE { INTEGER r, INTEGER s }`
//   (format X9.62/OpenSSL), BUKAN raw r||s 64 byte. Signer Aoi
//   (DeviceIdentity.signPayload) menghasilkan format yang sama lewat
//   [encodeEcdsaSignatureDer].
// - Public key diambil dari SubjectPublicKeyInfo di dalam DER
//   sertifikat X.509 yang disajikan peer, jadi tanda tangan terikat ke
//   sertifikat yang fingerprint-nya (SHA-256 DER) dicek Roxy/Hana.
//
// Kenapa parser DER + matematika kurva ditulis sendiri di sini, bukan
// basic_utils: basic_utils tidak menyediakan ekstraksi ECPublicKey dari
// DER sertifikat secara langsung (x509CertificateFromPem mengembalikan
// model data, bukan objek kunci), dan verifier ini harus fail-closed
// untuk DER rusak tanpa melempar exception (kontrak IdentityVerifier
// Roxy: return false, jangan throw). Parser di bawah ketat: panjang
// DER harus minimal & persis, tidak ada byte sisa, OID harus persis
// id-ecPublicKey + prime256v1, titik harus uncompressed, di dalam
// rentang field, dan benar-benar di kurva P-256.
//
// Dependensi: hanya `crypto` (SHA-256, sudah diterima Raphael untuk
// modul Roxy/Hana). Tidak ada dependensi baru.
//
// Catatan jujur: aritmetika BigInt Dart tidak constant-time. Untuk
// verifikasi (semua nilai publik: public key, payload, tanda tangan)
// itu bukan kebocoran rahasia. Signer tetap memakai basic_utils/
// pointycastle di device_identity_service.dart; private key tidak
// pernah masuk modul ini.

import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../features/transfer/transfer_security.dart';

/// Batas ukuran DER sertifikat yang diterima (selaras batas 16 KiB di
/// TrustedDeviceStore Hana). Lebih besar = ditolak, bukan diparse.
const int maxCertificateDerBytes = 16 * 1024;

/// Batas ukuran tanda tangan DER P-256 (maksimum sah 72 byte; beri
/// sedikit ruang, tolak sisanya sebelum parse).
const int maxSignatureDerBytes = 128;

// Parameter kurva NIST P-256 (FIPS 186-4 / SEC 2).
final BigInt _p = BigInt.parse(
  'FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF',
  radix: 16,
);
final BigInt _a = _p - BigInt.from(3);
final BigInt _b = BigInt.parse(
  '5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B',
  radix: 16,
);
final BigInt _gx = BigInt.parse(
  '6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296',
  radix: 16,
);
final BigInt _gy = BigInt.parse(
  '4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5',
  radix: 16,
);
final BigInt _n = BigInt.parse(
  'FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551',
  radix: 16,
);

// OID id-ecPublicKey (1.2.840.10045.2.1) dan prime256v1
// (1.2.840.10045.3.1.7), encoding DER isi OID-nya saja.
const List<int> _oidEcPublicKey = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01];
const List<int> _oidPrime256v1 = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07];

/// Titik public key P-256 hasil ekstraksi dari DER sertifikat.
class P256PublicKeyPoint {
  const P256PublicKeyPoint(this.x, this.y);

  final BigInt x;
  final BigInt y;
}

/// Implementasi produksi [IdentityVerifier] Roxy: ECDSA P-256/SHA-256
/// terhadap public key di dalam DER sertifikat yang disajikan.
///
/// Fail-closed sesuai kontrak interface: DER rusak/bukan P-256,
/// tanda tangan rusak, atau payload tidak cocok semuanya menghasilkan
/// `false`, tidak pernah melempar exception ke pemanggil.
class EcdsaP256IdentityVerifier implements IdentityVerifier {
  const EcdsaP256IdentityVerifier();

  @override
  Future<bool> verify({
    required List<int> certificateDerBytes,
    required List<int> payload,
    required List<int> signature,
  }) async {
    return verifyEcdsaP256(
      certificateDerBytes: certificateDerBytes,
      payload: payload,
      signature: signature,
    );
  }
}

/// Versi sinkron dari [EcdsaP256IdentityVerifier.verify], untuk tes dan
/// pemanggil yang tidak butuh Future.
bool verifyEcdsaP256({
  required List<int> certificateDerBytes,
  required List<int> payload,
  required List<int> signature,
}) {
  try {
    if (certificateDerBytes.isEmpty ||
        certificateDerBytes.length > maxCertificateDerBytes ||
        signature.isEmpty ||
        signature.length > maxSignatureDerBytes) {
      return false;
    }
    final publicKey =
        extractP256PublicKeyFromCertificateDer(certificateDerBytes);
    if (publicKey == null) return false;
    final parsed = _parseSignatureDer(signature);
    if (parsed == null) return false;
    final (r, s) = parsed;

    // z = SHA-256(payload) sebagai integer (panjang digest = panjang
    // orde kurva, jadi tidak ada pemotongan bit kiri yang diperlukan).
    final z = _bytesToBigInt(sha256.convert(payload).bytes);
    final w = s.modInverse(_n);
    final u1 = (z * w) % _n;
    final u2 = (r * w) % _n;
    final point = _addPoints(
      _multiplyPoint(u1, P256PublicKeyPoint(_gx, _gy)),
      _multiplyPoint(u2, publicKey),
    );
    if (point == null) return false; // titik di tak-hingga
    return point.x % _n == r;
  } on Object {
    // Kontrak Roxy: malformed = false, bukan throw.
    return false;
  }
}

/// Ekstrak titik public key P-256 dari SubjectPublicKeyInfo sebuah DER
/// sertifikat X.509. Mengembalikan null untuk DER apa pun yang rusak,
/// bukan EC, bukan prime256v1, titik compressed, koordinat di luar
/// field, atau titik yang tidak di kurva.
P256PublicKeyPoint? extractP256PublicKeyFromCertificateDer(List<int> der) {
  try {
    if (der.isEmpty || der.length > maxCertificateDerBytes) return null;
    final top = _DerReader(der);
    final certificate = _DerReader(top.expect(0x30)); // Certificate SEQ
    if (!top.isDone) return null; // byte sisa setelah sertifikat

    final tbs = _DerReader(certificate.expect(0x30)); // tbsCertificate
    certificate.expect(0x30); // signatureAlgorithm
    certificate.expect(0x03); // signatureValue BIT STRING
    if (!certificate.isDone) return null;

    // tbsCertificate: [0] version (opsional), serialNumber, signature,
    // issuer, validity, subject, subjectPublicKeyInfo, ...
    final first = tbs.read();
    if (first.tag != 0xA0) {
      // Tanpa [0] berarti elemen pertama adalah serialNumber.
      if (first.tag != 0x02) return null;
    } else {
      tbs.expect(0x02); // serialNumber
    }
    tbs.expect(0x30); // signature
    tbs.expect(0x30); // issuer
    tbs.expect(0x30); // validity
    tbs.expect(0x30); // subject
    final spki = _DerReader(tbs.expect(0x30)); // subjectPublicKeyInfo

    final algorithm = _DerReader(spki.expect(0x30));
    final keyOid = algorithm.expect(0x06);
    final curveOid = algorithm.expect(0x06);
    if (!algorithm.isDone) return null;
    if (!_bytesEqual(keyOid, _oidEcPublicKey) ||
        !_bytesEqual(curveOid, _oidPrime256v1)) {
      return null; // bukan EC P-256 (mis. RSA atau P-384)
    }

    final bitString = spki.expect(0x03);
    if (!spki.isDone) return null;
    // BIT STRING: byte pertama = jumlah bit tak-terpakai (harus 0),
    // lalu titik uncompressed 0x04 || X(32) || Y(32).
    if (bitString.length != 66 || bitString[0] != 0 || bitString[1] != 0x04) {
      return null;
    }
    final x = _bytesToBigInt(bitString.sublist(2, 34));
    final y = _bytesToBigInt(bitString.sublist(34, 66));
    if (x >= _p || y >= _p) return null;
    // y^2 == x^3 + a*x + b (mod p)
    final left = (y * y) % _p;
    final right = (x * x * x + _a * x + _b) % _p;
    if (left != right) return null;
    return P256PublicKeyPoint(x, y);
  } on Object {
    return null;
  }
}

/// Encode (r, s) sebagai tanda tangan DER `SEQUENCE { INTEGER r,
/// INTEGER s }` — format yang diterima [verifyEcdsaP256] dan OpenSSL.
/// Dipakai signer Aoi supaya formatnya dikunci di satu tempat.
Uint8List encodeEcdsaSignatureDer(BigInt r, BigInt s) {
  final body = <int>[
    ..._encodeDerInteger(r),
    ..._encodeDerInteger(s),
  ];
  return Uint8List.fromList([0x30, body.length, ...body]);
}

List<int> _encodeDerInteger(BigInt value) {
  if (value <= BigInt.zero) {
    throw ArgumentError.value(value, 'value', 'r/s harus positif');
  }
  var hex = value.toRadixString(16);
  if (hex.length.isOdd) hex = '0$hex';
  final bytes = <int>[
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
  if (bytes.first & 0x80 != 0) bytes.insert(0, 0); // jaga tetap positif
  return [0x02, bytes.length, ...bytes];
}

/// Parse tanda tangan DER ketat: SEQUENCE persis dua INTEGER positif
/// minimal, masing-masing di [1, n-1], tanpa byte sisa.
(BigInt, BigInt)? _parseSignatureDer(List<int> signature) {
  final top = _DerReader(signature);
  final body = _DerReader(top.expect(0x30));
  if (!top.isDone) return null;
  final r = _parseDerPositiveInt(body.expect(0x02));
  final s = _parseDerPositiveInt(body.expect(0x02));
  if (!body.isDone || r == null || s == null) return null;
  return (r, s);
}

BigInt? _parseDerPositiveInt(List<int> bytes) {
  if (bytes.isEmpty || bytes.length > 33) return null;
  if (bytes.first & 0x80 != 0) return null; // negatif
  // Encoding DER harus minimal: 0x00 di depan hanya bila bit tanda set.
  if (bytes.length > 1 && bytes[0] == 0 && bytes[1] & 0x80 == 0) return null;
  final value = _bytesToBigInt(bytes);
  if (value <= BigInt.zero || value >= _n) return null;
  return value;
}

P256PublicKeyPoint? _addPoints(
  P256PublicKeyPoint? p1,
  P256PublicKeyPoint? p2,
) {
  if (p1 == null) return p2;
  if (p2 == null) return p1;
  if (p1.x == p2.x && (p1.y + p2.y) % _p == BigInt.zero) {
    return null; // P + (-P) = titik di tak-hingga
  }
  final BigInt slope;
  if (p1.x == p2.x && p1.y == p2.y) {
    slope = ((BigInt.from(3) * p1.x * p1.x + _a) *
            (BigInt.two * p1.y).modInverse(_p)) %
        _p;
  } else {
    slope = ((p2.y - p1.y) * (p2.x - p1.x).modInverse(_p)) % _p;
  }
  final x3 = (slope * slope - p1.x - p2.x) % _p;
  final y3 = (slope * (p1.x - x3) - p1.y) % _p;
  return P256PublicKeyPoint(x3, y3);
}

P256PublicKeyPoint? _multiplyPoint(BigInt scalar, P256PublicKeyPoint point) {
  P256PublicKeyPoint? result;
  var addend = point;
  var k = scalar;
  while (k > BigInt.zero) {
    if (k.isOdd) result = _addPoints(result, addend);
    addend = _addPoints(addend, addend)!;
    k = k >> 1;
  }
  return result;
}

BigInt _bytesToBigInt(List<int> bytes) {
  var value = BigInt.zero;
  for (final byte in bytes) {
    value = (value << 8) | BigInt.from(byte & 0xFF);
  }
  return value;
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class _DerElement {
  const _DerElement(this.tag, this.content);

  final int tag;
  final Uint8List content;
}

/// Pembaca DER minimal yang ketat: tag satu byte, panjang bentuk
/// pendek/panjang yang minimal, tanpa indefinite length, tanpa
/// overrun. Semua pelanggaran melempar [FormatException] yang
/// ditangkap pemanggil dan diubah jadi null/false.
class _DerReader {
  _DerReader(List<int> bytes) : _bytes = Uint8List.fromList(bytes);

  final Uint8List _bytes;
  int _offset = 0;

  bool get isDone => _offset == _bytes.length;

  _DerElement read() {
    if (_offset >= _bytes.length) {
      throw const FormatException('DER terpotong: tag hilang');
    }
    final tag = _bytes[_offset++];
    if (tag & 0x1F == 0x1F) {
      throw const FormatException('DER tag multi-byte tidak didukung');
    }
    if (_offset >= _bytes.length) {
      throw const FormatException('DER terpotong: panjang hilang');
    }
    final firstLengthByte = _bytes[_offset++];
    final int length;
    if (firstLengthByte == 0x80) {
      throw const FormatException('DER indefinite length dilarang');
    } else if (firstLengthByte & 0x80 != 0) {
      final count = firstLengthByte & 0x7F;
      if (count == 0 || count > 4 || _offset + count > _bytes.length) {
        throw const FormatException('DER panjang tidak valid');
      }
      if (_bytes[_offset] == 0) {
        throw const FormatException('DER panjang tidak minimal');
      }
      var value = 0;
      for (var i = 0; i < count; i++) {
        value = (value << 8) | _bytes[_offset++];
      }
      if (value < 128) {
        throw const FormatException('DER bentuk panjang untuk nilai kecil');
      }
      length = value;
    } else {
      length = firstLengthByte;
    }
    if (_offset + length > _bytes.length) {
      throw const FormatException('DER isi melebihi buffer');
    }
    final content = Uint8List.sublistView(_bytes, _offset, _offset + length);
    _offset += length;
    return _DerElement(tag, content);
  }

  Uint8List expect(int tag) {
    final element = read();
    if (element.tag != tag) {
      throw FormatException(
        'DER tag 0x${element.tag.toRadixString(16)} != '
        '0x${tag.toRadixString(16)}',
      );
    }
    return element.content;
  }
}
