/// Identity handshake, fingerprint pinning, and offer rate-limiting for
/// LAN File Drop & Clipboard Mesh (basis v0.1.2, keputusan Matt
/// 2026-12-16).
///
/// Why not pure mTLS? In dart:io a client certificate that does not
/// verify against the server SecurityContext's trusted certificates
/// (e.g. a foreign device's self-signed certificate) fails the TLS
/// handshake, so the request never reaches the app and the manual
/// pop-up for foreign devices could never appear. The design here is:
///
/// - Transport: TLS is mandatory. The server presents its device
///   certificate; the client pins it by SHA-256 fingerprint learned at
///   pairing (see [isPinnedCertificate]). No plaintext path exists in
///   production code paths (the server refuses to start without a
///   [SecurityContext] unless a test-only flag is set).
/// - Sender identity: challenge-response. The receiver issues a
///   single-use nonce ([PeerAuthenticator.issueChallenge]); the sender
///   signs a canonical payload binding receiver fingerprint, nonce,
///   sender fingerprint, purpose, and the offer-manifest hash with its
///   device-certificate private key. The receiver checks
///   `sha256(certificate DER) == claimed fingerprint` and verifies the
///   signature against the public key inside that certificate before
///   any file data is accepted. Discovery broadcasts (UDP/mDNS) are
///   only hints: an id/name/IP from a broadcast proves nothing.
/// - Trusted = fingerprint found in the trusted-device store (Hana's
///   TrustedDeviceStore, adapted to [TrustedPeerLookup]) and the
///   presented public key matches the stored one: auto-accept.
///   Foreign = proof is self-consistent but unknown: manual pop-up,
///   at most one pending pop-up per peer fingerprint plus a cooldown
///   after rejection ([PendingOfferGate]).
///
/// One fingerprint per device (kontrak Raphael 2026-12-16):
/// fingerprint = SHA-256 of the device certificate DER, lowercase
/// hex. It is the only trusted identity: pairing compares it, the
/// trusted store keys on it, and the TLS client pins it.
///
/// The signature primitive is injected ([IdentitySigner] /
/// [IdentityVerifier]) because key generation/storage is the platform
/// layer's job (Aoi: EC P-256 device certificate, private key in
/// secure storage, signing exposed as a service, never raw). The
/// verifier implementation must extract the public key from the
/// presented certificate DER (e.g. via basic_utils) so the signature
/// is bound to the fingerprinted certificate, including for foreign
/// devices whose certificate is not yet in the trusted store.
///
/// Dependency: `crypto: ^3.0.8` (SHA-256; dart:core has no hash).
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// SHA-256 hex (lowercase, no separators) of [bytes].
String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

/// Normalizes a fingerprint for comparison/storage: strips `:`, spaces
/// and `-`, lowercases. Returns null when the result is not exactly
/// 64 hex characters (a SHA-256 digest).
String? normalizeFingerprint(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'[:\s-]'), '').toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(cleaned)) return null;
  return cleaned;
}

/// Human display form: uppercase byte pairs separated by `:`.
String formatFingerprint(String normalized) {
  final pairs = <String>[];
  for (var i = 0; i + 2 <= normalized.length; i += 2) {
    pairs.add(normalized.substring(i, i + 2).toUpperCase());
  }
  return pairs.join(':');
}

/// Constant-time string equality (lengths are public: fingerprints and
/// tokens have fixed size).
bool constantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

/// Device fingerprint: SHA-256 hex of the certificate DER
/// (kontrak bersama; lowercase, no separators).
String fingerprintOfCertificate(List<int> certDerBytes) =>
    sha256Hex(certDerBytes);

/// TLS pinning check: true iff SHA-256 of the certificate DER equals
/// the pinned fingerprint. Pure function so it is unit-testable
/// without a real certificate; the client calls it from
/// `HttpClient.badCertificateCallback` with `cert.der`.
bool isPinnedCertificate(List<int> certDer, String expectedFingerprint) {
  final expected = normalizeFingerprint(expectedFingerprint);
  if (expected == null) return false;
  return constantTimeEquals(sha256Hex(certDer), expected);
}

/// Signs payloads with this device's identity private key.
/// Implemented by the platform/key-storage layer (Aoi).
abstract interface class IdentitySigner {
  /// This device's certificate, DER-encoded.
  List<int> get certificateDerBytes;

