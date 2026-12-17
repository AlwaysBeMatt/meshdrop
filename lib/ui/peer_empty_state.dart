/// Empty state saat belum ada perangkat terlihat (Poin 5, Aoi;
/// v0.2.8 Hana: bedakan "sedang mencari" vs "memang belum ada").
///
/// Tidak bergantung pada controller/model apa pun — hanya callback
/// opsional untuk tombol "Cari lagi" dan flag [searching] saat
/// discovery/layanan lokal belum siap, supaya pengguna tidak
/// mengira daftar kosong berarti tidak ada perangkat sama sekali.
library;

// material_ui belum tersedia di SDK Flutter saat ini; pakai material.dart.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class PeerEmptyState extends StatelessWidget {
  const PeerEmptyState({super.key, this.onRefresh, this.searching = false});

  /// Dipanggil saat pengguna menekan "Cari lagi". Boleh null bila
  /// discovery berjalan otomatis tanpa pemicu manual.
  final VoidCallback? onRefresh;

  /// True saat aplikasi masih menyiapkan layanan/mencari perangkat:
  /// tampilkan indikator loading, bukan tips "tidak ada perangkat".
  final bool searching;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (searching)
            const SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(strokeWidth: 3),
            )
          else
            Icon(
              Icons.wifi_find,
              size: 40,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          const SizedBox(height: 12),
          Text(
            searching
                ? 'Mencari perangkat di jaringan lokal…'
                : 'Belum ada peer terlihat di jaringan lokal.',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          Text(
            searching
                ? 'Perangkat lain akan muncul di sini begitu terlihat. '
                    'Pastikan MeshDrop terbuka di perangkat tujuan dan '
                    'keduanya terhubung ke Wi-Fi yang sama.'
                : 'Pastikan kedua perangkat terhubung ke Wi-Fi yang sama '
                    'dan aplikasi MeshDrop terbuka di perangkat tujuan. '
                    'Di Windows, izinkan MeshDrop melewati Windows Firewall '
                    'saat diminta — tanpa izin itu perangkat lain tidak '
                    'bisa terlihat.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
          if (!searching && onRefresh != null) ...[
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
