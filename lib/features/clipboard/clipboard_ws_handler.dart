/// Penghubung [ClipboardSyncManager] ke WebSocket `/clipboard`.
///
/// Keputusan final Matt (basis v0.1.2) ditegakkan di sini:
/// - Clipboard mati default (opt-in): upgrade WS ditolak 403 selama
///   toggle mati.
/// - Hanya Trusted Devices: koneksi tanpa identitas terverifikasi
///   kriptografis (fingerprint sertifikat TLS terpinning saat pairing /
///   handshake bertanda tangan) ditolak 403 sebelum upgrade.
/// - Enkripsi wajib, tidak ada jalur plaintext: koneksi keluar hanya
///   `wss://`. Sisi server wajib dipasang di belakang server TLS dengan
///   pinning (integrasi Roxy/Aoi); handler ini tidak menyediakan `ws://`.
///
/// Identitas TIDAK boleh diambil dari klaim peer (header, query,
/// broadcast UDP/mDNS, `fromId`). Integrasi menyuplai [identityOfRequest]
/// yang membaca identitas dari lapisan TLS/handshake yang sudah
/// terverifikasi; default-nya null = semua ditolak (fail-closed) sampai
/// lapisan itu siap.
library;

import 'dart:async';

import 'package:shelf/shelf.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'clipboard_sync_manager.dart';

/// Ambil identitas terverifikasi dari request yang masuk, atau null bila
/// transport tidak membuktikan identitas apa pun.
typedef VerifiedIdentityOfRequest = VerifiedPeerIdentity? Function(
    Request request);

/// Handler shelf untuk upgrade `GET /clipboard` menjadi WebSocket.
///
/// Penolakan gerbang (toggle mati / asing / tanpa identitas) dijawab
/// 403 sebelum upgrade, jadi peer asing tidak pernah memegang koneksi.
Handler clipboardWebSocketHandler(
  ClipboardSyncManager manager, {
  VerifiedIdentityOfRequest? identityOfRequest,
  Duration pingInterval = const Duration(seconds: 20),
}) {
  return (Request request) async {
    final identity = identityOfRequest?.call(request);
    final gate = manager.evaluatePeer(identity);
    if (gate != ClipboardGateDecision.allow) {
      return Response.forbidden('clipboard: ${gate.name}');
    }
    final handler = webSocketHandler(
      (WebSocketChannel channel, String? subprotocol) {
        _attachChannel(manager, channel, identity: identity);
      },
      pingInterval: pingInterval,
    );
    return handler(request);
  };
}

/// Koneksi keluar ke peer trusted lewat `wss://` (pinning sertifikat
/// hasil pairing). Melempar [StateError] bila clipboard mati atau peer
/// tidak trusted — tidak ada fallback plaintext.
///
/// [channelFactory] disuplai integrasi untuk memasang HttpClient dengan
/// pinning sertifikat peer (Aoi/Roxy); default memakai
/// [WebSocketChannel.connect] ke `wss://` biasa.
WebSocketChannel connectClipboardPeer(
  ClipboardSyncManager manager, {
  required String host,
  required int port,
  required VerifiedPeerIdentity peerIdentity,
  WebSocketChannel Function(Uri uri)? channelFactory,
}) {
  final gate = manager.evaluatePeer(peerIdentity);
  if (gate != ClipboardGateDecision.allow) {
    throw StateError('clipboard peer ditolak: ${gate.name}');
  }
  final uri = Uri(scheme: 'wss', host: host, port: port, path: '/clipboard');
  final channel = channelFactory?.call(uri) ?? WebSocketChannel.connect(uri);
  _attachChannel(manager, channel, identity: peerIdentity);
  return channel;
}

void _attachChannel(
  ClipboardSyncManager manager,
  WebSocketChannel channel, {
  required VerifiedPeerIdentity? identity,
}) {
  final connectionId =
      'ws-${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(channel)}';
  final unregister = manager.registerConnection(
    (encoded) => channel.sink.add(encoded),
    connectionId: connectionId,
    identity: identity,
  );

  late final StreamSubscription<Object?> subscription;
  subscription = channel.stream.listen(
    (Object? data) {
      // Kontrak: frame teks JSON. Frame biner diabaikan, bukan error.
      // Manager mengecek ulang gerbang trusted+opt-in per pesan, jadi
      // pencabutan trusted / toggle mati langsung efektif.
      if (data is String) {
        unawaited(manager.handleRawMessage(data,
            originConnectionId: connectionId));
      }
    },
    onError: (Object _) {
      unregister();
      unawaited(subscription.cancel());
    },
    onDone: unregister,
    cancelOnError: true,
  );
}
