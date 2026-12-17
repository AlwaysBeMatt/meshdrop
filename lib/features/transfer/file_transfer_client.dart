/// Sending side of LAN file transfer: offer + streaming upload.
///
/// Placement in the app: `lib/features/transfer/file_transfer_client.dart`.
/// Uses `dart:io` [HttpClient] directly (no extra dependency) so chunk
/// flow, backpressure and cancellation stay explicit: files are read via
/// [File.openRead] and written chunk-by-chunk with periodic `flush()`,
/// never loaded into RAM — multi-GB files stream at constant memory.
///
/// Flow per ARCHITECTURE.md + v0.1.2 handshake (keputusan Matt):
/// 0. TLS with certificate pinning: the receiver certificate SHA-256
///    fingerprint must match the pin learned at pairing. First contact
///    with an unpinned device requires an explicit user confirmation
///    callback showing the fingerprint; there is no silent trust and
///    no plaintext fallback.
/// 1. `POST /peer/handshake` for a single-use nonce, then
///    `POST /transfer/offer` with the manifest plus an identity
///    signature binding receiver fingerprint + nonce + manifest hash.
///    The receiver may prompt its user, so this call gets a generous
///    timeout. No file data is sent before the proof is accepted.
/// 2. For each file, `POST /transfer/upload` with `X-Session-Token`,
///    `X-File-Name` (URI-component-encoded so Unicode names survive
///    HTTP headers), `X-Peer-Fingerprint`/`X-Peer-Signature`, and the
///    raw bytes as the body.
/// Progress (bytes, %, MB/s, ETA) is emitted on the returned stream.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'transfer_models.dart';
import 'transfer_security.dart';

/// A file (or file-like stream) to send.
sealed class TransferSource {
  const TransferSource();

  String get name;
  String get mime;

  /// Exact byte length, or `-1` when unknown (streamed zip of a folder).
  Future<int> get size;

  Stream<List<int>> openRead();
}

/// A regular file on disk.
class FileTransferSource extends TransferSource {
  FileTransferSource(this.file, {String? mime})
      : _mime = mime ?? guessMimeType(file.path);

  final File file;
  final String _mime;

  @override
  String get name => file.uri.pathSegments.last;

  @override
  String get mime => _mime;

  @override
  Future<int> get size => file.length();

  @override
  Stream<List<int>> openRead() => file.openRead();
}

/// An arbitrary byte stream, e.g. a folder zipped on-the-fly by the
/// platform layer. [sizeBytes] may be null when the length is not known
/// before streaming; the manifest then carries `-1` and the receiver
/// enforces its own cap. [openStream] is a factory so a failed upload can
/// be retried from the start.
class StreamTransferSource extends TransferSource {
  const StreamTransferSource({
    required this.name,
    required this.openStream,
    this.mime = 'application/zip',
    this.sizeBytes,
  });

  @override
  final String name;

  @override
  final String mime;

  final Stream<List<int>> Function() openStream;
  final int? sizeBytes;

  @override
  Future<int> get size async => sizeBytes ?? -1;

  @override
  Stream<List<int>> openRead() => openStream();
}

/// Cooperative cancellation for [FileTransferClient.send].
class TransferCancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class TransferException implements Exception {
  const TransferException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() =>
      'TransferException${statusCode != null ? ' ($statusCode)' : ''}: $message';
}

/// First-contact decision for an unpinned receiver certificate.
/// Receives the certificate SHA-256 fingerprint (normalized hex) and
/// must return true only after the user explicitly confirmed it
/// (pairing code / out-of-band comparison). Never return true
/// unconditionally: that would disable pinning.
typedef UnpinnedCertificateCallback = bool Function(
    String certFingerprintHex, X509Certificate certificate);

