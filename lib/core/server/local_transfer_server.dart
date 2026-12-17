/// Embedded local HTTP server for LAN File Drop & Clipboard Mesh.
///
/// Placement in the app: `lib/core/server/local_transfer_server.dart`.
/// Dependencies (verified on pub.dev 2026-12-16): `shelf: ^1.4.3`,
/// `shelf_router: ^1.1.5`. The WebSocket clipboard endpoint
/// (`shelf_web_socket: ^3.0.0`) is owned by Rio's ClipboardSyncManager and
/// is injected here as [LocalTransferServer.clipboardHandler] so both
/// features share one dynamic port, per ARCHITECTURE.md.
///
/// Endpoints (contract in ARCHITECTURE.md, v0.1.2 handshake):
/// - `GET  /health`           -> Peer JSON of this device (with real port)
/// - `POST /peer/handshake`   -> `{fromFingerprint}` in, single-use
///                               `{nonce, serverFingerprint}` out
/// - `POST /transfer/offer`   -> manifest + identity proof in,
///                               `{accepted, sessionToken, sessionId,
///                               uploadNonce}` out. The proof (see
///                               transfer_security.dart) is verified
///                               before anything else: trusted
///                               fingerprint = auto-accept, foreign =
///                               [LocalTransferServer.onOfferRequest]
///                               pop-up (max 1 pending per peer +
///                               cooldown), invalid proof = 401.
/// - `POST /transfer/upload`  -> headers `X-Session-Token`, `X-File-Name`
///                               (URI-component-encoded),
///                               `X-Peer-Fingerprint` and
///                               `X-Peer-Signature` (over the session
///                               upload nonce + file name), raw body
///                               streamed straight to disk. The file is
///                               never held in RAM, so multi-GB uploads
///                               are safe. Progress/speed/ETA are emitted
///                               on [LocalTransferServer.progress].
/// - `GET  /clipboard`        -> delegated to the injected WS handler.
///
/// Security notes (LAN is not a trusted network):
/// - TLS is mandatory: [LocalTransferServer.start] throws without a
///   [SecurityContext] (device certificate from the platform layer)
///   unless `allowPlaintextForTests` is set, which production code
///   must never do. Clients pin the certificate fingerprint learned
///   at pairing. There is no plaintext fallback.
/// - Sender identity is proven by challenge-response signature, never
///   by claimed id/name/IP or discovery broadcasts. A trusted id
///   claimed with a different key is rejected, not prompted.
/// - Session tokens are 32 bytes from [Random.secure] and each manifest
///   file may be uploaded exactly once under its token. Expiry is a
///   sliding [LocalTransferServer.sessionTtl]: every validated upload
///   (and its streamed chunks) pushes the deadline out, so a long
///   multi-file session does not die mid-transfer, while an idle
///   session still expires.
/// - File names must be a sanitized bare name valid on Windows too:
///   separators, `..`, forbidden/control characters, `:` (ADS),
///   reserved device names (CON, PRN, AUX, NUL, COM1-9, LPT1-9),
///   trailing dots/spaces, and names over 255 bytes are rejected, so an
///   offer can never write outside the download directory or to a
///   device. A malformed manifest is a 400, never a 500, and
///   `size < -1` is rejected (`-1` alone means unknown length).
/// - Uploads land in `<name>.part` first and are renamed atomically only
///   after the byte count matches the manifest (when the size is known).
///   The stored name is capped so `<stored>.part` also fits the 255-byte
///   component limit: a 251-255-byte manifest name is accepted, its stem
///   is truncated on a UTF-8 boundary (extension kept whole) so the
///   `.part` file can always be created, instead of failing with a 500
///   that every retry would repeat. The same cap accounts for the
///   collision suffix, so `name (1).ext` + `.part` fits too. The
///   manifest name itself is unchanged; only the on-disk name (reported
///   as `savedAs`) may be shorter.
///   Name collisions get a `name (1).ext` suffix instead of overwriting;
///   target names are reserved synchronously before any `await`, so
///   parallel sessions can never claim the same target or `.part` file.
///   A manifest slot is claimed only after header validation passes and
///   is restored if the upload then fails, so a bad request or a dropped
///   connection does not burn the slot.
/// - Known-size uploads that send more bytes than declared are aborted;
///   unknown-size (streamed zip) uploads are capped by
///   [LocalTransferServer.maxFileBytes].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

import '../../features/pairing/pairing_service.dart';
import '../../features/transfer/transfer_models.dart';
import '../../features/transfer/transfer_security.dart';

/// Asks the user (via UI) whether to accept an offer from a foreign
/// peer. Called only after the identity proof verified, so
/// `offer.fromFingerprint` is proven (show it in the pop-up); the
/// claimed name is not. Return true to accept. If no callback is
/// provided, foreign offers are rejected.
typedef OfferApprovalCallback = Future<bool> Function(TransferOffer offer);

/// Called when a peer starts pairing so the UI can show the 6-digit
/// code on THIS device's screen. The code is never sent over the
/// network by the server; the peer's user reads it here and types it
/// on their own device.
typedef PairingSessionCallback = void Function(PairingSession session);

class _Session {
  _Session({
    required this.id,
    required this.token,
    required this.offer,
    required this.identity,
    required this.uploadNonce,
    required this.expiresAt,
  }) : remaining = {for (final f in offer.files) f.name: f};

  final String id;
  final String token;
  final TransferOffer offer;

  /// Proven sender identity; uploads must sign as this identity.
  final VerifiedPeerIdentity identity;
  final String uploadNonce;

