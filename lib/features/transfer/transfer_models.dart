/// Shared transfer models for LAN File Drop & Clipboard Mesh.
///
/// Contract source: `ARCHITECTURE.md` (Raphael, 2026-12-16) + `project.txt`
/// (Matt). Field names on the wire follow that contract exactly:
/// offer manifest `{"fromId","fromName","files":[{"name","size","mime"}]}`,
/// offer reply `{"accepted","sessionToken","sessionId"}`.
///
/// Placement in the app: `lib/features/transfer/transfer_models.dart`.
///
/// v0.1.2 (keputusan Matt 2026-12-16): an offer also carries the
/// sender identity proof (`fromFingerprint`, `certificate`, `nonce`,
/// `signature`, all base64 except the hex fingerprint) from the
/// challenge-response handshake in `transfer_security.dart`. The
/// server rejects offers without a valid proof; `fromId`/`fromName`
/// alone prove nothing.
/// [DeviceInfo.toJson] emits the shared Peer JSON shape used by discovery
/// and `GET /health`; Raphael may alias/replace it with the final Peer model
/// during integration as long as the JSON keys stay identical.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Metadata of this device, serialized as the shared Peer JSON model.
class DeviceInfo {
  const DeviceInfo({
    required this.id,
    required this.name,
    required this.os,
    required this.appVersion,
    this.host = '',
    this.port = 0,
    this.fingerprint = '',
  });

  /// Stable per-device UUID.
  final String id;

  /// Hostname or display name.
  final String name;

  /// One of `windows`, `linux`, `android`.
  final String os;

  final String appVersion;

  /// LAN IPv4 address peers should dial (filled by discovery/server).
  final String host;

  /// Dynamic port of the local transfer server (not the discovery port).
  final int port;

  /// Device fingerprint (SHA-256 hex of the certificate DER).
  /// Discovery/health carry it as a hint only; trust comes from the
  /// pairing record + handshake proof, never from this field alone.
  final String fingerprint;

  DeviceInfo copyWith({String? host, int? port}) => DeviceInfo(
        id: id,
        name: name,
        os: os,
        appVersion: appVersion,
        host: host ?? this.host,
        port: port ?? this.port,
        fingerprint: fingerprint,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'os': os,
        'appVersion': appVersion,
        'host': host,
        'port': port,
        'fingerprint': fingerprint,
        'lastSeenMs': DateTime.now().millisecondsSinceEpoch,
      };

  factory DeviceInfo.fromJson(Map<String, dynamic> json) => DeviceInfo(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        os: json['os'] as String? ?? '',
        appVersion: json['appVersion'] as String? ?? '',
        host: json['host'] as String? ?? '',
        port: (json['port'] as num?)?.toInt() ?? 0,
        fingerprint: json['fingerprint'] as String? ?? '',
      );
}

/// One file entry in a transfer offer manifest.
class TransferFileManifest {
  const TransferFileManifest({
    required this.name,
    required this.size,
    required this.mime,
  });

  /// Bare file name (no directory components). A folder sent by the client
  /// arrives as a single `<folder>.zip` entry (see ARCHITECTURE.md).
  final String name;

  /// Exact byte size, or `-1` when the sender streams content whose length
  /// is not known up front (e.g. a folder zipped on-the-fly). The server
  /// still enforces its configured maximum in that case.
  final int size;

  final String mime;

  Map<String, Object?> toJson() =>
      <String, Object?>{'name': name, 'size': size, 'mime': mime};

  /// Strict parsing: a malformed manifest entry (wrong types, missing
  /// `name`/`size`, fractional size) throws [FormatException] so the
  /// server can answer 400 instead of crashing into a 500.
  factory TransferFileManifest.fromJson(Map<String, dynamic> json) {
    final name = json['name'];
    if (name is! String) {
      throw const FormatException('manifest file "name" must be a string');
    }
    final size = json['size'];
    if (size is! num || size != size.roundToDouble()) {
      throw const FormatException(
          'manifest file "size" must be an integer (-1 = unknown)');
    }
    final mime = json['mime'];
    if (mime != null && mime is! String) {
      throw const FormatException('manifest file "mime" must be a string');
    }
    return TransferFileManifest(
      name: name,
      size: size.toInt(),
      mime: mime as String? ?? 'application/octet-stream',
    );
  }
}

