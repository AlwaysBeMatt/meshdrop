import 'discovery_message.dart';
import 'peer.dart';

/// Dari jalur mana sebuah peer terakhir terlihat.
enum PeerSource { mdns, udp }

enum PeerChangeKind { joined, updated, left }

class PeerChange {
  const PeerChange(this.kind, this.peer);

  final PeerChangeKind kind;
  final Peer peer;

  @override
  String toString() => 'PeerChange($kind, ${peer.id})';
}

class _Entry {
  _Entry(this.peer, {required this.mdnsPresent, required this.lastUdpSeenMs});

  Peer peer;

  /// True selama service mDNS peer ini masih ter-resolve dan belum lost.
  /// mDNS tidak punya heartbeat berkala seperti UDP announce, jadi peer
  /// yang hanya terlihat lewat mDNS tidak boleh kedaluwarsa hanya karena
  /// 10 detik berlalu — ia hilang lewat event lost / pesan bye.
  bool mdnsPresent;

  /// Terakhir terlihat lewat UDP (null bila belum pernah).
  int? lastUdpSeenMs;
}

/// Registry peer murni (tanpa socket/plugin) supaya logika expiry bisa
/// di-unit-test. [PeerDiscoveryService] yang memberi makan registry ini
/// dari mDNS dan UDP.
///
/// Aturan expiry (kontrak: offline setelah 10 detik tanpa heartbeat):
/// - Peer yang masih hadir di mDNS dipertahankan; event lost mDNS atau
///   pesan `bye` yang mengeluarkannya.
/// - Peer yang hanya dari UDP dibuang bila announce terakhir > timeout.
/// - Event lost mDNS tidak langsung membuang peer yang heartbeat UDP-nya
///   masih segar (menghindari flicker di UI); ia akan kedaluwarsa sendiri
///   bila UDP-nya juga berhenti.
class PeerRegistry {
  PeerRegistry({
    this.timeout = DiscoveryProtocol.peerTimeout,
    this.maxPeers = 256,
  });

  final Duration timeout;

  /// Batas jumlah peer untuk menahan banjir announce palsu di LAN.
  /// Peer yang sudah dikenal tetap bisa update melewati batas ini.
  final int maxPeers;

  final Map<String, _Entry> _entries = <String, _Entry>{};

  List<Peer> get peers {
    final list = _entries.values.map((e) => e.peer).toList()
      ..sort((a, b) {
        final byName = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return byName != 0 ? byName : a.id.compareTo(b.id);
      });
    return List<Peer>.unmodifiable(list);
  }

  Peer? operator [](String id) => _entries[id]?.peer;

  bool get isEmpty => _entries.isEmpty;

  /// Masukkan/perbarui peer dari [source] pada waktu [nowMs] (jam penerima).
  ///
  /// Mengembalikan [PeerChange] bila ada perubahan material (peer baru
  /// atau field berubah), null bila ini cuma heartbeat biasa / ditolak
  /// karena registry penuh.
  ///
  /// Field dari UDP dianggap paling otoritatif (host-nya alamat pengirim
  /// datagram, nama/OS/versi utuh). Bila peer yang sama masih segar dari
  /// UDP, update mDNS hanya memperbarui kehadiran + port, tidak menimpa
  /// nama/host — TXT record mDNS bisa ternormalisasi dan akan membuat
  /// field bolak-balik berubah tiap announce.
  PeerChange? upsert(Peer incoming, PeerSource source, int nowMs) {
    // Host kosong tidak bisa dihubungi; host loopback menunjuk perangkat
    // ini sendiri, bukan pengirim — keduanya ditolak, bukan cuma diberi
    // skor terburuk saat pemilihan alamat.
    if (incoming.host.isEmpty || Peer.isLoopbackHost(incoming.host)) {
      return null;
    }
    final seen = incoming.copyWith(lastSeenMs: nowMs);
    final existing = _entries[seen.id];

    if (existing == null) {
      if (_entries.length >= maxPeers) return null;
      _entries[seen.id] = _Entry(
        seen,
        mdnsPresent: source == PeerSource.mdns,
        lastUdpSeenMs: source == PeerSource.udp ? nowMs : null,
      );
      return PeerChange(PeerChangeKind.joined, seen);
    }

    final udpFresh = existing.lastUdpSeenMs != null &&
        nowMs - existing.lastUdpSeenMs! <= timeout.inMilliseconds;

    final Peer merged;
    if (source == PeerSource.mdns && udpFresh) {
      merged = existing.peer.copyWith(port: seen.port, lastSeenMs: nowMs);
    } else {
      merged = seen;
    }

    if (source == PeerSource.mdns) existing.mdnsPresent = true;
    if (source == PeerSource.udp) existing.lastUdpSeenMs = nowMs;

    final changed = !existing.peer.sameMaterialFields(merged);
    existing.peer = merged;
    return changed ? PeerChange(PeerChangeKind.updated, merged) : null;
  }

  /// Service mDNS peer hilang. Mengembalikan change `left` hanya bila
  /// peer benar-benar dikeluarkan (heartbeat UDP-nya juga sudah basi).
  PeerChange? markMdnsLost(String id, int nowMs) {
    final entry = _entries[id];
    if (entry == null) return null;
    entry.mdnsPresent = false;
    if (_isExpired(entry, nowMs)) {
      _entries.remove(id);
      return PeerChange(PeerChangeKind.left, entry.peer);
    }
    return null;
  }

  /// Keluarkan peer sekarang juga (pesan `bye` / shutdown).
  PeerChange? remove(String id) {
    final entry = _entries.remove(id);
    return entry == null ? null : PeerChange(PeerChangeKind.left, entry.peer);
  }

  /// Buang semua peer yang kedaluwarsa pada [nowMs].
  List<PeerChange> prune(int nowMs) {
    final removed = <PeerChange>[];
    _entries.removeWhere((id, entry) {
      if (_isExpired(entry, nowMs)) {
        removed.add(PeerChange(PeerChangeKind.left, entry.peer));
        return true;
      }
      return false;
    });
    return removed;
  }

  void clear() => _entries.clear();

  bool _isExpired(_Entry entry, int nowMs) {
    if (entry.mdnsPresent) return false;
    return nowMs - entry.peer.lastSeenMs > timeout.inMilliseconds;
  }
}