  /// Sliding expiry: pushed out by [touch] on validated upload activity.
  DateTime expiresAt;

  /// Manifest entries not yet uploaded, keyed by file name.
  final Map<String, TransferFileManifest> remaining;
  int receivedBytes = 0;

  /// Bytes counted across completed + in-flight uploads of this
  /// session (for the optional session byte cap). Rolled back when an
  /// upload fails so a retry is not double-counted.
  int countedBytes = 0;

  /// Uploads currently streaming; a session with active uploads is
  /// never pruned, however slow the sender is.
  int activeUploads = 0;

  void touch(Duration ttl) {
    final extended = DateTime.now().add(ttl);
    if (extended.isAfter(expiresAt)) expiresAt = extended;
  }
}

class LocalTransferServer {
  LocalTransferServer({
    required this.device,
    required this.downloadDirectory,
    required this.ownFingerprint,
    required IdentityVerifier verifier,
    TrustedPeerLookup? trustedPeers,
    this.securityContext,
    this.allowPlaintextForTests = false,
    this.onOfferRequest,
    this.clipboardHandler,
    this.pairingService,
    this.onPairingSession,
    PendingOfferGate? pendingGate,
    this.sessionTtl = const Duration(minutes: 10),
    this.offerApprovalTimeout = const Duration(seconds: 60),
    this.maxFilesPerOffer = 512,
    this.maxFileBytes = 64 * 1024 * 1024 * 1024, // 64 GiB safety cap
    this.maxSessionBytes,
    this.maxOfferBodyBytes = 1024 * 1024,
    this.progressInterval = const Duration(milliseconds: 120),
    this.sinkFlushEveryBytes = 4 * 1024 * 1024,
  })  : _verifier = verifier,
        _authenticator = PeerAuthenticator(
          ownFingerprint: ownFingerprint,
          verifier: verifier,
          trustedPeers: trustedPeers,
        ),
        _pendingGate = pendingGate ?? PendingOfferGate();

  /// This device's metadata; the bound port is injected into `/health`.
  final DeviceInfo device;

  /// Directory received files are written to (created on [start]).
  /// Mutable since v0.2.7 so the receive-folder setting applies
  /// without restarting the server; an upload already streaming
  /// keeps the target path it started with.
  Directory downloadDirectory;

  /// Point future received files at [directory] (created if needed).
  Future<void> updateDownloadDirectory(Directory directory) async {
    await directory.create(recursive: true);
    downloadDirectory = directory;
  }

  /// This device's certificate fingerprint (normalized SHA-256 hex).
  final String ownFingerprint;

  /// TLS context with this device's certificate + private key
  /// (platform layer). Required unless [allowPlaintextForTests].
  final SecurityContext? securityContext;

  /// TEST ONLY: serve plaintext HTTP on loopback. Production code
  /// must never set this; encryption is mandatory (keputusan Matt).
  final bool allowPlaintextForTests;

  final IdentityVerifier _verifier;
  final PeerAuthenticator _authenticator;
  final PendingOfferGate _pendingGate;

  final OfferApprovalCallback? onOfferRequest;

  /// Rio's `WS /clipboard` handler (from `shelf_web_socket`), if enabled.
  /// The server verifies the clipboard identity proof (signed nonce in
  /// `x-peer-*` headers, trusted devices only) before delegating, and
  /// passes the proven identity in the request context under
  /// [clipboardIdentityContextKey].
  final Handler? clipboardHandler;

  /// Request-context key carrying the proven [VerifiedPeerIdentity]
  /// for a clipboard WebSocket upgrade.
  static const String clipboardIdentityContextKey =
      'lanmesh.clipboardIdentity';

  /// Pairing service (Hana) enabling `POST /pairing/start|complete`.
  /// Null disables pairing endpoints (501).
  final PairingService? pairingService;

  /// Notified with the new session (incl. code to display) whenever a
  /// peer starts pairing with this device.
  final PairingSessionCallback? onPairingSession;

  final Duration sessionTtl;
  final Duration offerApprovalTimeout;
  final int maxFilesPerOffer;
  final int maxFileBytes;

  /// Optional cap on total bytes per session (all files, counted on
  /// actual received bytes). Null = bounded only per file. Set this
  /// if unknown-size (`size: -1`) offers must not fill the disk.
  final int? maxSessionBytes;
  final int maxOfferBodyBytes;

  /// Minimum spacing between transferring progress snapshots
  /// (Poin 4 spek Matt: 100-150 ms). fileDone/sessionDone/failed
  /// snapshots are always emitted.
  final Duration progressInterval;

  /// Await IOSink.flush() after this many received bytes so a slow
  /// disk applies backpressure instead of buffering unboundedly in
  /// RAM. Received bytes are streamed to the .part file, never held
  /// whole in memory.
  final int sinkFlushEveryBytes;

  HttpServer? _server;
  final Map<String, _Session> _sessionsByToken = {};

  /// Lower-cased target paths currently claimed by an in-flight upload
  /// (lower-case because Windows file systems are case-insensitive).
  /// Claimed synchronously before any `await` so parallel sessions
  /// cannot race onto the same target name.
  final Set<String> _reservedTargetPaths = {};
  final StreamController<TransferProgress> _progress =
      StreamController<TransferProgress>.broadcast();
  final Random _random = Random.secure();

  /// Receiving-side progress snapshots (throttled while transferring,
  /// always on file/session completion or failure).
  Stream<TransferProgress> get progress => _progress.stream;

  bool get isRunning => _server != null;

  /// Bound dynamic port; valid after [start].
  int get port => _server?.port ?? 0;

