/// Empty state saat belum ada peer terlihat (Poin 5, Aoi).
///
/// Widget terpisah sesuai arahan Raphael: tinggal dipasang di
/// `home_screen.dart` Hana saat `peers.isEmpty`, tanpa menunggu
/// struktur UI selesai. Tidak bergantung pada controller/model apa
/// pun — hanya callback opsional untuk tombol "Cari lagi".
///
/// Cara pasang:
/// ```dart
/// import 'peer_empty_state.dart'; // sesuaikan path relatif
///
/// if (peers.isEmpty)
///   PeerEmptyState(onRefresh: controller.refreshDiscovery)
/// ```
library;

// material_ui belum tersedia di SDK Flutter saat ini; pakai material.dart.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class PeerEmptyState extends StatelessWidget {
  const PeerEmptyState({super.key, this.onRefresh});

  /// Dipanggil saat pengguna menekan "Cari lagi". Boleh null bila
  /// discovery berjalan otomatis tanpa pemicu manual.
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.wifi_find,
            size: 40,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 12),
          Text(
            'Belum ada peer terlihat di jaringan lokal.',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          Text(
            'Pastikan kedua perangkat terhubung ke Wi-Fi yang sama '
            'dan aplikasi MeshDrop terbuka di perangkat tujuan. '
            'Di Windows, izinkan MeshDrop melewati Windows Firewall '
            'saat diminta — tanpa izin itu perangkat lain tidak '
            'bisa terlihat.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (onRefresh != null) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh),
              label: const Text('Cari lagi'),
            ),
          ],
        ],
      ),
    );
  }
}
