import 'dart:convert';

import 'peer.dart';

/// Konstanta protokol discovery bersama (kontrak ARCHITECTURE.md).
abstract final class DiscoveryProtocol {
  /// Service type mDNS.
  static const String serviceType = '_lanmesh._tcp';

  /// Port UDP fallback (broadcast + multicast).
  static const int udpPort = 53318;

  /// Grup multicast untuk fallback UDP. Broadcast terbatas
  /// (255.255.255.255) tetap dikirim juga, karena sebagian jaringan
  /// memblokir salah satunya.
  static const String multicastGroup = '239.255.42.99';

  /// Peer dibuang setelah 10 detik tanpa heartbeat.
  static const Duration peerTimeout = Duration(seconds: 10);

  /// Interval announce UDP. Cukup sering untuk timeout 10 detik,
  /// cukup jarang untuk tidak membanjiri LAN.
  static const Duration announceInterval = Duration(milliseconds: 2500);

  /// Batas ukuran datagram yang diterima. Announce normal < 1 KiB;
  /// yang lebih besar dari ini pasti bukan announce kita.
  static const int maxDatagramBytes = 8192;

  /// Broadcast terbatas; selalu dikirim di samping broadcast per-subnet
  /// dan multicast, karena sebagian jaringan memblokir salah satunya.
  static const String limitedBroadcast = '255.255.255.255';

  /// Alamat broadcast subnet untuk alamat IPv4 interface [ipv4] dengan
  /// [prefixLength] (mis. `192.168.1.10` /24 → `192.168.1.255`).
  ///
  /// Mengembalikan null untuk input tidak valid dan untuk prefix yang
  /// tidak punya broadcast subnet yang berguna: /0 (hasilnya broadcast
  /// terbatas, sudah dikirim terpisah), /31 (point-to-point), dan /32
  /// (satu host). Fungsi murni supaya bisa di-unit-test tanpa interface
  /// jaringan sungguhan.
  static String? subnetBroadcastAddress(String ipv4, int prefixLength) {
    if (prefixLength < 1 || prefixLength > 30) return null;
    final parts = ipv4.trim().split('.');
    if (parts.length != 4) return null;
    var address = 0;
    for (final part in parts) {
      final octet = int.tryParse(part);
      if (octet == null || octet < 0 || octet > 255) return null;
      address = (address << 8) | octet;
    }
    final hostBits = 32 - prefixLength;
    final broadcast = address | ((1 << hostBits) - 1);
    return <int>[
      (broadcast >> 24) & 0xff,
      (broadcast >> 16) & 0xff,
      (broadcast >> 8) & 0xff,
      broadcast & 0xff,
    ].join('.');
  }
}

enum DiscoveryMessageType { announce, bye }

/// Pesan UDP discovery: `announce` membawa model [Peer] lengkap,
/// `bye` hanya membawa id saat aplikasi ditutup rapi.
class DiscoveryMessage {
  const DiscoveryMessage.announce(Peer this.peer)
      : type = DiscoveryMessageType.announce,
        id = null;

  const DiscoveryMessage.bye(String this.id)
      : type = DiscoveryMessageType.bye,
        peer = null;

  final DiscoveryMessageType type;
  final Peer? peer;
  final String? id;

  List<int> encode() {
    final Map<String, dynamic> json = switch (type) {
      DiscoveryMessageType.announce => <String, dynamic>{
          'type': 'announce',
          'peer': peer!.toJson(),
        },
      DiscoveryMessageType.bye => <String, dynamic>{
          'type': 'bye',
          'id': id,
        },
    };
    return utf8.encode(jsonEncode(json));
  }

  /// Decode datagram. Melempar [FormatException] untuk apa pun yang
  /// tidak sesuai kontrak; pemanggil wajib menangkapnya dan membuang
  /// datagram itu (LAN bisa berisi trafik apa saja).
  static DiscoveryMessage decode(List<int> bytes) {
    if (bytes.isEmpty || bytes.length > DiscoveryProtocol.maxDatagramBytes) {
      throw const FormatException('Ukuran datagram discovery tidak valid');
    }
    final Object? decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Pesan discovery harus objek JSON');
    }
    switch (decoded['type']) {
      case 'announce':
        final peerJson = decoded['peer'];
        if (peerJson is! Map<String, dynamic>) {
          throw const FormatException('announce.peer harus objek JSON');
        }
        return DiscoveryMessage.announce(Peer.fromJson(peerJson));
      case 'bye':
        final id = decoded['id'];
        if (id is! String || id.trim().isEmpty || id.length > Peer.maxIdLength) {
          throw const FormatException('bye.id tidak valid');
        }
        return DiscoveryMessage.bye(id.trim());
      default:
        throw FormatException('Tipe pesan discovery tidak dikenal: '
            '${decoded['type']}');
    }
  }
}
