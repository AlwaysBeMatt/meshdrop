// Tes verifier ECDSA P-256 Aoi (interface IdentityVerifier Roxy).
//
// Fixture dibuat dengan OpenSSL 3.0.13 (2026-12-16): sertifikat
// self-signed EC prime256v1 + tanda tangan `openssl dgst -sha256
// -sign` (DER) atas payload di bawah. Private key fixture sudah
// dihapus dan TIDAK ikut di zip; yang tertanam hanya DER sertifikat
// publik + tanda tangannya. Logika yang sama sudah divalidasi Aoi
// lewat prototipe terhadap fixture ini sebelum diserahkan; tes Dart
// ini antrean verifikasi di mesin Matt (mesin tim belum punya SDK):
// flutter test test/ecdsa_p256_verifier_test.dart

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_file_drop_mesh/core/platform/ecdsa_p256_verifier.dart';

final Uint8List _payload = utf8.encode('lanmesh-handshake-test-payload-v1');

// Sertifikat P-256 perangkat tes 1 (DER, base64).
final Uint8List _certDer1 = base64.decode(
  'MIIByTCCAW+gAwIBAgIUbyzgOB01e7RlX51+WMga1Y3TsJ8wCgYIKoZIzj0EAwIwOjEW'
  'MBQGA1UEAwwNdGVzdC1kZXZpY2UtMTEgMB4GA1UECgwXTEFOIEZpbGUgRHJvcCBNZXNo'
  'IFRlc3QwHhcNMjYxMjE2MDQ1NjU0WhcNMzYxMjEzMDQ1NjU0WjA6MRYwFAYDVQQDDA10'
  'ZXN0LWRldmljZS0xMSAwHgYDVQQKDBdMQU4gRmlsZSBEcm9wIE1lc2ggVGVzdDBZMBMG'
  'ByqGSM49AgEGCCqGSM49AwEHA0IABLSDJpyTepDF1bt5IgS5UBUniJfX3ntpTsX+U6MY'
  'jPGeO9mH4Y6DUIZol6Kw9q77bnCyem12tAyLoo5pZOzau52jUzBRMB0GA1UdDgQWBBQq'
  '7Cd/PRZ1XnStL1CTiWj9Wy36BzAfBgNVHSMEGDAWgBQq7Cd/PRZ1XnStL1CTiWj9Wy36'
  'BzAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIQCIE0cYccvZ+Of2+vEw'
  'svSlaCIUEIIJ+V4f0B9IAJZMjwIgSJL8ezFKQdwKTvcDSwhLBKVkUdHyT89ezpKjCL7H'
  'Ek8=',
);

// Sertifikat P-256 perangkat tes 2 (kunci berbeda).
final Uint8List _certDer2 = base64.decode(
  'MIIByTCCAW+gAwIBAgIUTLjLzElAqKOYEAPdCc8eEOnBXKowCgYIKoZIzj0EAwIwOjEW'
  'MBQGA1UEAwwNdGVzdC1kZXZpY2UtMjEgMB4GA1UECgwXTEFOIEZpbGUgRHJvcCBNZXNo'
  'IFRlc3QwHhcNMjYxMjE2MDQ1NjU0WhcNMzYxMjEzMDQ1NjU0WjA6MRYwFAYDVQQDDA10'
  'ZXN0LWRldmljZS0yMSAwHgYDVQQKDBdMQU4gRmlsZSBEcm9wIE1lc2ggVGVzdDBZMBMG'
  'ByqGSM49AgEGCCqGSM49AwEHA0IABJNHr4KjjYNfISQLHV/z//khekN7dYlb2tAvNYoi'
  'hGDEWCsoD/tXM86FOQDA0B5kVYHf6im+T5QSLekJrdAgWxCjUzBRMB0GA1UdDgQWBBRJ'
  'Vly9a+HKJX2cz7YXZwaDVp1zNzAfBgNVHSMEGDAWgBRJVly9a+HKJX2cz7YXZwaDVp1z'
  'NzAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIGy5rcIBKTVx5X3wNnaY'
  'h7NZwLS0E87LguaSN6fotPwaAiEA1PPMirkOnvWwa19vik2Lm+rhBY/ssYISOeGX8Eso'
  '/+Y=',
);

// Sertifikat P-384: kurva salah, harus ditolak walau DER-nya sah.
final Uint8List _certDer384 = base64.decode(
  'MIIBxzCCAUygAwIBAgIUMop9vQk5I8DB0mwRzdlzB2d3FgkwCgYIKoZIzj0EAwIwGjEY'
  'MBYGA1UEAwwPdGVzdC1kZXZpY2UtMzg0MB4XDTI2MTIxNjA0NTY1NFoXDTM2MTIxMzA0'
  'NTY1NFowGjEYMBYGA1UEAwwPdGVzdC1kZXZpY2UtMzg0MHYwEAYHKoZIzj0CAQYFK4EE'
  'ACIDYgAEQ0GqrqIRqdx2jFcLF8RQkuILYmH72Ymf4S+lbQpL70QExEmiCN8KTi8d1zUR'
  'iTw4gxWCiCgJBmoMCAvvZNzrFyfAB6UV4+EE7m6WjoyjlGmVgs9Et3e9CoYkg52V9Rwu'
  'o1MwUTAdBgNVHQ4EFgQUWDgDBMV/w+vITWhUsBXxcfpZTCowHwYDVR0jBBgwFoAUWDgD'
  'BMV/w+vITWhUsBXxcfpZTCowDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAgNpADBm'
  'AjEAjP6CazytXqQaIGhEwyrwLSuI1u7822YziYbrSOureoxy0iWK0LoASCLNu7omaEYIA'
  'jEA6L53Tep6iNcIXetid69Tkp7hyoakAELurASOrLNdPlSkGDnQ50j1KerxRY/FWt8B',
);