class FileTransferClient {
  FileTransferClient({
    required this.selfId,
    required this.selfName,
    required this.signer,
    this.allowPlaintextForTests = false,
    this.offerTimeout = const Duration(seconds: 90),
    this.connectTimeout = const Duration(seconds: 10),
    this.flushEveryBytes = 4 * 1024 * 1024,
    this.chunkSizeBytes = 1024 * 1024,
    this.progressInterval = const Duration(milliseconds: 120),
  });

  /// This device's peer id / display name, sent in the offer manifest.
  final String selfId;
  final String selfName;

  /// Device-certificate signer (platform identity service, Aoi).
  final IdentitySigner signer;

  /// TEST ONLY: plaintext HTTP on loopback, no pinning. Production
  /// code must never set this; encryption is mandatory.
  final bool allowPlaintextForTests;

  /// Receiver may show an accept prompt, so allow time for a human.
  final Duration offerTimeout;
  final Duration connectTimeout;

  /// Await `flush()` after this many buffered bytes (backpressure).
  final int flushEveryBytes;

  /// Upload chunk size (Poin 4 spek Matt: 1-4 MB). The source stream
  /// (File.openRead defaults to ~64 KB chunks) is re-chunked to this
  /// size so request.add/flush/progress run per MiB, not per 64 KB.
  final int chunkSizeBytes;

  /// Minimum spacing between transferring progress snapshots
  /// (Poin 4: 100-150 ms) so UI notifyListeners/setState cannot
  /// throttle the transfer. The final snapshot of a file and the
  /// fileDone/sessionDone snapshots are always emitted.
  final Duration progressInterval;

  HttpClient _newClient({
    String? expectedTlsFingerprint,
    UnpinnedCertificateCallback? onUnpinnedServerCertificate,
  }) {
    if (allowPlaintextForTests) {
      return HttpClient()..connectionTimeout = connectTimeout;
    }
    if (expectedTlsFingerprint == null &&
        onUnpinnedServerCertificate == null) {
      throw const TransferException(
          'refusing to connect without a pinned certificate '
          'fingerprint or an explicit first-contact confirmation');
    }
    // No trusted roots: every (self-signed) device certificate goes
    // through the pin check below instead of CA validation.
    final client = HttpClient(
        context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = connectTimeout;
    client.badCertificateCallback = (cert, host, port) {
      if (expectedTlsFingerprint != null) {
        return isPinnedCertificate(cert.der, expectedTlsFingerprint);
      }
      return onUnpinnedServerCertificate!(sha256Hex(cert.der), cert);
    };
    return client;
  }

  Uri _uri(String host, int port, String path) => Uri(
        scheme: allowPlaintextForTests ? 'http' : 'https',
        host: host,
        port: port,
        path: path,
      );

  /// `GET /health` of a peer; returns its [DeviceInfo]. Pinned like
  /// every other call: discovery data is a hint, not trust.
  Future<DeviceInfo> fetchHealth(
    String host,
    int port, {
    String? expectedTlsFingerprint,
    UnpinnedCertificateCallback? onUnpinnedServerCertificate,
  }) async {
    final client = _newClient(
      expectedTlsFingerprint: expectedTlsFingerprint,
      onUnpinnedServerCertificate: onUnpinnedServerCertificate,
    );
    try {
      final request =
          await client.getUrl(_uri(host, port, '/health'));
      final response = await request.close().timeout(connectTimeout);
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw TransferException('health check failed: $body',
            statusCode: response.statusCode);
      }
      return DeviceInfo.fromJson(jsonDecode(body) as Map<String, dynamic>);
    } finally {
      client.close(force: true);
    }
  }