  Future<int> start() async {
    if (_server != null) return _server!.port;
    if (securityContext == null && !allowPlaintextForTests) {
      throw StateError(
          'LocalTransferServer requires a SecurityContext (TLS is '
          'mandatory); allowPlaintextForTests is for loopback tests '
          'only');
    }
    await downloadDirectory.create(recursive: true);
    final router = Router()
      ..get('/health', _health)
      ..post('/peer/handshake', _handshake)
      ..post('/pairing/start', _pairingStart)
      ..post('/pairing/complete', _pairingComplete)
      ..post('/transfer/offer', _offer)
      ..post('/transfer/upload', _upload)
      ..get('/clipboard', _clipboard)
      ..all('/<ignored|.*>',
          (Request _) => _json(404, {'error': 'not found'}));
    final handler = const Pipeline()
        .addMiddleware(_errorGuard())
        .addHandler(router.call);
    // Port 0 = OS picks a free dynamic port, per contract. With a
    // SecurityContext shelf_io binds HTTPS; clients pin the device
    // certificate fingerprint from pairing.
    _server = await shelf_io.serve(handler, InternetAddress.anyIPv4, 0,
        securityContext: securityContext);
    return _server!.port;
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    _sessionsByToken.clear();
  }

  // ---------------------------------------------------------------- routes

  Response _health(Request request) =>
      _json(200, device.copyWith(port: port).toJson());

  Future<Response> _clipboard(Request request) async {
    final handler = clipboardHandler;
    if (handler == null) {
      return _json(501, {'error': 'clipboard mesh not enabled'});
    }
    // Clipboard is trusted-only (keputusan Matt): the connecting peer
    // must prove its device key with a signed single-use nonce
    // (headers set by the integrating client after /peer/handshake).
    // Claims in headers alone prove nothing; verifyProof checks the
    // signature against the certificate and the trusted record.
    final identity = await _verifyHeaderProof(
      request,
      payloadFor: (nonce, senderFingerprint) => clipboardProofPayload(
        receiverFingerprint: ownFingerprint,
        nonceBase64: nonce,
        senderFingerprint: senderFingerprint,
      ),
    );
    if (identity == null || !identity.trusted) {
      return _json(403, {'error': 'clipboard requires a trusted device'});
    }
    return handler(request.change(
        context: {clipboardIdentityContextKey: identity}));
  }

  /// Shared identity-proof verification for header-carried proofs
  /// (clipboard upgrade). Returns null on any malformed/failed proof.
  Future<VerifiedPeerIdentity?> _verifyHeaderProof(
    Request request, {
    required List<int> Function(String nonce, String senderFingerprint)
        payloadFor,
  }) async {
    final headers = request.headers;
    final id = headers['x-peer-id'] ?? '';
    final name = headers['x-peer-name'] ?? '';
    final fingerprint = headers['x-peer-fingerprint'] ?? '';
    final certificate = headers['x-peer-certificate'] ?? '';
    final nonce = headers['x-peer-nonce'] ?? '';
    final signature = headers['x-peer-signature'] ?? '';
    if ([id, fingerprint, certificate, nonce, signature]
        .any((v) => v.isEmpty)) {
      return null;
    }
    final List<int> certificateDerBytes;
    final List<int> signatureBytes;
    try {
      certificateDerBytes = base64.decode(certificate);
      signatureBytes = base64.decode(signature);
    } on FormatException {
      return null;
    }
    final senderFingerprint = normalizeFingerprint(fingerprint) ?? fingerprint;
    return _authenticator.verifyProof(
      claimedId: id,
      claimedName: name,
      claimedFingerprint: fingerprint,
      certificateDerBytes: certificateDerBytes,
      nonceBase64: nonce,
      signature: signatureBytes,
      payloadFor: (n) => payloadFor(n, senderFingerprint),
    );
  }

  /// Parse + verify a JSON identity proof body (pairing endpoints).
  /// Returns (identity, decodedBody) or (null, errorResponse).
  Future<(VerifiedPeerIdentity?, Object?)> _verifyJsonProof(
    Request request, {
    required List<int> Function(
            String nonce, String senderFingerprint, Map<String, dynamic> body)
        payloadFor,
  }) async {
    final body = await _readBodyCapped(request, maxOfferBodyBytes);
    if (body == null) return (null, _json(413, {'error': 'body too large'}));
    final Map<String, dynamic> decoded;
    try {
      final raw = jsonDecode(body);
      if (raw is! Map<String, dynamic>) {
        return (null, _json(400, {'error': 'JSON object required'}));
      }
      decoded = raw;
    } on FormatException {
      return (null, _json(400, {'error': 'invalid JSON'}));
    }
    String field(String key) =>
        decoded[key] is String ? decoded[key] as String : '';
    final certificate = field('certificate');
    final signature = field('signature');
    if (field('fromId').isEmpty ||
        field('fromFingerprint').isEmpty ||
        certificate.isEmpty ||
        field('nonce').isEmpty ||
        signature.isEmpty) {
      return (null, _json(401, {'error': 'identity proof required'}));
    }
    final List<int> certificateDerBytes;
    final List<int> signatureBytes;
    try {
      certificateDerBytes = base64.decode(certificate);
      signatureBytes = base64.decode(signature);
    } on FormatException {
      return (null, _json(400, {'error': 'malformed identity proof'}));
    }
    final senderFingerprint =
        normalizeFingerprint(field('fromFingerprint')) ??
            field('fromFingerprint');
    final identity = await _authenticator.verifyProof(
      claimedId: field('fromId'),
      claimedName: field('fromName'),
      claimedFingerprint: field('fromFingerprint'),
      certificateDerBytes: certificateDerBytes,
      nonceBase64: field('nonce'),
      signature: signatureBytes,
      payloadFor: (nonce) => payloadFor(nonce, senderFingerprint, decoded),
    );
    if (identity == null) {
      return (null, _json(401, {'error': 'identity proof failed'}));
    }
    return (identity, decoded);
  }

