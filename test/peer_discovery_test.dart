import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

// Sesuaikan path ini dengan nama package final / posisi file test.
// Asumsi: test ini di test/discovery/, modul di lib/features/discovery/.
import 'package:lan_file_drop_mesh/features/discovery/discovery_message.dart';
import 'package:lan_file_drop_mesh/features/discovery/peer.dart';
import 'package:lan_file_drop_mesh/features/discovery/peer_discovery_service.dart';
import 'package:lan_file_drop_mesh/features/discovery/peer_registry.dart';

Peer makePeer({
  String id = 'peer-1',
  String name = 'Laptop Matt',
  String host = '192.168.1.10',
  int port = 54321,
  int lastSeenMs = 0,
}) {
  return Peer(
    id: id,
    name: name,
    os: 'windows',
    appVersion: '0.1.0',
    host: host,
    port: port,
    lastSeenMs: lastSeenMs,
  );
}

void main() {
  group('Peer', () {
    test('JSON roundtrip sesuai kontrak', () {
      final peer = makePeer(lastSeenMs: 1234);
      final restored = Peer.fromJson(
        jsonDecode(jsonEncode(peer.toJson())) as Map<String, dynamic>,
      );
      expect(restored, peer);
      expect(restored.baseUri.toString(), 'https://192.168.1.10:54321');
    });

    test('port tidak valid ditolak', () {
      final json = makePeer().toJson()..['port'] = 0;
      expect(() => Peer.fromJson(json), throwsFormatException);
    });

    test('baseUri membuang zone id IPv6', () {
      final peer = makePeer(host: 'fe80::1%eth0');
      expect(peer.baseUri.host, 'fe80::1');
    });
  });

  group('DiscoveryMessage', () {
    test('announce encode/decode', () {
      final message = DiscoveryMessage.decode(
        DiscoveryMessage.announce(makePeer()).encode(),
      );
      expect(message.type, DiscoveryMessageType.announce);
      expect(message.peer!.id, 'peer-1');
    });

    test('bye encode/decode', () {
      final message =
          DiscoveryMessage.decode(const DiscoveryMessage.bye('peer-9').encode());
      expect(message.type, DiscoveryMessageType.bye);
      expect(message.id, 'peer-9');
    });

    test('datagram rusak / kegedean ditolak', () {
      expect(
        () => DiscoveryMessage.decode(utf8.encode('bukan json')),
        throwsFormatException,
      );
      expect(
        () => DiscoveryMessage.decode(
          List<int>.filled(DiscoveryProtocol.maxDatagramBytes + 1, 65),
        ),
        throwsFormatException,
      );
      expect(
        () => DiscoveryMessage.decode(
          utf8.encode('{"type":"announce","peer":{"id":"x"}}'),
        ),
        throwsFormatException,
      );
    });
  });

  group('PeerRegistry', () {
    test('peer UDP kedaluwarsa setelah 10 detik tanpa heartbeat', () {
      final registry = PeerRegistry();
      final joined = registry.upsert(makePeer(), PeerSource.udp, 1000);
      expect(joined!.kind, PeerChangeKind.joined);

      // Heartbeat biasa: tidak ada perubahan material.
      expect(registry.upsert(makePeer(), PeerSource.udp, 3500), isNull);
      expect(registry.prune(3500 + 10000), isEmpty);
      final removed = registry.prune(3500 + 10001);
      expect(removed.single.kind, PeerChangeKind.left);
      expect(registry.peers, isEmpty);
    });

    test('peer mDNS tidak kedaluwarsa oleh waktu, hilang saat lost', () {
      final registry = PeerRegistry();
      registry.upsert(makePeer(), PeerSource.mdns, 0);
      expect(registry.prune(60000), isEmpty);
      final left = registry.markMdnsLost('peer-1', 60000);
      expect(left!.kind, PeerChangeKind.left);
      expect(registry.peers, isEmpty);
    });

    test('lost mDNS tidak membuang peer yang UDP-nya masih segar', () {
      final registry = PeerRegistry();
      registry.upsert(makePeer(), PeerSource.mdns, 0);
      registry.upsert(makePeer(), PeerSource.udp, 5000);
      expect(registry.markMdnsLost('peer-1', 6000), isNull);
      expect(registry.peers, hasLength(1));
      // Setelah UDP ikut basi, prune membuangnya.
      expect(registry.prune(5000 + 10001), hasLength(1));
    });

    test('update mDNS tidak menimpa nama/host dari UDP yang segar', () {
      final registry = PeerRegistry();
      registry.upsert(makePeer(name: 'Nama Asli'), PeerSource.udp, 0);
      final change = registry.upsert(
        makePeer(name: 'nama-ternormalisasi', host: 'fe80::5', port: 9999),
        PeerSource.mdns,
        1000,
      );
      // Port berubah = perubahan material, nama/host tetap dari UDP.
      expect(change!.kind, PeerChangeKind.updated);
      expect(registry['peer-1']!.name, 'Nama Asli');
      expect(registry['peer-1']!.host, '192.168.1.10');
      expect(registry['peer-1']!.port, 9999);
    });

    test('bye (remove) langsung mengeluarkan peer', () {
      final registry = PeerRegistry();
      registry.upsert(makePeer(), PeerSource.mdns, 0);
      expect(registry.remove('peer-1')!.kind, PeerChangeKind.left);
      expect(registry.remove('peer-1'), isNull);
    });

    test('registry penuh menolak peer baru, peer lama tetap bisa update',
        () {
      final registry = PeerRegistry(maxPeers: 1);
      registry.upsert(makePeer(id: 'a'), PeerSource.udp, 0);
      expect(
        registry.upsert(makePeer(id: 'b'), PeerSource.udp, 0),
        isNull,
      );
      expect(registry.peers, hasLength(1));
      final update = registry.upsert(
        makePeer(id: 'a', port: 1111),
        PeerSource.udp,
        1000,
      );
      expect(update!.kind, PeerChangeKind.updated);
    });

    test('peer tanpa host ditolak registry', () {
      final registry = PeerRegistry();
      expect(
        registry.upsert(makePeer(host: ''), PeerSource.udp, 0),
        isNull,
      );
    });

    test('peer dengan host loopback ditolak registry', () {
      final registry = PeerRegistry();
      for (final host in <String>[
        '127.0.0.1',
        '127.5.0.9',
        '::1',
        '[::1]',
        'localhost',
      ]) {
        expect(
          registry.upsert(makePeer(host: host), PeerSource.udp, 0),
          isNull,
          reason: host,
        );
        expect(
          registry.upsert(makePeer(host: host), PeerSource.mdns, 0),
          isNull,
          reason: host,
        );
      }
      expect(registry.peers, isEmpty);
      // Update loopback tidak menimpa peer sah yang sudah dikenal.
      registry.upsert(makePeer(), PeerSource.udp, 0);
      expect(
        registry.upsert(makePeer(host: '127.0.0.1'), PeerSource.mdns, 1000),
        isNull,
      );
      expect(registry['peer-1']!.host, '192.168.1.10');
    });
  });

  group('DiscoveryProtocol.subnetBroadcastAddress', () {
    test('broadcast per-subnet dari alamat + prefix interface', () {
      expect(
        DiscoveryProtocol.subnetBroadcastAddress('192.168.1.10', 24),
        '192.168.1.255',
      );
      expect(
        DiscoveryProtocol.subnetBroadcastAddress('10.20.30.40', 16),
        '10.20.255.255',
      );
      expect(
        DiscoveryProtocol.subnetBroadcastAddress('172.16.5.130', 25),
        '172.16.5.255',
      );
      expect(
        DiscoveryProtocol.subnetBroadcastAddress('192.168.1.10', 30),
        '192.168.1.11',
      );
    });

    test('prefix tanpa broadcast subnet / input rusak -> null', () {
      expect(DiscoveryProtocol.subnetBroadcastAddress('192.168.1.10', 0),
          isNull);
      expect(DiscoveryProtocol.subnetBroadcastAddress('192.168.1.10', 31),
          isNull);
      expect(DiscoveryProtocol.subnetBroadcastAddress('192.168.1.10', 32),
          isNull);
      expect(DiscoveryProtocol.subnetBroadcastAddress('bukan-ip', 24),
          isNull);
      expect(
          DiscoveryProtocol.subnetBroadcastAddress('192.168.1.999', 24),
          isNull);
    });
  });

  group('PeerDiscoveryService validasi localPeer', () {
    test('konstruktor menolak port 0 dan nama kosong', () {
      expect(
        () => PeerDiscoveryService(localPeer: makePeer(port: 0)),
        throwsArgumentError,
      );
      expect(
        () => PeerDiscoveryService(localPeer: makePeer(name: '   ')),
        throwsArgumentError,
      );
    });

    test('updateLocalPeer lewat validasi yang sama', () async {
      final service = PeerDiscoveryService(localPeer: makePeer());
      await expectLater(
        service.updateLocalPeer(makePeer(port: 0)),
        throwsArgumentError,
      );
      await expectLater(
        service.updateLocalPeer(makePeer(name: '')),
        throwsArgumentError,
      );
      // Yang ditolak tidak mengubah peer lokal; update sah tetap jalan
      // walau service belum start.
      expect(service.localPeer.port, 54321);
      await service.updateLocalPeer(makePeer(port: 60000));
      expect(service.localPeer.port, 60000);
      await service.dispose();
    });
  });
}