  /// Offers [sources] to the peer at [host]:[port] and, if accepted,
  /// streams them one by one. Emits progress snapshots; completes after
  /// the last file, or errors with [TransferException] (rejection,
  /// network failure, cancellation).
  Stream<TransferProgress> send({
    required String host,
    required int port,
    required List<TransferSource> sources,
    String? expectedTlsFingerprint,
    UnpinnedCertificateCallback? onUnpinnedServerCertificate,
    String? expectedReceiverFingerprint,
    TransferCancelToken? cancelToken,
  }) async* {
    if (sources.isEmpty) {
      throw const TransferException('nothing to send');
    }
    // v0.2.8 speed: ONE HttpClient for the whole session
    // (handshake + offer + every upload) so the pinned TLS
    // connection is reused via HTTP keep-alive instead of paying
    // a TCP + TLS handshake (and certificate pin check) per file.
    // All helpers below fully read their response bodies, which is
    // what makes the pooled connection reusable. The client is
    // scoped to this send() call and this peer's pin, and is
    // force-closed when the session ends, errors, or is cancelled,
    // so no connection outlives the session it was pinned for.
    final client = _newClient(
      expectedTlsFingerprint: expectedTlsFingerprint,
      onUnpinnedServerCertificate: onUnpinnedServerCertificate,
    );
    try {
      yield* _sendSession(
        client: client,
        host: host,
        port: port,
        sources: sources,
        expectedTlsFingerprint: expectedTlsFingerprint,
        onUnpinnedServerCertificate: onUnpinnedServerCertificate,
        expectedReceiverFingerprint: expectedReceiverFingerprint,
        cancelToken: cancelToken,
      );
    } finally {
      client.close(force: true);
    }
  }

  Stream<TransferProgress> _sendSession({
    required HttpClient client,
    required String host,
    required int port,
    required List<TransferSource> sources,
    String? expectedTlsFingerprint,
    UnpinnedCertificateCallback? onUnpinnedServerCertificate,
    String? expectedReceiverFingerprint,
    TransferCancelToken? cancelToken,
  }) async* {
    if (sources.isEmpty) {
      throw const TransferException('nothing to send');
    }
    // Fail closed BEFORE the first progress event: a send that can
    // never dial (no pin, no first-contact callback) must surface as
    // an error, not as an 'offering' snapshot followed by an error.
    // _newClient already enforced this for the session client;
    // re-checked here as defense in depth.
    if (!allowPlaintextForTests &&
        expectedTlsFingerprint == null &&
        onUnpinnedServerCertificate == null) {
      throw const TransferException(
          'refusing to connect without a pinned certificate '
          'fingerprint or an explicit first-contact confirmation');
    }
    final sizes = <int>[for (final s in sources) await s.size];
    final manifest = TransferOffer(
      fromId: selfId,
      fromName: selfName,
      files: [
        for (var i = 0; i < sources.length; i++)
          TransferFileManifest(
              name: sources[i].name, size: sizes[i], mime: sources[i].mime),
      ],
    );
    final knownTotal = manifest.knownTotalBytes;
    final meter = ThroughputMeter();
    var overallSent = 0;
    var lastFileSent = 0;

    TransferProgress snapshot(
      TransferPhase phase,
      int index,
      int fileBytes, {
      String sessionId = '',
      Object? error,
      int? overallOverride,
    }) =>
        TransferProgress(
          direction: TransferDirection.sending,
          phase: phase,
          sessionId: sessionId,
          fileName: sources[index].name,
          fileIndex: index,
          fileCount: sources.length,
          fileBytes: fileBytes,
          fileTotalBytes: sizes[index],
          overallBytes: overallOverride ?? overallSent + fileBytes,
          overallTotalBytes: knownTotal,
          bytesPerSecond:
              meter.sample(overallOverride ?? overallSent + fileBytes),
          error: error,
        );

    // No progress yet: handshake + offer first, so a rejection
    // (untrusted, 429 pending/cooldown, byte cap, identity mismatch)
    // is an error-first stream instead of a misleading 'offering'
    // snapshot for a transfer the receiver never accepted.
    // Handshake before any file data: single-use nonce from the
    // receiver, signature binding receiver + nonce + manifest hash.
    final handshake = await _postHandshake(
      client,
      host,
      port,
    );
    final receiverFingerprint =
        normalizeFingerprint(handshake.serverFingerprint);
    if (receiverFingerprint == null) {
      throw const TransferException(
          'receiver returned a malformed identity fingerprint');
    }
    if (expectedReceiverFingerprint != null &&
        normalizeFingerprint(expectedReceiverFingerprint) !=
            receiverFingerprint) {
      throw const TransferException(
          'receiver identity fingerprint does not match the paired '
          'device; refusing to send');
    }
    final signature = await signer.sign(offerProofPayload(
      receiverFingerprint: receiverFingerprint,
      nonceBase64: handshake.nonce,
      senderFingerprint: signer.fingerprint,
      manifestHashHex: manifest.manifestHashHex,
    ));
    final offer = TransferOffer(
      fromId: manifest.fromId,
      fromName: manifest.fromName,
      files: manifest.files,
      fromFingerprint: signer.fingerprint,
      certificateBase64: base64.encode(signer.certificateDerBytes),
      nonceBase64: handshake.nonce,
      signatureBase64: base64.encode(signature),
    );
    final result = await _postOffer(
      client,
      host,
      port,
      offer,
    );
    if (!result.accepted ||
        result.sessionToken == null ||
        result.sessionId == null ||
        result.uploadNonce == null) {
      throw TransferException(
          result.reason ?? 'offer rejected by receiver');
    }
    final sessionId = result.sessionId!;
    final token = result.sessionToken!;
    final uploadNonce = result.uploadNonce!;
    yield snapshot(TransferPhase.offering, 0, 0, sessionId: sessionId);

    final progressWatch = Stopwatch()..start();
    int? lastProgressMs;
    for (var i = 0; i < sources.length; i++) {
      if (cancelToken?.isCancelled ?? false) {
        throw const TransferException('cancelled by user');
      }
      var fileSent = 0;
      await for (final sent in _uploadOne(
        client: client,
        host: host,
        port: port,
        token: token,
        sessionId: sessionId,
        uploadNonce: uploadNonce,
        source: sources[i],
        size: sizes[i],
        cancelToken: cancelToken,
      )) {
        fileSent = sent;
        final nowMs = progressWatch.elapsedMilliseconds;
        if (lastProgressMs == null ||
            nowMs - lastProgressMs >= progressInterval.inMilliseconds ||
            fileSent == sizes[i]) {
          lastProgressMs = nowMs;
          yield snapshot(TransferPhase.transferring, i, fileSent,
              sessionId: sessionId);
        }
      }
      overallSent += fileSent;
      lastFileSent = fileSent;
      yield snapshot(TransferPhase.fileDone, i, fileSent,
          sessionId: sessionId, overallOverride: overallSent);
    }
    yield snapshot(TransferPhase.sessionDone, sources.length - 1,
        lastFileSent,
        sessionId: sessionId, overallOverride: overallSent);
  }

