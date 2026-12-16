/// ClipboardSyncManager — inti sinkronisasi clipboard mesh.
///
/// Tanggung jawab:
/// 1. Memantau clipboard lokal (polling lewat [ClipboardAdapter]) dan
///    menyiarkan perubahan ke semua koneksi peer terdaftar.
/// 2. Menerima pesan clipboard dari peer, memvalidasinya, menerapkannya ke
///    clipboard lokal. Tanpa relay pihak ketiga (lihat catatan trust).
/// 3. Guard anti-loop SHA-256: konten yang sama tidak pernah diterapkan /
///    disiarkan ulang, dari arah mana pun ia datang.
///
/// Cara guard bekerja (dua lapis):
/// - [_lastKnownKey]: hash konten terakhir yang diamati/diterapkan/
///   disiarkan. Polling hanya menyiarkan bila hash BERUBAH dari nilai ini,
///   jadi menerapkan konten remote tidak memicu siaran balik, dan user yang
///   sengaja menyalin ulang konten lama (setelah menyalin hal lain) tetap
///   disiarkan.
/// - [_seenKeys]: peta hash -> waktu terakhir diproses, dengan TTL. Ini
///   memutus loop relay A->B->C->B dan duplikat dari banyak jalur.
///
/// Toggle "Live Clipboard Mesh" = [setEnabled]. Mati berarti tidak kirim
/// dan tidak terima (pesan masuk dibuang, polling berhenti menyiarkan).
///
/// Keputusan final Matt (basis v0.1.2): clipboard MATI default (opt-in)
/// dan hanya antar Trusted Devices. Karena itu:
/// - [ClipboardSyncManager.start] TIDAK menyalakan clipboard; integrasi
///   wajib memanggil `setEnabled(true)` dari toggle user.
/// - Setiap koneksi wajib membawa [VerifiedPeerIdentity] (fingerprint
///   hasil verifikasi kriptografis TLS pinning/handshake, bukan klaim
///   broadcast/header/fromId). Tanpa itu, atau bila fingerprint tidak
///   ada di Trusted Devices, pesan ditolak dan siaran tidak dikirim.
/// - Relay pihak ketiga ditolak: pesan hanya diterapkan bila `fromId`
///   sama dengan peerId terverifikasi koneksi asal. Ini menutup trust
///   laundering lewat relay; clipboard jadi trusted-ke-trusted langsung
///   sampai ada tanda tangan pesan per perangkat.
library;

import 'dart:async';

import 'clipboard_adapter.dart';
import 'clipboard_message.dart';
import 'clipboard_trust_gate.dart';

export 'clipboard_trust_gate.dart'
    show ClipboardGateDecision, ClipboardTrustGate, VerifiedPeerIdentity;

/// Sink pengiriman satu koneksi peer (server-side maupun client-side).
typedef ClipboardSink = void Function(String encodedMessage);

enum ClipboardSyncEventType {
  broadcastLocal,
  appliedRemote,
  droppedDuplicate,
  droppedInvalid,
  droppedDisabled,
  droppedUntrusted,
  droppedOwnMessage,
  error,
}

class ClipboardSyncEvent {
  const ClipboardSyncEvent({
    required this.type,
    this.kind,
    this.sha256Hex,
    this.fromId,
    this.detail,
  });

  final ClipboardSyncEventType type;
  final ClipboardKind? kind;
  final String? sha256Hex;
  final String? fromId;
  final String? detail;

  @override
  String toString() =>
      'ClipboardSyncEvent($type, kind=$kind, from=$fromId, $detail)';
}

class ClipboardSyncManager {
  ClipboardSyncManager({
    required this.selfId,
    required this._adapter,
    this.pollInterval = const Duration(milliseconds: 500),
    this.maxTextBytes = 1024 * 1024, // 1 MiB teks
    this.maxPngBytes = 16 * 1024 * 1024, // 16 MiB PNG
    this.seenTtl = const Duration(seconds: 60),
    this.seenCapacity = 256,
    bool initiallyEnabled = false,
    TrustedFingerprintLookup? isTrustedFingerprint,
    DateTime Function()? clock,
  })  : _enabled = initiallyEnabled,
        _trustGate =
            ClipboardTrustGate(isTrustedFingerprint: isTrustedFingerprint),
        _clock = clock ?? DateTime.now;

  /// ID perangkat ini, sama dengan `id` pada model Peer / `GET /health`.
  final String selfId;
  final Duration pollInterval;
  final int maxTextBytes;
  final int maxPngBytes;
  final Duration seenTtl;
  final int seenCapacity;

  final ClipboardAdapter _adapter;
  final ClipboardTrustGate _trustGate;
  final DateTime Function() _clock;

  final Map<String, _ClipboardConnection> _sinks = {};
  final Map<String, DateTime> _seenKeys = {};
  final StreamController<ClipboardSyncEvent> _events =
      StreamController<ClipboardSyncEvent>.broadcast();