/// Body of `POST /transfer/offer`.
class TransferOffer {
  const TransferOffer({
    required this.fromId,
    required this.fromName,
    required this.files,
    this.fromFingerprint = '',
    this.certificateBase64 = '',
    this.nonceBase64 = '',
    this.signatureBase64 = '',
  });

  final String fromId;
  final String fromName;
  final List<TransferFileManifest> files;

  /// Device fingerprint (SHA-256 hex of the certificate DER).
  final String fromFingerprint;

  /// Device certificate DER, base64. The server checks
  /// sha256(certificate) == [fromFingerprint] and verifies
  /// [signatureBase64] against the public key inside it.
  final String certificateBase64;

  /// Single-use challenge nonce from `POST /peer/handshake`, base64url.
  final String nonceBase64;

  /// Signature over the canonical offer payload, base64.
  final String signatureBase64;

  bool get hasIdentityProof =>
      fromFingerprint.isNotEmpty &&
      certificateBase64.isNotEmpty &&
      nonceBase64.isNotEmpty &&
      signatureBase64.isNotEmpty;

  /// SHA-256 hex of the canonical manifest JSON (identity fields
  /// excluded). Client signs this hash; server recomputes it from the
  /// parsed offer, so extra/unknown JSON fields cannot smuggle a
  /// different manifest past the signature.
  String get manifestHashHex => sha256
      .convert(utf8.encode(jsonEncode(<String, Object?>{
        'fromId': fromId,
        'fromName': fromName,
        'files': files.map((f) => f.toJson()).toList(),
      })))
      .toString();

  /// Sum of known file sizes; `-1` entries (unknown length) count as 0.
  int get knownTotalBytes =>
      files.fold(0, (sum, f) => sum + (f.size > 0 ? f.size : 0));

  bool get hasUnknownSizes => files.any((f) => f.size < 0);

  Map<String, Object?> toJson() => <String, Object?>{
        'fromId': fromId,
        'fromName': fromName,
        'files': files.map((f) => f.toJson()).toList(),
        if (fromFingerprint.isNotEmpty) 'fromFingerprint': fromFingerprint,
        if (certificateBase64.isNotEmpty) 'certificate': certificateBase64,
        if (nonceBase64.isNotEmpty) 'nonce': nonceBase64,
        if (signatureBase64.isNotEmpty) 'signature': signatureBase64,
      };

  /// Strict parsing (see [TransferFileManifest.fromJson]): wrong types or
  /// non-object file entries throw [FormatException], never a cast error,
  /// and entries are never silently dropped.
  factory TransferOffer.fromJson(Map<String, dynamic> json) {
    final fromId = json['fromId'];
    if (fromId != null && fromId is! String) {
      throw const FormatException('"fromId" must be a string');
    }
    final fromName = json['fromName'];
    if (fromName != null && fromName is! String) {
      throw const FormatException('"fromName" must be a string');
    }
    final rawFiles = json['files'];
    if (rawFiles != null && rawFiles is! List<dynamic>) {
      throw const FormatException('"files" must be a list');
    }
    final files = <TransferFileManifest>[];
    for (final entry in rawFiles as List<dynamic>? ?? const []) {
      if (entry is! Map<String, dynamic>) {
        throw const FormatException(
            'each manifest file entry must be an object');
      }
      files.add(TransferFileManifest.fromJson(entry));
    }
    String proofField(String key) {
      final value = json[key];
      if (value != null && value is! String) {
        throw FormatException('"$key" must be a string');
      }
      return value as String? ?? '';
    }

    return TransferOffer(
      fromId: fromId as String? ?? '',
      fromName: fromName as String? ?? '',
      files: files,
      fromFingerprint: proofField('fromFingerprint'),
      certificateBase64: proofField('certificate'),
      nonceBase64: proofField('nonce'),
      signatureBase64: proofField('signature'),
    );
  }
}

/// Reply of `POST /transfer/offer`.
class TransferOfferResult {
  const TransferOfferResult({
    required this.accepted,
    this.sessionId,
    this.sessionToken,
    this.uploadNonce,
    this.reason,
  });

  final bool accepted;
  final String? sessionId;
  final String? sessionToken;