  Future<({String nonce, String serverFingerprint})> _postHandshake(
    HttpClient client,
    String host,
    int port,
  ) async {
    try {
      final request =
          await client.postUrl(_uri(host, port, '/peer/handshake'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({'fromFingerprint': signer.fingerprint}));
      final response = await request.close().timeout(connectTimeout);
      final body = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (response.statusCode != 200 ||
          decoded is! Map<String, dynamic> ||
          decoded['nonce'] is! String ||
          decoded['serverFingerprint'] is! String) {
        throw TransferException('handshake failed: $body',
            statusCode: response.statusCode);
      }
      return (
        nonce: decoded['nonce'] as String,
        serverFingerprint: decoded['serverFingerprint'] as String,
      );
    } on SocketException catch (e) {
      throw TransferException('cannot reach peer $host:$port (${e.message})');
    }
  }

  Future<TransferOfferResult> _postOffer(
    HttpClient client,
    String host,
    int port,
    TransferOffer offer,
  ) async {
    try {
      final request =
          await client.postUrl(_uri(host, port, '/transfer/offer'));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(offer.toJson()));
      final response = await request.close().timeout(offerTimeout);
      final body = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw TransferException('malformed offer reply',
            statusCode: response.statusCode);
      }
      final result = TransferOfferResult.fromJson(decoded);
      if (response.statusCode != 200 && result.reason == null) {
        throw TransferException('offer failed: $body',
            statusCode: response.statusCode);
      }
      return result;
    } on SocketException catch (e) {
      throw TransferException('cannot reach peer $host:$port (${e.message})');
    }
  }

  /// Streams one file; yields cumulative bytes sent for this file.
  Stream<int> _uploadOne({
    required HttpClient client,
    required String host,
    required int port,
    required String token,
    required String sessionId,
    required String uploadNonce,
    required TransferSource source,
    required int size,
    TransferCancelToken? cancelToken,
  }) async* {
    final uploadSignature = await signer.sign(uploadProofPayload(
      sessionId: sessionId,
      uploadNonceBase64: uploadNonce,
      senderFingerprint: signer.fingerprint,
      fileName: source.name,
    ));
    try {
      final request =
          await client.postUrl(_uri(host, port, '/transfer/upload'));
      request.headers
        ..set('x-session-token', token)
        ..set('x-file-name', Uri.encodeComponent(source.name))
        ..set('x-peer-fingerprint', signer.fingerprint)
        ..set('x-peer-signature', base64.encode(uploadSignature))
        ..contentType = ContentType.binary;
      if (size >= 0) request.contentLength = size;

      var sent = 0;
      var sinceFlush = 0;
      await for (final chunk
          in rechunkBytes(source.openRead(), chunkSizeBytes)) {
        if (cancelToken?.isCancelled ?? false) {
          request.abort();
          throw const TransferException('cancelled by user');
        }
        request.add(chunk);
        sent += chunk.length;
        sinceFlush += chunk.length;
        if (sinceFlush >= flushEveryBytes) {
          await request.flush();
          sinceFlush = 0;
        }
        yield sent;
      }
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw TransferException('upload of ${source.name} failed: $body',
            statusCode: response.statusCode);
      }
      yield sent;
    } on SocketException catch (e) {
      throw TransferException(
          'connection lost during ${source.name} (${e.message})');
    }
  }
}

