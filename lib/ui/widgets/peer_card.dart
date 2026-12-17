// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../features/discovery/peer.dart';
import '../theme/mesh_theme.dart';

/// Status peer untuk tampilan (Poin 2: Trusted / Baru / Sedang Transfer).
enum PeerCardStatus {
  /// Sudah pairing: auto-accept + clipboard mesh boleh.
  trusted,

  /// Belum pairing: kirim file tetap bisa, tapi penerima memutuskan
  /// lewat pop-up manual di perangkatnya.
  baru,

  /// Sedang ada transfer aktif dengan peer ini.
  transferring,
}

/// Kartu satu perangkat di panel daftar peer (menggantikan chip radar
/// `_PeerChip` di `app.dart` v0.2.5).
///
/// Widget ini murni tampilan: status dihitung pemanggil dari
/// controller (`isTrustedPeer`, progres aktif), aksi diteruskan lewat
/// callback. Tidak ada `setState` dan tidak membaca controller.
class PeerCard extends StatelessWidget {
  const PeerCard({
    super.key,
    required this.peer,
    required this.status,
    required this.selected,
    required this.onTap,
    this.onPairing,
  });

  final Peer peer;
  final PeerCardStatus status;
  final bool selected;

  /// Pilih/batal pilih peer sebagai tujuan kirim.
  final VoidCallback? onTap;

  /// Mulai pairing; null = tombol tidak ditampilkan
  /// (sudah trusted / sedang transfer).
  final VoidCallback? onPairing;

  ({String label, IconData icon, Color Function(ColorScheme) color})
      get _badge => switch (status) {
            PeerCardStatus.trusted => (
                label: 'Trusted',
                icon: Icons.verified_user,
                color: (scheme) => scheme.primary,
              ),
            PeerCardStatus.baru => (
                label: 'Baru',
                icon: Icons.person_add_alt,
                color: (scheme) => scheme.tertiary,
              ),
            PeerCardStatus.transferring => (
                label: 'Sedang Transfer',
                icon: Icons.swap_vert,
                color: (scheme) => scheme.secondary,
              ),
          };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final badge = _badge;
    final badgeColor = badge.color(scheme);
    return Card(
      color: selected ? scheme.primaryContainer : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(MeshTheme.cardRadius),
        side: BorderSide(
          color: selected ? scheme.primary : scheme.outlineVariant,
          width: selected ? 2 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(MeshTheme.cardRadius),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: badgeColor.withValues(alpha: 0.15),
                child: Icon(
                  peer.os == 'android' ? Icons.smartphone : Icons.computer,
                  color: badgeColor,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      peer.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '${peer.os} · ${peer.host}:${peer.port}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Chip(
                avatar: Icon(badge.icon, size: 16, color: badgeColor),
                label: Text(badge.label),
                visualDensity: VisualDensity.compact,
                side: BorderSide(color: badgeColor.withValues(alpha: 0.5)),
              ),
              if (onPairing != null)
                IconButton(
                  icon: const Icon(Icons.link),
                  tooltip: 'Pairing dengan ${peer.name}',
                  onPressed: onPairing,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