  /// Per-session nonce the sender signs into each upload header
  /// (`X-Peer-Signature`), binding uploads to the proven identity.
  final String? uploadNonce;

  /// Human-readable rejection reason when [accepted] is false.
  final String? reason;

  Map<String, Object?> toJson() => <String, Object?>{
        'accepted': accepted,
        if (sessionId != null) 'sessionId': sessionId,
        if (sessionToken != null) 'sessionToken': sessionToken,
        if (uploadNonce != null) 'uploadNonce': uploadNonce,
        if (reason != null) 'reason': reason,
      };

  factory TransferOfferResult.fromJson(Map<String, dynamic> json) =>
      TransferOfferResult(
        accepted: json['accepted'] as bool? ?? false,
        sessionId: json['sessionId'] as String?,
        sessionToken: json['sessionToken'] as String?,
        uploadNonce: json['uploadNonce'] as String?,
        reason: json['reason'] as String?,
      );
}

enum TransferDirection { sending, receiving }

enum TransferPhase { offering, transferring, fileDone, sessionDone, failed }

/// One progress snapshot, emitted on both the sending and receiving side.
class TransferProgress {
  const TransferProgress({
    required this.direction,
    required this.phase,
    required this.sessionId,
    required this.fileName,
    required this.fileIndex,
    required this.fileCount,
    required this.fileBytes,
    required this.fileTotalBytes,
    required this.overallBytes,
    required this.overallTotalBytes,
    required this.bytesPerSecond,
    this.savedPath,
    this.error,
  });

  final TransferDirection direction;
  final TransferPhase phase;
  final String sessionId;
  final String fileName;

  /// 0-based index of the current file within the session.
  final int fileIndex;
  final int fileCount;

  /// Bytes moved for the current file / its total (`-1` = unknown total).
  final int fileBytes;
  final int fileTotalBytes;

  /// Bytes moved for the whole session / known session total.
  final int overallBytes;
  final int overallTotalBytes;

  /// Smoothed throughput in bytes per second.
  final double bytesPerSecond;

  /// Final on-disk path (receiving side, phase [TransferPhase.fileDone]).
  final String? savedPath;

  final Object? error;

  double get megabytesPerSecond => bytesPerSecond / (1024 * 1024);

  /// 0.0–1.0 for the current file, or null when its size is unknown.
  double? get fileFraction => fileTotalBytes > 0
      ? (fileBytes / fileTotalBytes).clamp(0.0, 1.0)
      : (fileTotalBytes == 0 ? 1.0 : null);

  /// 0.0–1.0 for the session, or null when no sizes are known.
  double? get overallFraction => overallTotalBytes > 0
      ? (overallBytes / overallTotalBytes).clamp(0.0, 1.0)
      : null;

  /// Estimated time left for the session, or null when it cannot be known
  /// (unknown sizes or no throughput sample yet).
  Duration? get eta {
    if (overallTotalBytes <= 0 || bytesPerSecond <= 0) return null;
    final remaining = overallTotalBytes - overallBytes;
    if (remaining <= 0) return Duration.zero;
    return Duration(
        milliseconds: (remaining / bytesPerSecond * 1000).round());
  }
}

/// Rolling throughput estimator shared by client and server.
///
/// Uses an exponential moving average over the instantaneous rate between
/// samples so the UI speed/ETA does not jitter on every chunk.
class ThroughputMeter {
  ThroughputMeter({this.smoothing = 0.2});

  final double smoothing;
  final Stopwatch _watch = Stopwatch()..start();
  int _lastBytes = 0;
  int _lastMs = 0;
  double _rate = 0;

  /// Feed the cumulative byte count; returns smoothed bytes/second.
  double sample(int cumulativeBytes) {
    final nowMs = _watch.elapsedMilliseconds;
    final dtMs = nowMs - _lastMs;
    if (dtMs >= 100) {
      final instant = (cumulativeBytes - _lastBytes) * 1000.0 / dtMs;
      _rate = _rate == 0
          ? instant
          : _rate + smoothing * (instant - _rate);
      _lastBytes = cumulativeBytes;
      _lastMs = nowMs;
    }
    return _rate;
  }

  double get bytesPerSecond => _rate;
}