  Timer? _pollTimer;
  bool _enabled;
  bool _started = false;
  bool _pollInFlight = false;
  bool _baselineTaken = false;
  String? _lastKnownKey;
  int _connectionSeq = 0;

  bool get enabled => _enabled;
  int get connectionCount => _sinks.length;

  /// Stream kejadian untuk UI history log / debugging. Tidak pernah error.
  Stream<ClipboardSyncEvent> get events => _events.stream;

  /// Mulai polling. Idempoten. Baseline clipboard saat start TIDAK
  /// disiarkan. Start TIDAK menyalakan clipboard (opt-in): panggil
  /// [setEnabled] dari toggle user.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    await _takeBaseline();
    _pollTimer = Timer.periodic(pollInterval, (_) => unawaited(pollOnce()));
  }

  Future<void> dispose() async {
    _pollTimer?.cancel();
    _pollTimer = null;
    _started = false;
    _enabled = false;
    _sinks.clear();
    await _events.close();
  }

  /// Toggle "Live Clipboard Mesh".
  ///
  /// Saat dimatikan: polling berhenti menyiarkan dan pesan masuk dibuang.
  /// Saat dinyalakan lagi: baseline diambil ulang supaya konten yang
  /// disalin selama mati tidak tiba-tiba disiarkan.
  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    if (value) await _takeBaseline();
  }

  Future<void> _takeBaseline() async {
    try {
      final current = await _adapter.read();
      _lastKnownKey = current?.dedupeKey;
      if (current != null) _markSeen(current.dedupeKey);
    } catch (e) {
      _emit(ClipboardSyncEvent(
          type: ClipboardSyncEventType.error, detail: 'baseline: $e'));
    }
    _baselineTaken = true;
  }

  /// Daftarkan satu koneksi peer (hasil upgrade WS server, atau koneksi
  /// client keluar ke peer). [identity] adalah identitas TERverifikasi
  /// kriptografis koneksi ini; tanpa identitas trusted, koneksi tetap
  /// terdaftar tapi inert (tidak menerima siaran, pesannya ditolak).
  /// Mengembalikan fungsi untuk melepasnya saat koneksi putus.
  void Function() registerConnection(ClipboardSink sink,
      {String? connectionId, VerifiedPeerIdentity? identity}) {
    final id = connectionId ?? 'conn-${_connectionSeq++}';
    _sinks[id] = _ClipboardConnection(sink: sink, identity: identity);
    return () => _sinks.remove(id);
  }

  /// Keputusan gerbang untuk satu identitas (dipakai WS handler sebelum
  /// upgrade / sebelum connect keluar).
  ClipboardGateDecision evaluatePeer(VerifiedPeerIdentity? identity) =>
      _trustGate.evaluate(clipboardEnabled: _enabled, identity: identity);

  /// Satu putaran polling clipboard lokal. Publik supaya bisa dipanggil
  /// manual (mis. saat aplikasi kembali ke foreground di Android, di mana
  /// clipboard background dibatasi sistem) dan supaya mudah diuji.
  Future<void> pollOnce() async {
    if (!_enabled || _pollInFlight) return;
    if (!_baselineTaken) await _takeBaseline();
    _pollInFlight = true;
    try {
      final current = await _adapter.read();
      if (current == null || current.isEmpty) return;
      if (current.dedupeKey == _lastKnownKey) return;
      // Hash berubah dari yang terakhir diketahui = salinan lokal baru,
      // walau hash ini pernah terlihat sebelumnya (user menyalin ulang).
      if (!_withinLimits(current)) {
        _lastKnownKey = current.dedupeKey;
        _emit(ClipboardSyncEvent(
          type: ClipboardSyncEventType.droppedInvalid,
          kind: current.kind,
          sha256Hex: current.sha256Hex,
          detail: 'melebihi batas ukuran, tidak disiarkan',
        ));
        return;
      }
      _lastKnownKey = current.dedupeKey;
      _markSeen(current.dedupeKey);
      final encoded = ClipboardMessage(
        fromId: selfId,
        content: current,
        declaredSha256: current.sha256Hex,
      ).encode();
      _sendToAll(encoded);
      _emit(ClipboardSyncEvent(
        type: ClipboardSyncEventType.broadcastLocal,
        kind: current.kind,
        sha256Hex: current.sha256Hex,
        fromId: selfId,
      ));
    } catch (e) {
      _emit(ClipboardSyncEvent(
          type: ClipboardSyncEventType.error, detail: 'poll: $e'));
    } finally {
      _pollInFlight = false;
    }
  }

  /// Proses satu pesan mentah dari peer.
  ///
  /// [originConnectionId] adalah id koneksi asal (dari
  /// [registerConnection]) untuk verifikasi penulis terverifikasi.
  /// Mengembalikan true bila pesan diterapkan ke clipboard lokal.
  Future<bool> handleRawMessage(String raw,
      {String? originConnectionId}) async {
    if (!_enabled) {
      _emit(const ClipboardSyncEvent(
          type: ClipboardSyncEventType.droppedDisabled));
      return false;
    }
    final message = ClipboardMessage.tryDecode(
      raw,
      maxTextBytes: maxTextBytes,
      maxPngBytes: maxPngBytes,
    );
    if (message == null) {
      _emit(const ClipboardSyncEvent(
          type: ClipboardSyncEventType.droppedInvalid));
      return false;
    }
    final origin = originConnectionId == null
        ? null
        : _sinks[originConnectionId];
    final gate = evaluatePeer(origin?.identity);
    if (gate != ClipboardGateDecision.allow ||
        message.fromId != origin!.identity!.peerId) {
      // Peer asing / tanpa bukti identitas / relay pihak ketiga
      // (fromId bukan pemilik koneksi terverifikasi): tolak.
      _emit(ClipboardSyncEvent(
        type: ClipboardSyncEventType.droppedUntrusted,
        kind: message.content.kind,
        sha256Hex: message.content.sha256Hex,
        fromId: message.fromId,
        detail: 'gate=$gate',
      ));
      return false;
    }
    if (message.fromId == selfId) {
      _emit(ClipboardSyncEvent(
        type: ClipboardSyncEventType.droppedOwnMessage,
        kind: message.content.kind,
        sha256Hex: message.content.sha256Hex,
        fromId: message.fromId,
      ));
      return false;
    }
    final key = message.content.dedupeKey;
    if (_isSeen(key)) {
      _emit(ClipboardSyncEvent(
        type: ClipboardSyncEventType.droppedDuplicate,
        kind: message.content.kind,
        sha256Hex: message.content.sha256Hex,
        fromId: message.fromId,
      ));
      return false;
    }

    // Tandai SEBELUM menerapkan: polling berikutnya melihat hash ini
    // sebagai _lastKnownKey sehingga tidak menyiarkannya balik.
    _markSeen(key);
    _lastKnownKey = key;
    try {
      await _adapter.write(message.content);
    } catch (e) {
      _emit(ClipboardSyncEvent(
        type: ClipboardSyncEventType.error,
        kind: message.content.kind,
        sha256Hex: message.content.sha256Hex,
        fromId: message.fromId,
        detail: 'apply: $e',
      ));
      return false;
    }
    // TIDAK ada relay: penerima berikutnya hanya boleh percaya penulis
    // yang terverifikasi di koneksinya sendiri, jadi meneruskan pesan
    // pihak ketiga hanya akan ditolak di ujung sana (trust laundering).
    // Mesh clipboard = koneksi langsung antar trusted devices.
    _emit(ClipboardSyncEvent(
      type: ClipboardSyncEventType.appliedRemote,
      kind: message.content.kind,
      sha256Hex: message.content.sha256Hex,
      fromId: message.fromId,
    ));
    return true;
  }

  bool _withinLimits(ClipboardContent content) => switch (content.kind) {
        ClipboardKind.text => content.bytes.length <= maxTextBytes,
        ClipboardKind.png =>
          content.bytes.length <= maxPngBytes && content.hasValidPngSignature,
      };

  void _sendToAll(String encoded, {String? exceptConnectionId}) {
    // Salin daftar dulu: sink yang error / melepas dirinya di tengah jalan
    // tidak boleh mengganggu pengiriman ke peer lain.
    for (final entry in List.of(_sinks.entries)) {
      if (entry.key == exceptConnectionId) continue;
      // Siaran/relay hanya ke koneksi trusted yang masih berlaku saat
      // kirim (pencabutan trusted langsung efektif).
      if (evaluatePeer(entry.value.identity) !=
          ClipboardGateDecision.allow) {
        continue;
      }
      try {
        entry.value.sink(encoded);
      } catch (e) {
        _sinks.remove(entry.key);
        _emit(ClipboardSyncEvent(
            type: ClipboardSyncEventType.error,
            detail: 'sink ${entry.key}: $e'));
      }
    }
  }

  bool _isSeen(String key) {
    final seenAt = _seenKeys[key];
    if (seenAt == null) return false;
    if (_clock().difference(seenAt) > seenTtl) {
      _seenKeys.remove(key);
      return false;
    }
    return true;
  }

  void _markSeen(String key) {
    _seenKeys[key] = _clock();
    if (_seenKeys.length > seenCapacity) {
      // Buang yang paling lama; kapasitas kecil jadi sortir murah.
      final sorted = _seenKeys.entries.toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      for (final entry
          in sorted.take(_seenKeys.length - seenCapacity)) {
        _seenKeys.remove(entry.key);
      }
    }
  }

  void _emit(ClipboardSyncEvent event) {
    if (!_events.isClosed) _events.add(event);
  }
}


class _ClipboardConnection {
  const _ClipboardConnection({required this.sink, this.identity});

  final ClipboardSink sink;
  final VerifiedPeerIdentity? identity;
}