  /// [fingerprintOfCertificate] of [certificateDerBytes].
  String get fingerprint;

  /// Signs with the certificate private key (secure-storage backed;
  /// the key itself is never exposed to this layer).
  Future<List<int>> sign(List<int> payload);
}

/// Verifies identity signatures against the public key inside the
/// presented certificate DER. Must return false (not throw) for a
/// malformed certificate/signature.
abstract interface class IdentityVerifier {
  Future<bool> verify({
    required List<int> certificateDerBytes,
    required List<int> payload,
    required List<int> signature,
  });
}

/// [IdentitySigner] adapter over the platform identity service
/// (Aoi): certificate DER + a sign callback backed by secure
/// storage. The private key never enters this layer.
class CallbackIdentitySigner implements IdentitySigner {
  CallbackIdentitySigner({
    required this.certificateDerBytes,
    required this._signCallback,
  });

  @override
  final List<int> certificateDerBytes;
  final Future<List<int>> Function(List<int> payload) _signCallback;

  @override
  String get fingerprint => fingerprintOfCertificate(certificateDerBytes);

  @override
  Future<List<int>> sign(List<int> payload) => _signCallback(payload);
}

/// One trusted-device record, as the transfer layer needs it. Hana's
/// TrustedDeviceStore adapts its records to this shape.
class TrustedPeerRecord {
  const TrustedPeerRecord({
    required this.id,
    required this.name,
    required this.fingerprint,
    required this.certificateDerBytes,
  });

  final String id;
  final String name;

  /// Device fingerprint (SHA-256 of [certificateDerBytes]),
  /// normalized lowercase hex. The TLS client pins this same value
  /// when dialing the peer.
  final String fingerprint;
  final List<int> certificateDerBytes;
}

/// Lookup into the trusted-device store, keyed by certificate
/// fingerprint (never by claimed id/name/IP).
abstract interface class TrustedPeerLookup {
  Future<TrustedPeerRecord?> byFingerprint(String normalizedFingerprint);
}

/// In-memory [TrustedPeerLookup] (tests, and a simple adapter base).
class MapTrustedPeerLookup implements TrustedPeerLookup {
  MapTrustedPeerLookup(Iterable<TrustedPeerRecord> records)
      : _byFingerprint = {
          for (final r in records)
            normalizeFingerprint(r.fingerprint) ?? r.fingerprint: r,
        };

  final Map<String, TrustedPeerRecord> _byFingerprint;

  @override
  Future<TrustedPeerRecord?> byFingerprint(
          String normalizedFingerprint) async =>
      _byFingerprint[normalizedFingerprint];
}

/// A peer whose identity proof verified. [trusted] is true only when
/// the fingerprint is in the trusted store with a matching key.
class VerifiedPeerIdentity {
  const VerifiedPeerIdentity({
    required this.id,
    required this.name,
    required this.fingerprint,
    required this.certificateDerBytes,
    required this.trusted,
  });

  final String id;
  final String name;
  final String fingerprint;
  final List<int> certificateDerBytes;
  final bool trusted;
}

/// Canonical payload the sender signs for an offer. Binding the
/// receiver fingerprint prevents replaying a proof to another device;
/// binding the manifest hash prevents swapping files after signing.
List<int> offerProofPayload({
  required String receiverFingerprint,
  required String nonceBase64,
  required String senderFingerprint,
  required String manifestHashHex,
}) =>
    utf8.encode('lan-file-drop/v1/offer\n'
        '$receiverFingerprint\n'
        '$nonceBase64\n'
        '$senderFingerprint\n'
        '$manifestHashHex');

/// Canonical payload for a clipboard session (Rio's WS handler: first
/// frame carries fingerprint/certificate/nonce/signature over this).
List<int> clipboardProofPayload({
  required String receiverFingerprint,
  required String nonceBase64,
  required String senderFingerprint,
}) =>
    utf8.encode('lan-file-drop/v1/clipboard\n'
        '$receiverFingerprint\n'
        '$nonceBase64\n'
        '$senderFingerprint');

