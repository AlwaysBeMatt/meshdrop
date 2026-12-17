// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// Sesuaikan path paket bila nama paket berubah saat rebranding (Poin 1).
import 'package:lan_file_drop_mesh/ui/peer_empty_state.dart';
import 'package:lan_file_drop_mesh/ui/trusted_device_tile.dart';

void main() {
  testWidgets('PeerEmptyState menampilkan tips Wi-Fi + firewall',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: PeerEmptyState())),
    );
    expect(find.textContaining('Belum ada peer'), findsOneWidget);
    expect(find.textContaining('Wi-Fi yang sama'), findsOneWidget);
    expect(find.textContaining('Windows Firewall'), findsOneWidget);
    // Tanpa onRefresh tidak ada tombol.
    expect(find.text('Cari lagi'), findsNothing);
  });

  testWidgets('PeerEmptyState tombol Cari lagi memanggil onRefresh',
      (tester) async {
    var refreshed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PeerEmptyState(onRefresh: () => refreshed = true),
        ),
      ),
    );
    await tester.tap(find.text('Cari lagi'));
    expect(refreshed, isTrue);
  });

  test('shortFingerprint memotong tengah fingerprint kanonis', () {
    const fingerprint =
        'ab12cd34ef56000000000000000000000000000000000000000000009a78bc90';
    expect(shortFingerprint(fingerprint), 'ab12 cd34 … 9a78 bc90');
  });

  testWidgets('cabut trusted butuh konfirmasi dialog dulu',
      (tester) async {
    var revoked = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TrustedDeviceTile(
            name: 'Laptop Matt',
            fingerprint:
                'ab12cd34ef56000000000000000000000000000000000000000000009a78bc90',
            onRevoke: () => revoked = true,
          ),
        ),
      ),
    );
    // Fingerprint tampil pendek, bukan 64 hex penuh.
    expect(find.text('ab12 cd34 … 9a78 bc90'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.link_off));
    await tester.pumpAndSettle();
    expect(find.text('Cabut kepercayaan Laptop Matt?'), findsOneWidget);
    expect(revoked, isFalse);

    await tester.tap(find.text('Batal'));
    await tester.pumpAndSettle();
    expect(revoked, isFalse);

    await tester.tap(find.byIcon(Icons.link_off));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cabut'));
    await tester.pumpAndSettle();
    expect(revoked, isTrue);
  });
}
