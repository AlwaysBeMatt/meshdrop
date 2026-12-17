// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_file_drop_mesh/features/discovery/peer.dart';
import 'package:lan_file_drop_mesh/features/transfer/transfer_models.dart';
import 'package:lan_file_drop_mesh/ui/peer_empty_state.dart';
import 'package:lan_file_drop_mesh/ui/widgets/peer_card.dart';
import 'package:lan_file_drop_mesh/ui/widgets/transfer_progress_sheet.dart';

const _peer = Peer(
  id: 'peer-1',
  name: 'LAPTOP-MATT',
  os: 'windows',
  appVersion: '0.2.7',
  host: '192.168.1.10',
  port: 53317,
  lastSeenMs: 0,
);

TransferProgress _progress({
  TransferPhase phase = TransferPhase.transferring,
  TransferDirection direction = TransferDirection.sending,
  Object? error,
}) {
  return TransferProgress(
    direction: direction,
    phase: phase,
    sessionId: 'sesi-1',
    fileName: 'laporan.pdf',
    fileIndex: 1,
    fileCount: 5,
    fileBytes: 512,
    fileTotalBytes: 1024,
    overallBytes: 1536,
    overallTotalBytes: 3072,
    bytesPerSecond: 10 * 1024 * 1024,
    error: error,
  );
}

Widget _host(Widget child) =>
    MaterialApp(home: Scaffold(body: child));

void main() {
  group('PeerCard v0.2.8', () {
    testWidgets('subjudul bahasa manusia, tanpa host:port',
        (tester) async {
      await tester.pumpWidget(_host(PeerCard(
        peer: _peer,
        status: PeerCardStatus.trusted,
        selected: false,
        onTap: () {},
      )));
      expect(find.textContaining('Windows · Terpercaya'), findsOneWidget);
      expect(find.textContaining('192.168.1.10'), findsNothing);
    });

    testWidgets('terpilih ditandai label Tujuan, bukan hanya warna',
        (tester) async {
      await tester.pumpWidget(_host(PeerCard(
        peer: _peer,
        status: PeerCardStatus.trusted,
        selected: true,
        onTap: () {},
      )));
      expect(find.text('Tujuan'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
    });

    testWidgets('pairing tombol berlabel teks dan bisa ditekan',
        (tester) async {
      var pairing = false;
      await tester.pumpWidget(_host(PeerCard(
        peer: _peer,
        status: PeerCardStatus.baru,
        selected: false,
        onTap: () {},
        onPairing: () => pairing = true,
      )));
      expect(find.text('Pairing'), findsOneWidget);
      expect(find.textContaining('Belum pairing'), findsOneWidget);
      await tester.tap(find.text('Pairing'));
      expect(pairing, isTrue);
    });
  });

  group('TransferProgressSheet v0.2.8', () {
    testWidgets('menampilkan persen, file x dari y, dan nama tujuan',
        (tester) async {
      await tester.pumpWidget(_host(TransferProgressSheet(
        progress: _progress(),
        peerName: 'LAPTOP-MATT',
        onCancel: () {},
      )));
      expect(find.text('50%'), findsOneWidget);
      expect(find.textContaining('file 2 dari 5'), findsOneWidget);
      expect(find.textContaining('ke LAPTOP-MATT'), findsOneWidget);
      // Saat berjalan tidak ada tombol tutup.
      expect(find.byIcon(Icons.close), findsNothing);
    });

    testWidgets('selesai menerima: ada tutup + buka folder',
        (tester) async {
      var dismissed = false;
      var opened = false;
      await tester.pumpWidget(_host(TransferProgressSheet(
        progress: _progress(
          phase: TransferPhase.sessionDone,
          direction: TransferDirection.receiving,
        ),
        onDismiss: () => dismissed = true,
        onOpenFolder: () => opened = true,
      )));
      await tester.tap(find.text('Buka folder terima'));
      expect(opened, isTrue);
      await tester.tap(find.byIcon(Icons.close));
      expect(dismissed, isTrue);
    });

    testWidgets('gagal: error manusiawi, bukan exception mentah',
        (tester) async {
      await tester.pumpWidget(_host(TransferProgressSheet(
        progress: _progress(
          phase: TransferPhase.failed,
          error: Exception('cannot reach peer 192.168.1.10:53317'),
        ),
        onDismiss: () {},
      )));
      expect(find.textContaining('Koneksi ke perangkat tujuan terputus'),
          findsOneWidget);
      expect(find.textContaining('192.168.1.10'), findsNothing);
    });
  });

  group('PeerEmptyState v0.2.8', () {
    testWidgets('searching menampilkan indikator mencari', (tester) async {
      await tester.pumpWidget(_host(const PeerEmptyState(searching: true)));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.textContaining('Mencari perangkat'), findsOneWidget);
    });

    testWidgets('tidak searching menampilkan tips firewall',
        (tester) async {
      await tester.pumpWidget(_host(const PeerEmptyState()));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.textContaining('Belum ada peer'), findsOneWidget);
    });
  });
}
