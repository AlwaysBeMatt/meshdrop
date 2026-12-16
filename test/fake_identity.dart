/// TEST-ONLY fake identity signer/verifier.
///
/// The "signature" is sha256(certificateDer + payload), which anyone
/// who knows the certificate can forge. It exists only so protocol
/// tests (nonce, binding, gate, byte counting) can run without real
/// key material. Production signing is the platform identity service
/// (Aoi, EC P-256 certificate key in secure storage) behind
/// CallbackIdentitySigner, with a verifier that extracts the public
/// key from the certificate DER.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:lan_file_drop_mesh/features/transfer/transfer_security.dart';

class FakeIdentitySigner implements IdentitySigner {
  FakeIdentitySigner(String label)
      : _certificateDerBytes =
            utf8.encode('fake-certificate-der:$label');

  final List<int> _certificateDerBytes;

  @override
  List<int> get certificateDerBytes => _certificateDerBytes;

  @override
  String get fingerprint => fingerprintOfCertificate(_certificateDerBytes);

  @override
  Future<List<int>> sign(List<int> payload) async =>
      sha256.convert([..._certificateDerBytes, ...payload]).bytes;
}

class FakeIdentityVerifier implements IdentityVerifier {
  @override
  Future<bool> verify({
    required List<int> certificateDerBytes,
    required List<int> payload,
    required List<int> signature,
  }) async {
    final expected =
        sha256.convert([...certificateDerBytes, ...payload]).bytes;
    if (expected.length != signature.length) return false;
    var diff = 0;
    for (var i = 0; i < expected.length; i++) {
      diff |= expected[i] ^ signature[i];
    }
    return diff == 0;
  }
}

TrustedPeerRecord trustedRecord({
  required String id,
  required String name,
  required FakeIdentitySigner identity,
}) =>
    TrustedPeerRecord(
      id: id,
      name: name,
      fingerprint: identity.fingerprint,
      certificateDerBytes: identity.certificateDerBytes,
    );
