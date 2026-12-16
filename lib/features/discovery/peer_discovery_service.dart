import 'dart:async';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';

import 'discovery_message.dart';
import 'peer.dart';
import 'peer_registry.dart';

/// Discovery hybrid: mDNS (`bonsoir`, `_lanmesh._tcp`) sebagai jalur utama,
/// UDP broadcast + multicast port 53318 sebagai fallback sekaligus
/// heartbeat. Keduanya memberi makan [PeerRegistry] yang sama, jadi peer
/// yang terlihat dari dua jalur tidak dobel (kunci dedupe: `Peer.id`).
///
/// Urutan integrasi: jalankan server lokal dulu sampai dapat port dinamis,
/// baru buat service ini dengan `localPeer.port` = port server itu, lalu
/// [start]. Bila port/nama berubah, panggil [updateLocalPeer].
///
/// Kegagalan satu jalur tidak mematikan jalur lain: bila mDNS gagal
/// (mis. Avahi/Bonjour tidak jalan) UDP tetap bekerja, dan sebaliknya.
/// Error jalur dilaporkan lewat [onError] / [errors], bukan dilempar,
/// kecuali kedua jalur gagal total saat [start].
///
/// Catatan keamanan: discovery LAN pada dasarnya tidak terautentikasi.
/// `Peer.id` hasil discovery hanya identitas tampilan/dedupe, bukan bukti
/// kepercayaan — keputusan trusted-peer / auto-accept tidak boleh hanya
/// berdasarkan id ini (perlu pairing/token di lapisan transfer).
class PeerDiscoveryService {
  PeerDiscoveryService({
    required Peer localPeer,
    this.announceInterval = DiscoveryProtocol.announceInterval,
    Duration peerTimeout = DiscoveryProtocol.peerTimeout,
    this.onError,
  })  : _localPeer = localPeer,
        _registry = PeerRegistry(timeout: peerTimeout) {
    _validateLocalPeer(localPeer);
  }

  /// Validasi peer lokal yang sama untuk konstruktor dan
  /// [updateLocalPeer]: id dan name tidak boleh kosong, port server
  /// harus 1..65535 (port 0 berarti server lokal belum jalan).
  static void _validateLocalPeer(Peer peer) {
    if (peer.id.trim().isEmpty ||
        peer.name.trim().isEmpty ||
        peer.port < 1 ||
        peer.port > 65535) {
      throw ArgumentError(
        'localPeer harus punya id, name, dan port server 1..65535. '
        'Jalankan server lokal dulu untuk mendapat port dinamis.',
      );
    }
  }

  final Duration announceInterval;
  final void Function(Object error, StackTrace stackTrace)? onError;

  Peer _localPeer;
  final PeerRegistry _registry;

  final StreamController<List<Peer>> _peersController =
      StreamController<List<Peer>>.broadcast();
  final StreamController<PeerChange> _changesController =
      StreamController<PeerChange>.broadcast();
  final StreamController<Object> _errorsController =
      StreamController<Object>.broadcast();

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _socketSub;
  BonsoirDiscovery? _discovery;
  BonsoirBroadcast? _broadcast;
  StreamSubscription<dynamic>? _discoverySub;
  Timer? _announceTimer;
  Timer? _pruneTimer;

  bool _running = false;
  bool _disposed = false;
  bool _udpActive = false;
  bool _mdnsActive = false;
  bool _announceErrorReported = false;

  /// Nama service mDNS -> peer id, untuk event lost yang TXT-nya kosong.
  final Map<String, String> _mdnsNameToPeerId = <String, String>{};

  /// Throttle balasan announce unicast per peer.
  final Map<String, int> _lastUnicastReplyMs = <String, int>{};

  /// Tujuan announce/bye UDP: broadcast terbatas + multicast selalu ada,
  /// ditambah broadcast per-subnet tiap interface IPv4 lokal (mis.
  /// `192.168.1.255`). Sebagian jaringan/router hanya meneruskan salah
  /// satu bentuk broadcast, jadi ketiganya dikirim. Di-refresh berkala
  /// karena interface bisa berubah (Wi-Fi pindah, hotspot nyala).
  List<InternetAddress> _announceTargets = <InternetAddress>[
    InternetAddress(DiscoveryProtocol.limitedBroadcast),
    InternetAddress(DiscoveryProtocol.multicastGroup),
  ];
  int _targetsRefreshedMs = 0;
  bool _targetsRefreshing = false;

  Peer get localPeer => _localPeer;
  bool get isRunning => _running;
  bool get isUdpActive => _udpActive;
  bool get isMdnsActive => _mdnsActive;