/// Canonical payload for a pairing request/completion (integrasi
/// Raphael v0.2.0). [action] is 'start' or 'complete'; the completion
/// payload also binds the entered [code] so a captured proof cannot be
/// replayed with a different code. The code itself is only ever shown
/// on the receiver's screen, never returned by the start endpoint.
List<int> pairingProofPayload({
  required String action,
  required String receiverFingerprint,
  required String nonceBase64,
  required String senderFingerprint,
  String code = '',
}) =>
    utf8.encode('lan-file-drop/v1/pairing/$action\n'
        '$receiverFingerprint\n'
        '$nonceBase64\n'
        '$senderFingerprint\n'
        '$code');

/// Canonical payload signed per upload (header `X-Peer-Signature`), so
/// a leaked session token alone cannot upload from another device.
List<int> uploadProofPayload({
  required String sessionId,
  required String uploadNonceBase64,
  required String senderFingerprint,
  required String fileName,
}) =>
    utf8.encode('lan-file-drop/v1/upload\n'
        '$sessionId\n'
        '$uploadNonceBase64\n'
        '$senderFingerprint\n'
        '$fileName');

class _Challenge {
  _Challenge(this.nonceBase64, this.expiresAt);
  final String nonceBase64;
  final DateTime expiresAt;
}