  Future<Response> _pairingStart(Request request) async {
    final service = pairingService;
    if (service == null) {
      return _json(501, {'error': 'pairing not enabled'});
    }
    final (identity, extra) = await _verifyJsonProof(
      request,
      payloadFor: (nonce, senderFingerprint, _) => pairingProofPayload(
        action: 'start',
        receiverFingerprint: ownFingerprint,
        nonceBase64: nonce,
        senderFingerprint: senderFingerprint,
      ),
    );
    if (identity == null) return extra! as Response;
    if (identity.trusted) {
      return _json(200, {'alreadyTrusted': true});
    }
    // One active session: a different device cannot hijack/replace a
    // pairing the user is already looking at.
    final active = service.activeSession;
    if (active != null && active.fingerprint != identity.fingerprint) {
      return _json(429, {'error': 'another pairing is in progress'});
    }
    final PairingSession session;
    try {
      session = service.startPairing(
        deviceId: identity.id,
        deviceName: identity.name.isEmpty ? identity.id : identity.name,
        verifiedFingerprint: identity.fingerprint,
        verifiedCertificateDer: identity.certificateDerBytes,
      );
    } on FormatException catch (e) {
      return _json(400, {'error': 'pairing rejected: ${e.message}'});
    } on StateError catch (e) {
      // Cooldown per fingerprint setelah jatah tebak habis (Roxy).
      return _json(429, {'error': e.message});
    }
    onPairingSession?.call(session);
    // The code is deliberately NOT in this response: it is shown on
    // this device's screen only.
    return _json(200, {
      'alreadyTrusted': false,
      'expiresInSeconds': service.codeTtl.inSeconds,
    });
  }

  Future<Response> _pairingComplete(Request request) async {
    final service = pairingService;
    if (service == null) {
      return _json(501, {'error': 'pairing not enabled'});
    }
    final (identity, extra) = await _verifyJsonProof(
      request,
      payloadFor: (nonce, senderFingerprint, body) => pairingProofPayload(
        action: 'complete',
        receiverFingerprint: ownFingerprint,
        nonceBase64: nonce,
        senderFingerprint: senderFingerprint,
        code: body['code'] is String ? body['code'] as String : '',
      ),
    );
    if (identity == null) return extra! as Response;
    final body = extra! as Map<String, dynamic>;
    final code = body['code'] is String ? body['code'] as String : '';
    // The completing device must be the one the session was started
    // for; completePairing alone only checks the code.
    final active = service.activeSession;
    if (active == null || active.fingerprint != identity.fingerprint) {
      return _json(403, {'error': 'no pairing session for this device'});
    }
    final result = await service.completePairing(code);
    return switch (result) {
      PairingResult.success => _json(200, {'paired': true}),
      PairingResult.wrongCode => _json(403, {
          'paired': false,
          'error': 'wrong code',
          'attemptsLeft': service.attemptsLeft,
        }),
      PairingResult.tooManyAttempts =>
        _json(403, {'paired': false, 'error': 'too many attempts'}),
      PairingResult.expired =>
        _json(403, {'paired': false, 'error': 'code expired'}),
      PairingResult.noActiveSession =>
        _json(403, {'paired': false, 'error': 'no active session'}),
    };
  }