  /// Snapshot peer saat ini, terurut nama.
  List<Peer> get peers => _registry.peers;

  /// Stream daftar peer. Listener baru langsung menerima snapshot saat ini,
  /// lalu setiap perubahan material (heartbeat biasa tidak di-emit).
  Stream<List<Peer>> get peersStream async* {
    yield peers;
    yield* _peersController.stream;
  }

  /// Stream perubahan per-peer (joined/updated/left), untuk history log.
  Stream<PeerChange> get changes => _changesController.stream;

  /// Error jalur discovery yang tidak fatal (satu jalur mati, jalur lain
  /// tetap jalan). [onError] menerima hal yang sama.
  Stream<Object> get errors => _errorsController.stream;

  Future<void> start() async {
    if (_disposed) throw StateError('PeerDiscoveryService sudah di-dispose');
    if (_running) return;
    _running = true;

    try {
      await _startUdp();
    } catch (e, s) {
      _udpActive = false;
      _reportError(e, s);
    }
    await _startMdns();

    if (!_udpActive && !_mdnsActive) {
      _running = false;
      throw StateError(
        'Discovery gagal total: UDP ${DiscoveryProtocol.udpPort} dan '
        'mDNS ${DiscoveryProtocol.serviceType} sama-sama tidak bisa jalan',
      );
    }

    _announceTimer = Timer.periodic(announceInterval, (_) => _sendAnnounce());
    _pruneTimer = Timer.periodic(const Duration(seconds: 1), (_) => _prune());
    await _refreshAnnounceTargets();
    _sendAnnounce();
  }

  /// Perbarui identitas lokal (mis. port server berubah). Id tidak boleh
  /// berubah; itu identitas stabil perangkat.
  Future<void> updateLocalPeer(Peer newLocalPeer) async {
    // Validasi yang sama dengan konstruktor, sebelum apa pun berubah:
    // port 0 / nama kosong ditolak, bukan di-announce ke LAN.
    _validateLocalPeer(newLocalPeer);
    if (newLocalPeer.id != _localPeer.id) {
      throw ArgumentError('localPeer.id tidak boleh berubah');
    }
    if (_localPeer.sameMaterialFields(newLocalPeer)) return;
    _localPeer = newLocalPeer;
    if (!_running) return;
    _sendAnnounce();
    if (_broadcast != null) {
      // Nama/port/TXT mDNS ikut berubah: broadcast ulang service-nya.
      try {
        await _broadcast!.stop();
        _broadcast = null;
        await _startMdnsBroadcast();
      } catch (e, s) {
        _reportError(e, s);
      }
    }
  }

  /// Hentikan discovery. Mengirim pesan `bye` supaya peer lain langsung
  /// membuang kita tanpa menunggu timeout 10 detik.
  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    _announceTimer?.cancel();
    _pruneTimer?.cancel();
    _announceTimer = null;
    _pruneTimer = null;

    if (_socket != null) {
      final bye = DiscoveryMessage.bye(_localPeer.id).encode();
      // Dua kali: UDP tidak menjamin sampai, duplikat tidak berbahaya.
      _sendDatagram(bye);
      _sendDatagram(bye);
    }
    await _socketSub?.cancel();
    _socketSub = null;
    _socket?.close();
    _socket = null;
    _udpActive = false;

    await _discoverySub?.cancel();
    _discoverySub = null;
    try {
      await _broadcast?.stop();
    } catch (e, s) {
      _reportError(e, s);
    }
    _broadcast = null;
    try {
      await _discovery?.stop();
    } catch (e, s) {
      _reportError(e, s);
    }
    _discovery = null;
    _mdnsActive = false;