/// Re-chunks [source] into pieces of exactly [chunkSize] bytes
/// (last piece may be smaller; empty source yields nothing).
/// Byte order and content are preserved exactly.
Stream<List<int>> rechunkBytes(
    Stream<List<int>> source, int chunkSize) async* {
  if (chunkSize <= 0) {
    throw ArgumentError.value(chunkSize, 'chunkSize', 'must be > 0');
  }
  var builder = BytesBuilder(copy: false);
  var buffered = 0;
  await for (final chunk in source) {
    var offset = 0;
    while (offset < chunk.length) {
      final remaining = chunk.length - offset;
      if (buffered == 0 && remaining >= chunkSize) {
        yield chunk.sublist(offset, offset + chunkSize);
        offset += chunkSize;
        continue;
      }
      final room = chunkSize - buffered;
      final take = remaining < room ? remaining : room;
      builder.add(chunk.sublist(offset, offset + take));
      buffered += take;
      offset += take;
      if (buffered == chunkSize) {
        yield builder.takeBytes();
        builder = BytesBuilder(copy: false);
        buffered = 0;
      }
    }
  }
  if (buffered > 0) yield builder.takeBytes();
}

/// Minimal extension-based MIME guess (avoids a `mime` dependency for the
/// manifest; receivers must not trust it for execution decisions).
String guessMimeType(String path) {
  final dot = path.lastIndexOf('.');
  final ext = dot >= 0 ? path.substring(dot + 1).toLowerCase() : '';
  return switch (ext) {
    'pdf' => 'application/pdf',
    'txt' || 'md' || 'log' => 'text/plain',
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'mp4' => 'video/mp4',
    'mp3' => 'audio/mpeg',
    'zip' => 'application/zip',
    'json' => 'application/json',
    'docx' =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xlsx' =>
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    _ => 'application/octet-stream',
  };
}