  Future<Response> _handshake(Request request) async {
    final String fingerprint;
    try {
      final body = await _readBodyCapped(request, maxOfferBodyBytes);
      if (body == null) return _json(413, {'error': 'handshake too large'});
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic> ||
          decoded['fromFingerprint'] is! String) {
        return _json(400, {'error': 'fromFingerprint is required'});
      }
      fingerprint = decoded['fromFingerprint'] as String;
    } on FormatException {
      return _json(400, {'error': 'invalid JSON'});
    }
    final nonce = _authenticator.issueChallenge(fingerprint);
    if (nonce == null) {
      return _json(429, {'error': 'too many outstanding handshakes'});
    }
    return _json(200, {
      'nonce': nonce,
      'serverFingerprint': ownFingerprint,
      'expiresInSeconds': _authenticator.challengeTtl.inSeconds,
    });
  }

  Future<Response> _offer(Request request) async {
    final TransferOffer offer;
    try {
      final body = await _readBodyCapped(request, maxOfferBodyBytes);
      if (body == null) return _json(413, {'error': 'offer too large'});
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        return _json(400, {'error': 'manifest must be a JSON object'});
      }
      offer = TransferOffer.fromJson(decoded);
    } on FormatException {
      // Covers invalid UTF-8, invalid JSON, and every strict-parsing
      // rejection in the models: a broken manifest is the client's
      // fault (400), never a server error (500).
      return _json(400, {'error': 'invalid JSON manifest'});
    }

    final problem = _validateOffer(offer);
    if (problem != null) {
      return _json(
          400, TransferOfferResult(accepted: false, reason: problem).toJson());
    }

    if (maxSessionBytes != null &&
        offer.knownTotalBytes > maxSessionBytes!) {
      return _json(
          413,
          const TransferOfferResult(
                  accepted: false, reason: 'offer exceeds session byte cap')
              .toJson());
    }

    // Identity proof first: no proof, no pop-up, no session. The
    // claimed id/name/IP and any discovery broadcast prove nothing.
    if (!offer.hasIdentityProof) {
      return _json(
          401,
          const TransferOfferResult(
                  accepted: false, reason: 'identity proof required')
              .toJson());
    }
    final List<int> certificateDerBytes;
    final List<int> signature;
    try {
      certificateDerBytes = base64.decode(offer.certificateBase64);
      signature = base64.decode(offer.signatureBase64);
    } on FormatException {
      return _json(400, {'error': 'malformed identity proof encoding'});
    }
    final senderFingerprint =
        normalizeFingerprint(offer.fromFingerprint) ?? offer.fromFingerprint;
    final identity = await _authenticator.verifyProof(
      claimedId: offer.fromId,
      claimedName: offer.fromName,
      claimedFingerprint: offer.fromFingerprint,
      certificateDerBytes: certificateDerBytes,
      nonceBase64: offer.nonceBase64,
      signature: signature,
      payloadFor: (nonce) => offerProofPayload(
        receiverFingerprint: ownFingerprint,
        nonceBase64: nonce,
        senderFingerprint: senderFingerprint,
        manifestHashHex: offer.manifestHashHex,
      ),
    );
    if (identity == null) {
      return _json(
          401,
          const TransferOfferResult(
                  accepted: false, reason: 'identity proof failed')
              .toJson());
    }

    if (!identity.trusted) {
      // Foreign device: manual pop-up, max 1 pending per fingerprint
      // plus cooldown after rejection/timeout.
      final gate = _pendingGate.tryAcquire(identity.fingerprint);
      if (!gate.allowed) {
        return _json(429, {
          'accepted': false,
          'reason': switch (gate.decision) {
            PendingGateDecision.alreadyPending =>
              'an offer from this device is already waiting for approval',
            PendingGateDecision.coolingDown =>
              'offer recently rejected; try again later',
            PendingGateDecision.tooManyPending =>
              'too many offers waiting for approval',
            PendingGateDecision.allowed => 'unreachable',
          },
          if (gate.retryAfter != null)
            'retryAfterSeconds': gate.retryAfter!.inSeconds,
        });
      }
      var accepted = false;
      try {
        final approve = onOfferRequest;
        if (approve != null) {
          try {
            accepted = await approve(offer).timeout(offerApprovalTimeout);
          } on TimeoutException {
            accepted = false;
          }
        }
      } finally {
        _pendingGate.complete(identity.fingerprint, accepted: accepted);
      }
      if (!accepted) {
        return _json(
            403,
            const TransferOfferResult(
                    accepted: false,
                    reason: 'rejected by receiver (foreign device)')
                .toJson());
      }
    }

    _pruneSessions();
    final session = _Session(
      id: _randomId(),
      token: _randomToken(),
      offer: offer,
      identity: identity,
      uploadNonce: _randomToken(),
      expiresAt: DateTime.now().add(sessionTtl),
    );
    _sessionsByToken[session.token] = session;
    return _json(
        200,
        TransferOfferResult(
          accepted: true,
          sessionId: session.id,
          sessionToken: session.token,
          uploadNonce: session.uploadNonce,
        ).toJson());
  }

  Future<Response> _upload(Request request) async {
    final token = request.headers['x-session-token'] ?? '';
    final rawName = request.headers['x-file-name'] ?? '';
    final session = _lookupSession(token);
    if (session == null) {
      await _drainBounded(request);
      return _json(401, {'error': 'invalid or expired session token'});
    }

    final String fileName;
    try {
      fileName = sanitizeFileName(Uri.decodeComponent(rawName));
    } on FormatException {
      await _drainBounded(request);
      return _json(400, {'error': 'invalid X-File-Name header'});
    }
    // Upload must be signed by the identity that proved itself at
    // offer time; a leaked session token alone is not enough.
    final peerFingerprint =
        normalizeFingerprint(request.headers['x-peer-fingerprint'] ?? '');
    final signatureHeader = request.headers['x-peer-signature'] ?? '';
    var signatureOk = false;
    if (peerFingerprint == session.identity.fingerprint &&
        signatureHeader.isNotEmpty) {
      try {
        signatureOk = await _verifier.verify(
          certificateDerBytes: session.identity.certificateDerBytes,
          payload: uploadProofPayload(
            sessionId: session.id,
            uploadNonceBase64: session.uploadNonce,
            senderFingerprint: session.identity.fingerprint,
            fileName: fileName,
          ),
          signature: base64.decode(signatureHeader),
        );
      } on FormatException {
        signatureOk = false;
      }
    }
    if (!signatureOk) {
      await _drainBounded(request);
      return _json(401, {'error': 'upload identity signature failed'});
    }

    final manifest = session.remaining[fileName];
    if (manifest == null) {
      await _drainBounded(request);
      return _json(409,
          {'error': 'file not in session manifest or already uploaded'});
    }

    // Validate BEFORE claiming the manifest slot: a bad request must not
    // burn the slot, so the client can fix the header and retry.
    final declaredLength = request.contentLength;
    if (manifest.size >= 0 &&
        declaredLength != null &&
        declaredLength != manifest.size) {
      await _drainBounded(request);
      return _json(400, {
        'error':
            'Content-Length $declaredLength != manifest size ${manifest.size}'
      });
    }

    // Claim the slot. There is no `await` between the lookup above and
    // this removal, and Dart handlers run on one isolate, so a parallel
    // request for the same file cannot slip in between (it gets 409).
    session.remaining.remove(fileName);
    session.activeUploads++;
    session.touch(sessionTtl); // sliding TTL: validated activity counts
    final fileIndex =
        session.offer.files.indexWhere((f) => f.name == fileName);
    final meter = ThroughputMeter();
    var fileBytes = 0;
    _ReservedTarget? reserved;
    try {
      reserved = await _reserveTarget(fileName);
      final sink = reserved.partFile.openWrite();
      var sinceSinkFlush = 0;
      final progressWatch = Stopwatch()..start();
      int? lastProgressMs;
      final body = StreamIterator(request.read());
      try {
        while (await body.moveNext()) {
          final chunk = body.current;
          // Count actual bytes before writing: a sender that streams
          // more than the manifest declared (chunked encoding has no
          // Content-Length to pre-check) is aborted mid-stream, the
          // overshoot chunk is never written, and the .part file is
          // deleted by the failure path below.
          if (fileBytes + chunk.length > maxFileBytes ||
              (manifest.size >= 0 &&
                  fileBytes + chunk.length > manifest.size) ||
              (maxSessionBytes != null &&
                  session.countedBytes + chunk.length > maxSessionBytes!)) {
            throw const _UploadAborted(
                'upload exceeds declared/maximum size');
          }
          fileBytes += chunk.length;
          session.countedBytes += chunk.length;
          sink.add(chunk);
          sinceSinkFlush += chunk.length;
          if (sinceSinkFlush >= sinkFlushEveryBytes) {
            await sink.flush();
            sinceSinkFlush = 0;
          }
          // Keep the session alive while bytes are flowing, however
          // long a single huge file takes.
          if (session.expiresAt
              .isBefore(DateTime.now().add(sessionTtl ~/ 2))) {
            session.touch(sessionTtl);
          }
          final nowMs = progressWatch.elapsedMilliseconds;
          if (lastProgressMs == null ||
              nowMs - lastProgressMs >= progressInterval.inMilliseconds ||
              fileBytes == manifest.size) {
            lastProgressMs = nowMs;
            _emit(session, TransferPhase.transferring, fileName, fileIndex,
                fileBytes, manifest.size, meter);
          }
        }
        await body.cancel();
        await sink.flush();
        await sink.close();
      } catch (e) {
        try {
          await sink.close();
        } catch (_) {
          // Sink already broken; the .part cleanup below is what matters.
        }
        if (e is _UploadAborted) {
          // Drain the rest of the body (bounded) before answering
          // 413. Abandoning the request stream mid-upload makes the
          // HTTP layer reset the socket while the client is still
          // writing, so it sees 'connection closed before full header
          // was received' instead of the 413 it needs to stop/retry.
          await _drainIterator(body);
        } else {
          await body.cancel();
        }
        rethrow;
      }

      if (manifest.size >= 0 && fileBytes != manifest.size) {
        throw _UploadSizeMismatch(
            'received $fileBytes bytes, manifest says ${manifest.size}');
      }

      await reserved.partFile.rename(reserved.target.path);
    } catch (e) {
      // Any failure before the rename restores the manifest slot so the
      // client can retry this file within the (sliding) session TTL,
      // and rolls back the session byte count for the failed file.
      session.countedBytes -= fileBytes;
      session.remaining[fileName] = manifest;
      final partFile = reserved?.partFile;
      if (partFile != null && await partFile.exists()) {
        await partFile.delete();
      }
      _emit(session, TransferPhase.failed, fileName, fileIndex, fileBytes,
          manifest.size, meter,
          error: e);
      final status = e is _UploadAborted
          ? 413
          : e is _UploadSizeMismatch
              ? 400
              : 500;
      return _json(status, {'error': 'upload failed: $e'});
    } finally {
      session.activeUploads--;
      if (reserved != null) {
        _reservedTargetPaths.remove(reserved.reservationKey);
      }
    }

    final target = reserved.target;
    session.receivedBytes += fileBytes;
    session.touch(sessionTtl);
    _emit(session, TransferPhase.fileDone, fileName, fileIndex, fileBytes,
        manifest.size, meter,
        savedPath: target.path);
    if (session.remaining.isEmpty && session.activeUploads == 0) {
      _sessionsByToken.remove(session.token);
      _emit(session, TransferPhase.sessionDone, fileName, fileIndex,
          fileBytes, manifest.size, meter,
          savedPath: target.path);
    }
    return _json(200, {
      'ok': true,
      'name': fileName,
      'bytes': fileBytes,
      'savedAs': target.uri.pathSegments.last,
    });
  }

  // --------------------------------------------------------------- helpers

  String? _validateOffer(TransferOffer offer) {
    if (offer.fromId.isEmpty) return 'fromId is required';
    if (offer.files.isEmpty) return 'manifest has no files';
    if (offer.files.length > maxFilesPerOffer) {
      return 'too many files (max $maxFilesPerOffer)';
    }
    final seen = <String>{};
    for (final file in offer.files) {
      final String clean;
      try {
        clean = sanitizeFileName(file.name);
      } on FormatException catch (e) {
        return 'invalid file name "${file.name}": ${e.message}';
      }
      if (clean != file.name) {
        return 'file name must be a bare name: "${file.name}"';
      }
      // Case-insensitive: "A.txt" and "a.txt" are the same file on
      // Windows, so they must not both enter one manifest.
      if (!seen.add(file.name.toLowerCase())) {
        return 'duplicate file name "${file.name}"';
      }
      if (file.size < -1) {
        return '"${file.name}" has invalid size ${file.size} '
            '(only -1 may mean unknown length)';
      }
      if (file.size > maxFileBytes) {
        return '"${file.name}" exceeds max file size';
      }
    }
    return null;
  }

  /// Validates [name] as a safe bare file name or throws
  /// [FormatException]. Exposed for unit tests and client-side reuse.
  ///
  /// The rules are the intersection of POSIX and Windows, because the
  /// receiver may be Windows even when the sender is not:
  /// - no directory traversal (`../`), separators (`/`, `\`), or names
  ///   that are empty / dot-only;
  /// - no Windows-forbidden characters `< > : " | ? *` (`:` also blocks
  ///   NTFS alternate data streams like `file.txt:evil`) and no control
  ///   characters (0x00-0x1F, 0x7F);
  /// - no reserved Windows device names (`CON`, `PRN`, `AUX`, `NUL`,
  ///   `COM1`-`COM9`, `LPT1`-`LPT9`, `CONIN$`, `CONOUT$`), with or
  ///   without an extension, in any case;
  /// - no trailing dot or space (Windows silently strips them, which
  ///   would make the saved name differ from the manifest name);
  /// - at most 255 bytes in UTF-8 (the per-component limit on both
  ///   NTFS and ext4). Names of 251-255 bytes pass here; the stored
  ///   name is capped by [capStoredFileName] so `<stored>.part` fits.
  static String sanitizeFileName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == '.' || trimmed == '..') {
      throw FormatException('unsafe file name', name);
    }
    if (trimmed.endsWith('.') || trimmed.endsWith(' ')) {
      throw FormatException(
          'file name must not end with a dot or space', name);
    }
    const forbidden = '<>:"/\\|?*';
    for (final unit in trimmed.codeUnits) {
      if (unit < 0x20 ||
          unit == 0x7F ||
          forbidden.contains(String.fromCharCode(unit))) {
        throw FormatException(
            'file name contains a forbidden character', name);
      }
    }
    final stem = trimmed.split('.').first.toUpperCase();
    if (_reservedDeviceNames.contains(stem)) {
      throw FormatException(
          'file name is a reserved Windows device name', name);
    }
    if (utf8.encode(trimmed).length > 255) {
      throw FormatException('file name exceeds 255 bytes', name);
    }
    return trimmed;
  }

  static const _reservedDeviceNames = {
    'CON', 'PRN', 'AUX', 'NUL', 'CONIN\$', 'CONOUT\$',
    'COM1', 'COM2', 'COM3', 'COM4', 'COM5',
    'COM6', 'COM7', 'COM8', 'COM9',
    'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5',
    'LPT6', 'LPT7', 'LPT8', 'LPT9',
  };

  /// Suffix of the in-progress file; its bytes count against the limit.
  static const partSuffix = '.part';

  /// Per-component byte limit on NTFS and ext4.
  static const maxNameBytes = 255;

  /// The on-disk name for [fileName] (already passed through
  /// [sanitizeFileName]), capped so `'$result$partSuffix'` is at most
  /// [maxNameBytes] bytes in UTF-8 — including the collision suffix
  /// when [counter] > 0 (`name (1).ext`, `name (10).ext`, ...).
  ///
  /// Only the stem is truncated, on a whole-rune boundary so a
  /// multibyte character is never split, and the extension is kept
  /// whole. The one exception is a pathological extension that alone
  /// leaves no room for a stem: then the extension is truncated the
  /// same way, because no name could both keep it whole and fit.
  /// Truncation never leaves a trailing dot/space (Windows would strip
  /// it and change the name) or a reserved device name.
  ///
  /// Two distinct long names that differ only past the truncation
  /// point cap to the same stored name; [_reserveTarget]'s collision
  /// counter then separates them (` (1)`, ` (2)`, ...), each candidate
  /// re-capped so its `.part` form still fits.
  static String capStoredFileName(String fileName, {int counter = 0}) {
    final dot = fileName.lastIndexOf('.');
    var stem = dot > 0 ? fileName.substring(0, dot) : fileName;
    var ext = dot > 0 ? fileName.substring(dot) : '';
    final suffix = counter == 0 ? '' : ' ($counter)';
    final budget = maxNameBytes - partSuffix.length;
    var stemBudget = budget - _utf8Length(suffix) - _utf8Length(ext);
    if (stemBudget < 1) {
      // Extension alone busts the budget: keep one stem byte and
      // truncate the extension instead of failing the upload.
      ext = _truncateToUtf8Bytes(ext, budget - _utf8Length(suffix) - 1);
      stemBudget = 1;
    }
    stem = _truncateToUtf8Bytes(stem, stemBudget);
    // A cut can land right after a dot or space; Windows strips those,
    // which would silently rename the file. Drop them here instead.
    while (stem.endsWith('.') || stem.endsWith(' ')) {
      stem = stem.substring(0, stem.length - 1);
    }
    if (stem.isEmpty) stem = _truncateToUtf8Bytes('file', stemBudget);
    if (_reservedDeviceNames.contains(stem.split('.').first.toUpperCase())) {
      // Truncation produced e.g. `CON.txt` from a longer stem.
      stem = '${_truncateToUtf8Bytes(stem, stemBudget - 1)}_';
    }
    return '$stem$suffix$ext';
  }

  static int _utf8Length(String s) => utf8.encode(s).length;

  /// Longest prefix of [s] whose UTF-8 encoding is at most [maxBytes],
  /// cut between runes so no multibyte character is split.
  static String _truncateToUtf8Bytes(String s, int maxBytes) {
    if (maxBytes <= 0) return '';
    if (_utf8Length(s) <= maxBytes) return s;
    final out = StringBuffer();
    var used = 0;
    for (final rune in s.runes) {
      final ch = String.fromCharCode(rune);
      final len = _utf8Length(ch);
      if (used + len > maxBytes) break;
      out.write(ch);
      used += len;
    }
    return out.toString();
  }

  /// Atomically (within this process) reserves a collision-free target
  /// for [fileName] and creates its `<target>.part` file exclusively.
  ///
  /// The reservation key is added to [_reservedTargetPaths]
  /// synchronously, before the first `await`, so two parallel sessions
  /// uploading the same name can never pick the same target: the second
  /// one sees the reservation and moves on to `name (1).ext`. The
  /// caller must release the reservation key when the upload finishes
  /// or fails.
  Future<_ReservedTarget> _reserveTarget(String fileName) async {
    var counter = 0;
    while (true) {
      // Every candidate (plain or `name (n).ext`) is capped so its
      // `.part` form fits 255 bytes; a 251-255-byte name therefore
      // uploads fine instead of 500-ing on `.part` creation forever.
      final candidateName =
          capStoredFileName(fileName, counter: counter);
      counter++;
      final candidate = File('${downloadDirectory.path}/$candidateName');
      final key = candidate.path.toLowerCase();
      if (!_reservedTargetPaths.add(key)) continue; // claimed in-flight
      final partFile = File('${candidate.path}$partSuffix');
      try {
        if (await candidate.exists()) {
          _reservedTargetPaths.remove(key);
          continue; // already on disk: never overwrite
        }
        // Exclusive create: a stale or foreign `.part` is never
        // truncated; that name is skipped instead.
        await partFile.create(exclusive: true);
        return _ReservedTarget(
            target: candidate, partFile: partFile, reservationKey: key);
      } on FileSystemException {
        _reservedTargetPaths.remove(key);
        if (await partFile.exists()) continue;
        rethrow; // e.g. permission error: not a collision, surface it
      } catch (_) {
        _reservedTargetPaths.remove(key);
        rethrow;
      }
    }
  }

  _Session? _lookupSession(String token) {
    _pruneSessions();
    for (final session in _sessionsByToken.values) {
      if (constantTimeEquals(session.token, token)) return session;
    }
    return null;
  }

  void _pruneSessions() {
    final now = DateTime.now();
    // Sliding TTL: expiresAt moves with validated activity, and a
    // session with an upload still streaming is never pruned.
    _sessionsByToken.removeWhere(
        (_, s) => s.activeUploads == 0 && now.isAfter(s.expiresAt));
  }

  String _randomToken() =>
      base64Url.encode(List<int>.generate(32, (_) => _random.nextInt(256)));

  String _randomId() =>
      base64Url.encode(List<int>.generate(16, (_) => _random.nextInt(256)));

  /// Discard up to [maxDrainBytes] of an unread request body so the
  /// error response reaches the client instead of a socket reset.
  /// Bounded in bytes and time: an abusive sender streaming forever
  /// just gets its connection closed after the bound, as before.
  static const int maxDrainBytes = 16 * 1024 * 1024;

  Future<void> _drainBounded(Request request) =>
      _drainIterator(StreamIterator(request.read()));

  Future<void> _drainIterator(StreamIterator<List<int>> body) async {
    var drained = 0;
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    try {
      while (drained <= maxDrainBytes && DateTime.now().isBefore(deadline)) {
        final hasNext = await body
            .moveNext()
            .timeout(const Duration(seconds: 5), onTimeout: () => false);
        if (!hasNext) break;
        drained += body.current.length;
      }
    } catch (_) {
      // Client vanished mid-drain; the response simply goes nowhere.
    } finally {
      await body.cancel();
    }
  }

  Future<String?> _readBodyCapped(Request request, int cap) async {
    final chunks = <int>[];
    await for (final chunk in request.read()) {
      chunks.addAll(chunk);
      if (chunks.length > cap) return null;
    }
    return utf8.decode(chunks);
  }

  void _emit(
    _Session session,
    TransferPhase phase,
    String fileName,
    int fileIndex,
    int fileBytes,
    int fileTotal,
    ThroughputMeter meter, {
    String? savedPath,
    Object? error,
  }) {
    if (_progress.isClosed) return;
    final overall = session.receivedBytes +
        (phase == TransferPhase.fileDone ||
                phase == TransferPhase.sessionDone
            ? 0
            : fileBytes);
    _progress.add(TransferProgress(
      direction: TransferDirection.receiving,
      phase: phase,
      sessionId: session.id,
      fileName: fileName,
      fileIndex: fileIndex,
      fileCount: session.offer.files.length,
      fileBytes: fileBytes,
      fileTotalBytes: fileTotal,
      overallBytes: overall,
      overallTotalBytes: session.offer.knownTotalBytes,
      bytesPerSecond: meter.sample(overall),
      savedPath: savedPath,
      error: error,
    ));
  }

  Middleware _errorGuard() => (Handler inner) => (Request request) async {
        try {
          return await inner(request);
        } catch (e) {
          return _json(500, {'error': 'internal error: $e'});
        }
      };

  static Response _json(int status, Object body) => Response(
        status,
        body: jsonEncode(body),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
}

class _UploadAborted implements Exception {
  const _UploadAborted(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A target path claimed by one in-flight upload (see `_reserveTarget`).
class _ReservedTarget {
  const _ReservedTarget({
    required this.target,
    required this.partFile,
    required this.reservationKey,
  });

  final File target;
  final File partFile;
  final String reservationKey;
}

class _UploadSizeMismatch implements Exception {
  const _UploadSizeMismatch(this.message);
  final String message;
  @override
  String toString() => message;
}