/// Issues and verifies single-use identity challenges.
///
/// - One outstanding challenge per sender fingerprint (a new request
///   replaces the old one), short expiry, and a global cap, so the
///   unauthenticated handshake endpoint cannot grow memory unbounded.
/// - A nonce is consumed on first verification attempt, success or
///   failure: no replay, no signature-guessing retries on one nonce.
class PeerAuthenticator {
  PeerAuthenticator({
    required this.ownFingerprint,
    required this.verifier,
    this.trustedPeers,
    this.challengeTtl = const Duration(seconds: 60),
    this.maxOutstandingChallenges = 64,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// This device's certificate fingerprint (normalized).
  final String ownFingerprint;
  final IdentityVerifier verifier;
  final TrustedPeerLookup? trustedPeers;
  final Duration challengeTtl;
  final int maxOutstandingChallenges;
  final DateTime Function() _clock;
  final Random _random = Random.secure();
  // Multiple outstanding challenges per fingerprint: parallel sends
  // from the same device each handshake first, and a single-slot map
  // let the second handshake overwrite (and silently invalidate) the
  // first session's nonce -> 'identity proof failed' for a legit peer.
  final Map<String, List<_Challenge>> _challenges = {};

  /// Cap per fingerprint so one peer cannot flood the challenge store.
  static const int maxChallengesPerFingerprint = 8;

  /// Returns a fresh nonce for [senderFingerprint], or null when the
  /// fingerprint is malformed or the outstanding cap is reached.
  String? issueChallenge(String senderFingerprint) {
    final fp = normalizeFingerprint(senderFingerprint);
    if (fp == null) return null;
    _prune();
    final outstanding = _challenges.putIfAbsent(fp, () => []);
    final total =
        _challenges.values.fold(0, (sum, list) => sum + list.length);
    if (outstanding.length >= maxChallengesPerFingerprint ||
        total >= maxOutstandingChallenges) {
      return null;
    }
    final nonce =
        base64Url.encode(List<int>.generate(32, (_) => _random.nextInt(256)));
    outstanding.add(_Challenge(nonce, _clock().add(challengeTtl)));
    return nonce;
  }

  /// Verifies a proof. [payloadFor] builds the canonical payload from
  /// the consumed nonce (offer/clipboard variants above). Returns the
  /// verified identity, or null on any failure: unknown/expired/
  /// replayed nonce, fingerprint not matching the public key, bad
  /// signature, or a trusted-store record whose key/id does not match
  /// the proof (possible spoofing; caller should reject, not pop up).
  Future<VerifiedPeerIdentity?> verifyProof({
    required String claimedId,
    required String claimedName,
    required String claimedFingerprint,
    required List<int> certificateDerBytes,
    required String nonceBase64,
    required List<int> signature,
    required List<int> Function(String nonceBase64) payloadFor,
  }) async {
    final fp = normalizeFingerprint(claimedFingerprint);
    if (fp == null) return null;
    _prune();
    // Consume only the matching nonce (single-use, win or lose). A
    // wrong/unknown nonce must not burn a legitimate parallel
    // session's challenge, so non-matching entries stay outstanding
    // until they expire.
    final outstanding = _challenges[fp];
    final index =
        outstanding?.indexWhere((c) => c.nonceBase64 == nonceBase64) ?? -1;
    if (outstanding == null || index < 0) {
      return null;
    }
    outstanding.removeAt(index);
    if (outstanding.isEmpty) _challenges.remove(fp);
    if (!constantTimeEquals(
        fingerprintOfCertificate(certificateDerBytes), fp)) {
      return null;
    }
    final ok = await verifier.verify(
      certificateDerBytes: certificateDerBytes,
      payload: payloadFor(nonceBase64),
      signature: signature,
    );
    if (!ok) return null;

    final record = await trustedPeers?.byFingerprint(fp);
    if (record == null) {
      return VerifiedPeerIdentity(
        id: claimedId,
        name: claimedName,
        fingerprint: fp,
        certificateDerBytes: certificateDerBytes,
        trusted: false,
      );
    }
    // Trusted fingerprint but a different key or id than paired:
    // treat as spoofing and reject outright (no pop-up, no accept).
    if (fingerprintOfCertificate(record.certificateDerBytes) != fp ||
        record.id != claimedId) {
      return null;
    }
    return VerifiedPeerIdentity(
      id: record.id,
      name: record.name,
      fingerprint: fp,
      certificateDerBytes: certificateDerBytes,
      trusted: true,
    );
  }

  void _prune() {
    final now = _clock();
    _challenges.removeWhere((_, list) {
      list.removeWhere((c) => now.isAfter(c.expiresAt));
      return list.isEmpty;
    });
  }
}

enum PendingGateDecision { allowed, alreadyPending, coolingDown, tooManyPending }

class PendingGateResult {
  const PendingGateResult(this.decision, {this.retryAfter});
  final PendingGateDecision decision;

  /// For [PendingGateDecision.coolingDown]: time until a new pop-up
  /// from this peer may be shown.
  final Duration? retryAfter;
  bool get allowed => decision == PendingGateDecision.allowed;
}

/// At most one pending manual-accept pop-up per peer fingerprint, a
/// cooldown after rejection/timeout, and a global pending cap (an
/// attacker can mint many keypairs; the user must not drown in
/// pop-ups). Keyed by proven fingerprint, so changing id/name/IP does
/// not evade it. Trusted peers never enter this gate (auto-accept).
class PendingOfferGate {
  PendingOfferGate({
    this.cooldown = const Duration(seconds: 60),
    this.maxPendingTotal = 3,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration cooldown;
  final int maxPendingTotal;
  final DateTime Function() _clock;
  final Set<String> _pending = {};
  final Map<String, DateTime> _cooldownUntil = {};

  /// Tries to open a pop-up slot for [fingerprint]. On
  /// [PendingGateDecision.allowed] the caller MUST call [complete]
  /// exactly once with the pop-up outcome.
  PendingGateResult tryAcquire(String fingerprint) {
    final fp = normalizeFingerprint(fingerprint) ?? fingerprint;
    if (_pending.contains(fp)) {
      return const PendingGateResult(PendingGateDecision.alreadyPending);
    }
    final until = _cooldownUntil[fp];
    final now = _clock();
    if (until != null && now.isBefore(until)) {
      return PendingGateResult(PendingGateDecision.coolingDown,
          retryAfter: until.difference(now));
    }
    if (_pending.length >= maxPendingTotal) {
      return const PendingGateResult(PendingGateDecision.tooManyPending);
    }
    _pending.add(fp);
    return const PendingGateResult(PendingGateDecision.allowed);
  }

  /// Releases the slot. Rejection (including pop-up timeout) starts
  /// the cooldown; acceptance clears any cooldown.
  void complete(String fingerprint, {required bool accepted}) {
    final fp = normalizeFingerprint(fingerprint) ?? fingerprint;
    _pending.remove(fp);
    if (accepted) {
      _cooldownUntil.remove(fp);
    } else {
      _cooldownUntil[fp] = _clock().add(cooldown);
      // Bound memory: drop long-expired cooldown entries.
      final now = _clock();
      _cooldownUntil.removeWhere((_, until) => now.isAfter(until));
    }
  }

  bool isPending(String fingerprint) =>
      _pending.contains(normalizeFingerprint(fingerprint) ?? fingerprint);
}