    _registry.clear();
    _mdnsNameToPeerId.clear();
    _lastUnicastReplyMs.clear();
    if (!_peersController.isClosed) {
      _peersController.add(peers);
    }
  }

  Future<void> dispose() async {
    await stop();
    _disposed = true;
    await _peersController.close();
    await _changesController.close();
    await _errorsController.close();
  }

  // ---------------------------------------------------------------- UDP

  Future<void> _startUdp() async {
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      DiscoveryProtocol.udpPort,
      reuseAddress: true,
    );
    socket.broadcastEnabled = true;
    try {
      socket.joinMulticast(InternetAddress(DiscoveryProtocol.multicastGroup));
    } catch (e, s) {
      // Tanpa multicast lock (Android) broadcast masih bisa jalan.
      _reportError(e, s);
    }
    _socket = socket;
    _udpActive = true;
    _socketSub = socket.listen(
      _onSocketEvent,
      onError: (Object e, StackTrace s) => _reportError(e, s),
    );
  }

  void _onSocketEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final socket = _socket;
    if (socket == null) return;
    while (true) {
      final datagram = socket.receive();
      if (datagram == null) break;
      _handleDatagram(datagram);
    }
  }

  void _handleDatagram(Datagram datagram) {
    final DiscoveryMessage message;
    try {
      message = DiscoveryMessage.decode(datagram.data);
    } on FormatException {
      return; // Trafik LAN lain / announce rusak: buang diam-diam.
    }
    final nowMs = _nowMs();
    switch (message.type) {
      case DiscoveryMessageType.announce:
        final announced = message.peer!;
        if (announced.id == _localPeer.id) return;
        // Host otoritatif adalah alamat pengirim datagram, bukan klaim
        // di payload (bisa basi karena ganti jaringan / banyak interface).
        final peer = announced.copyWith(
          host: datagram.address.address,
          lastSeenMs: nowMs,
        );
        final change = _registry.upsert(peer, PeerSource.udp, nowMs);
        _emit(change);
        _maybeReplyUnicast(peer.id, datagram, nowMs, isNew: change != null);
      case DiscoveryMessageType.bye:
        final id = message.id!;
        if (id == _localPeer.id) return;
        _emit(_registry.remove(id));
    }
  }

  /// Balas announce baru secara unicast supaya pengirim juga langsung
  /// melihat kita, walau broadcast dari kita terblokir satu arah.
  /// Di-throttle per peer supaya tidak jadi ping-pong.
  void _maybeReplyUnicast(
    String peerId,
    Datagram datagram,
    int nowMs, {
    required bool isNew,
  }) {
    final lastReply = _lastUnicastReplyMs[peerId];
    final throttleMs = announceInterval.inMilliseconds;
    if (!isNew && lastReply != null && nowMs - lastReply < throttleMs) return;
    if (lastReply != null && nowMs - lastReply < throttleMs) return;
    _lastUnicastReplyMs[peerId] = nowMs;
    final bytes =
        DiscoveryMessage.announce(_localPeer.copyWith(lastSeenMs: nowMs))
            .encode();
    try {
      _socket?.send(bytes, datagram.address, datagram.port);
    } catch (e, s) {
      _reportError(e, s);
    }
  }

  void _sendAnnounce() {
    if (_socket == null) return;
    final bytes =
        DiscoveryMessage.announce(_localPeer.copyWith(lastSeenMs: _nowMs()))
            .encode();
    _sendDatagram(bytes);
  }

  void _sendDatagram(List<int> bytes) {
    final socket = _socket;
    if (socket == null) return;
    // Interface bisa berubah di tengah jalan; refresh di latar belakang
    // paling sering tiap 30 detik, announce ini tetap jalan dengan
    // daftar target yang ada.
    if (_nowMs() - _targetsRefreshedMs > 30000) {
      unawaited(_refreshAnnounceTargets());
    }
    var sent = false;
    for (final target in _announceTargets) {
      try {
        socket.send(bytes, target, DiscoveryProtocol.udpPort);
        sent = true;
      } catch (e, s) {
        if (!_announceErrorReported) {
          _announceErrorReported = true;
          _reportError(e, s);
        }
      }
    }
    if (sent) _announceErrorReported = false;
  }

  /// Bangun ulang daftar tujuan announce: broadcast terbatas
  /// (`255.255.255.255`) + multicast + broadcast per-subnet dari tiap
  /// interface IPv4 non-loopback. Kegagalan enumerasi tidak fatal:
  /// daftar lama (minimal broadcast terbatas + multicast) tetap dipakai.
  Future<void> _refreshAnnounceTargets() async {
    if (_targetsRefreshing) return;
    _targetsRefreshing = true;
    try {
      final targets = <String>{
        DiscoveryProtocol.limitedBroadcast,
        DiscoveryProtocol.multicastGroup,
      };
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        includeLinkLocal: true,
        type: InternetAddressType.IPv4,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (address.isLoopback) continue;
          final broadcast = DiscoveryProtocol.subnetBroadcastAddress(
                address.address,
                address.prefixLength,
              ) ??
              _usableBroadcast(address.broadcast?.address);
          if (broadcast != null) targets.add(broadcast);
        }
      }
      _announceTargets = targets
          .map((target) => InternetAddress(target))
          .toList(growable: false);
      _targetsRefreshedMs = _nowMs();
    } catch (e, s) {
      _reportError(e, s);
    } finally {
      _targetsRefreshing = false;
    }
  }

  /// Broadcast dari sistem operasi, dipakai hanya bila prefixLength
  /// tidak menghasilkan broadcast subnet (mis. /31). Nilai kosong /
  /// `0.0.0.0` berarti interface tidak melaporkan broadcast.
  static String? _usableBroadcast(String? broadcast) {
    final clean = broadcast?.trim() ?? '';
    if (clean.isEmpty || clean == '0.0.0.0') return null;
    if (Peer.isLoopbackHost(clean)) return null;
    return InternetAddress.tryParse(clean) == null ? null : clean;
  }

  // ---------------------------------------------------------------- mDNS

  Future<void> _startMdns() async {
    var anyActive = false;
    try {
      final discovery = BonsoirDiscovery(type: DiscoveryProtocol.serviceType);
      await discovery.initialize();
      final stream = discovery.eventStream;
      if (stream == null) {
        throw StateError('bonsoir eventStream null setelah initialize');
      }
      _discovery = discovery;
      _discoverySub = stream.listen(
        _onDiscoveryEvent,
        onError: (Object e, StackTrace s) => _reportError(e, s),
      );
      await discovery.start();
      anyActive = true;
    } catch (e, s) {
      _reportError(e, s);
      await _discoverySub?.cancel();
      _discoverySub = null;
      _discovery = null;
    }
    try {
      await _startMdnsBroadcast();
      anyActive = true;
    } catch (e, s) {
      _reportError(e, s);
    }
    _mdnsActive = anyActive;
  }

  Future<void> _startMdnsBroadcast() async {
    final broadcast = BonsoirBroadcast(service: _buildService());
    await broadcast.initialize();
    await broadcast.start();
    _broadcast = broadcast;
  }

  BonsoirService _buildService() {
    return BonsoirService(
      name: _serviceInstanceName(),
      type: DiscoveryProtocol.serviceType,
      port: _localPeer.port,
      attributes: <String, String>{
        'id': _localPeer.id,
        'os': _localPeer.os,
        'ver': _localPeer.appVersion,
      },
    );
  }

  /// Nama instance mDNS harus unik di LAN: nama tampilan + potongan id.
  String _serviceInstanceName() {
    final shortId = _localPeer.id.replaceAll(RegExp('[^A-Za-z0-9]'), '');
    final suffix = shortId.length > 8 ? shortId.substring(0, 8) : shortId;
    var base = _localPeer.name
        .replaceAll(RegExp(r'[^\p{L}\p{N} _.\-]', unicode: true), '-')
        .trim();
    if (base.isEmpty) base = 'lanmesh';
    final maxBase = 48 - suffix.length - 1;
    if (base.length > maxBase) base = base.substring(0, maxBase).trim();
    return '$base-$suffix';
  }

  void _onDiscoveryEvent(dynamic event) {
    switch (event) {
      case BonsoirDiscoveryServiceFoundEvent():
        final service = event.service;
        final discovery = _discovery;
        if (discovery == null) return;
        // Resolve untuk dapat hostAddresses + TXT attributes.
        unawaited(
          Future<void>.sync(() => service.resolve(discovery.serviceResolver))
              .catchError((Object e, StackTrace s) => _reportError(e, s)),
        );
        break;
      case BonsoirDiscoveryServiceResolvedEvent():
        _handleResolvedService(event.service);
        break;
      case BonsoirDiscoveryServiceUpdatedEvent():
        _handleResolvedService(event.service);
        break;
      case BonsoirDiscoveryServiceLostEvent():
        final service = event.service;
        final id = service.attributes['id']?.trim() ??
            _mdnsNameToPeerId[service.name];
        if (id == null || id.isEmpty || id == _localPeer.id) return;
        _emit(_registry.markMdnsLost(id, _nowMs()));
        break;
      default:
        break; // Event started/stopped dan sejenisnya: abaikan.
    }
  }

  void _handleResolvedService(BonsoirService? service) {
    if (service == null) return;
    final peer = _peerFromService(service);
    if (peer == null || peer.id == _localPeer.id) return;
    _mdnsNameToPeerId[service.name] = peer.id;
    _emit(_registry.upsert(peer, PeerSource.mdns, _nowMs()));
  }

  /// Rekonstruksi [Peer] dari service mDNS ter-resolve.
  ///
  /// Service tanpa atribut TXT `id` diabaikan: tanpa id stabil ia tidak
  /// bisa di-dedupe dengan jalur UDP dan akan jadi peer hantu dobel.
  /// Broadcast kita selalu memasang `id`, jadi peer aplikasi ini aman.
  Peer? _peerFromService(BonsoirService service) {
    final attrs = service.attributes;
    final id = attrs['id']?.trim() ?? '';
    if (id.isEmpty || id.length > Peer.maxIdLength) return null;
    if (service.port < 1 || service.port > 65535) return null;
    final host = _pickHost(service.hostAddresses) ??
        (service.hostname?.trim().isNotEmpty == true
            ? service.hostname!.trim()
            : null);
    if (host == null || host.length > Peer.maxHostLength) return null;

    var name = attrs['name']?.trim() ?? '';
    if (name.isEmpty) name = _stripServiceSuffix(service.name, id);
    if (name.isEmpty) name = service.name;

    return Peer(
      id: id,
      name: _truncate(name, Peer.maxNameLength),
      os: _truncate(attrs['os']?.trim() ?? 'unknown', 32),
      appVersion:
          _truncate(attrs['ver']?.trim() ?? attrs['appversion']?.trim() ?? 'unknown', 64),
      host: host,
      port: service.port,
      lastSeenMs: _nowMs(),
    );
  }

  String _stripServiceSuffix(String serviceName, String id) {
    final shortId = id.replaceAll(RegExp('[^A-Za-z0-9]'), '');
    final suffix = shortId.length > 8 ? shortId.substring(0, 8) : shortId;
    final tail = '-$suffix';
    if (suffix.isNotEmpty && serviceName.endsWith(tail)) {
      return serviceName.substring(0, serviceName.length - tail.length).trim();
    }
    return serviceName.trim();
  }

  /// Pilih alamat terbaik dari hostAddresses: IPv4 privat dulu, lalu IPv4
  /// lain, IPv6 global, terakhir link-local. Loopback dilewati total —
  /// registry menolaknya, jadi peer yang hanya melaporkan loopback
  /// memang tidak masuk. Linux/Avahi bisa melaporkan IPv6 link-local
  /// untuk service di host yang sama; alamat itu tidak boleh
  /// mengalahkan IPv4 LAN yang benar-benar bisa dihubungi.
  String? _pickHost(List<String> addresses) {
    String? best;
    var bestScore = 1 << 30;
    for (final raw in addresses) {
      final zoneIndex = raw.indexOf('%');
      final clean =
          (zoneIndex >= 0 ? raw.substring(0, zoneIndex) : raw).trim();
      if (clean.isEmpty || Peer.isLoopbackHost(clean)) continue;
      final parsed = InternetAddress.tryParse(clean);
      if (parsed == null || parsed.isLoopback) continue;
      final score = _addressScore(parsed);
      if (score < bestScore) {
        bestScore = score;
        best = clean;
      }
    }
    return best;
  }

  int _addressScore(InternetAddress address) {
    if (address.isLoopback) return 50;
    if (address.type == InternetAddressType.IPv4) {
      final parts = address.address.split('.').map(int.tryParse).toList();
      if (parts.length == 4 && parts.every((p) => p != null)) {
        final a = parts[0]!;
        final b = parts[1]!;
        final isPrivate = a == 10 ||
            (a == 172 && b >= 16 && b <= 31) ||
            (a == 192 && b == 168);
        if (isPrivate) return 0;
        if (a == 169 && b == 254) return 30; // link-local
        return 10;
      }
      return 10;
    }
    // IPv6: link-local fe80::/10 paling akhir sebelum loopback.
    if (address.address.toLowerCase().startsWith('fe8') ||
        address.address.toLowerCase().startsWith('fe9') ||
        address.address.toLowerCase().startsWith('fea') ||
        address.address.toLowerCase().startsWith('feb')) {
      return 40;
    }
    return 20;
  }

  // ---------------------------------------------------------------- util

  void _prune() {
    final nowMs = _nowMs();
    final removed = _registry.prune(nowMs);
    for (final change in removed) {
      _emit(change, emitPeers: false);
    }
    if (removed.isNotEmpty && !_peersController.isClosed) {
      _peersController.add(peers);
    }
    _lastUnicastReplyMs.removeWhere(
      (id, lastMs) => nowMs - lastMs > const Duration(minutes: 1).inMilliseconds,
    );
  }

  void _emit(PeerChange? change, {bool emitPeers = true}) {
    if (change == null) return;
    if (!_changesController.isClosed) _changesController.add(change);
    if (emitPeers && !_peersController.isClosed) {
      _peersController.add(peers);
    }
  }

  void _reportError(Object error, StackTrace stackTrace) {
    if (!_errorsController.isClosed) _errorsController.add(error);
    try {
      onError?.call(error, stackTrace);
    } catch (_) {
      // Callback error tidak boleh mematikan discovery.
    }
  }

  static int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  static String _truncate(String value, int maxLength) =>
      value.length <= maxLength ? value : value.substring(0, maxLength);
}