// Tanda tangan DER ECDSA P-256/SHA-256 kunci tes 1 atas _payload.
final Uint8List _signature = base64.decode(
  'MEYCIQCjXHYSrmdL6lAcKPxoSO8t9bIgW+cmy22wQMIzqRj7IgIhAOGZzjIl+CZGRACE'
  'jYPbK3gRIXfpvU7PAwZdE8+qTvDH',
);

void main() {
  const verifier = EcdsaP256IdentityVerifier();

  group('tanda tangan sah', () {
    test('valid: sertifikat + payload + tanda tangan cocok', () async {
      expect(
        await verifier.verify(
          certificateDerBytes: _certDer1,
          payload: _payload,
          signature: _signature,
        ),
        isTrue,
      );
    });

    test('ekstraksi public key dari DER menghasilkan titik di kurva', () {
      final point = extractP256PublicKeyFromCertificateDer(_certDer1);
      expect(point, isNotNull);
      expect(point!.x, greaterThan(BigInt.zero));
      expect(point.y, greaterThan(BigInt.zero));
    });
  });

  group('tanda tangan tidak sah', () {
    test('payload diutak-atik ditolak', () async {
      expect(
        await verifier.verify(
          certificateDerBytes: _certDer1,
          payload: [..._payload, 0x21],
          signature: _signature,
        ),
        isFalse,
      );
    });

    test('sertifikat kunci lain ditolak (spoof identitas)', () async {
      expect(
        await verifier.verify(
          certificateDerBytes: _certDer2,
          payload: _payload,
          signature: _signature,
        ),
        isFalse,
      );
    });

    test('satu byte tanda tangan dibalik ditolak', () async {
      final tampered = Uint8List.fromList(_signature);
      tampered[tampered.length - 1] ^= 0x01;
      expect(
        await verifier.verify(
          certificateDerBytes: _certDer1,
          payload: _payload,
          signature: tampered,
        ),
        isFalse,
      );
    });

    test('tanda tangan sampah/terpotong/byte sisa ditolak tanpa throw',
        () async {
      for (final bad in <List<int>>[
        utf8.encode('bukan-tanda-tangan'),
        _signature.sublist(0, _signature.length - 3),
        [..._signature, 0x00],
        <int>[],
        List<int>.filled(200, 0x30),
      ]) {
        expect(
          await verifier.verify(
            certificateDerBytes: _certDer1,
            payload: _payload,
            signature: bad,
          ),
          isFalse,
        );
      }
    });
  });

  group('DER sertifikat rusak', () {
    test('terpotong, sampah, kosong, byte sisa ditolak tanpa throw',
        () async {
      for (final bad in <List<int>>[
        _certDer1.sublist(0, 100),
        [0x30, 0x03, 0x02, 0x01, 0x05],
        <int>[],
        [..._certDer1, 0x00],
        List<int>.filled(maxCertificateDerBytes + 1, 0x30),
      ]) {
        expect(
          await verifier.verify(
            certificateDerBytes: bad,
            payload: _payload,
            signature: _signature,
          ),
          isFalse,
        );
        expect(extractP256PublicKeyFromCertificateDer(bad), isNull);
      }
    });

    test('sertifikat P-384 ditolak (kurva bukan prime256v1)', () async {
      expect(
        await verifier.verify(
          certificateDerBytes: _certDer384,
          payload: _payload,
          signature: _signature,
        ),
        isFalse,
      );
      expect(extractP256PublicKeyFromCertificateDer(_certDer384), isNull);
    });
  });

  group('encoding tanda tangan signer', () {
    test('encodeEcdsaSignatureDer menghasilkan DER yang bisa diparse '
        'balik oleh verifier (r/s dari fixture OpenSSL)', () {
      // r/s dibaca dari fixture: encode ulang harus identik byte-nya.
      final r = BigInt.parse(
        'A35C7612AE674BEA501C28FC6848EF2DF5B2205BE726CB6DB040C233A918FB22',
        radix: 16,
      );
      final s = BigInt.parse(
        'E199CE3225F826464400848D83DB2B78112177E9BD4ECF03065D13CFAA4EF0C7',
        radix: 16,
      );
      expect(encodeEcdsaSignatureDer(r, s), _signature);
    });
  });
}
