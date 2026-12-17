// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../features/discovery/peer.dart';
import '../theme/mesh_theme.dart';

/// Status perangkat untuk tampilan.
enum PeerCardStatus {
  /// Sudah pairing: kiriman diterima otomatis + sinkron clipboard boleh.
  trusted,

  /// Belum pairing: kirim file tetap bisa, tapi penerima memutuskan
  /// lewat pop-up manual di perangkatnya.
  baru,

  /// Sedang ada transfer aktif dengan perangkat ini.
  transferring,
}

/// Kartu satu perangkat di daftar "Perangkat sekitar" (v0.2.8).
///
/// Perbaikan dari v0.2.7 (audit UX Aoi):
/// - Subjudul bahasa manusia ("Windows · Terpercaya — diterima
///   otomatis"), bukan `os · host:port`; alamat teknis pindah ke
///   tooltip avatar.
/// - Terpilih tidak hanya beda warna: ada ikon centang + label
///   "Tujuan" dan semantics terpilih.
/// - Pairing tombol berlabel teks "Pairing", bukan ikon rantai
///   tanpa label (README menyuruh menekan "Pairing").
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

  /// Pilih/batal pilih perangkat sebagai tujuan kirim.
  final VoidCallback? onTap;

  /// Mulai pairing; null = tombol tidak ditampilkan
  /// (sudah terpercaya / sedang transfer).
  final VoidCallback? onPairing;

  ({String label, IconData icon, Color Function(ColorScheme) color})
      get _badge => switch (status) {
            PeerCardStatus.trusted => (
                label: 'Terpercaya',
                icon: Icons.verified_user,
                color: (scheme) => scheme.primary,
              ),
            PeerCardStatus.baru => (
                label: 'Belum pairing',
                icon: Icons.person_add_alt,
                color: (scheme) => scheme.tertiary,
              ),
            PeerCardStatus.transferring => (
                label: 'Sedang transfer',
                icon: Icons.swap_vert,
                color: (scheme) => scheme.secondary,
              ),
          };

  String get _osLabel => switch (peer.os.toLowerCase()) {
        'windows' => 'Windows',
        'android' => 'Android',
        'linux' => 'Linux',
        'macos' => 'macOS',
        _ => peer.os,
      };

  /// Penjelasan satu baris apa arti status ini buat pengguna.
  String get _statusHint => switch (status) {
        PeerCardStatus.trusted => 'diterima otomatis',
        PeerCardStatus.baru => 'penerima menyetujui manual',
        PeerCardStatus.transferring => 'transfer sedang berjalan',
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final badge = _badge;
    final badgeColor = badge.color(scheme);
    return Semantics(
      button: true,
      selected: selected,
      label: '${peer.name}, $_osLabel, ${badge.label}'
          '${selected ? ', tujuan kirim terpilih' : ''}',
      child: Card(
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
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Tooltip(
                  message: '${peer.host}:${peer.port}',
                  child: CircleAvatar(
                    backgroundColor: badgeColor.withValues(alpha: 0.15),
                    child: Icon(
                      peer.os == 'android'
                          ? Icons.smartphone
                          : Icons.computer,
                      color: badgeColor,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              peer.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall,
                            ),
                          ),
                          if (selected) ...[
                            const SizedBox(width: 6),
                            Icon(Icons.check_circle,
                                size: 16, color: scheme.primary),
                            const SizedBox(width: 2),
                            Text(
                              'Tujuan',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: scheme.primary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$_osLabel · ${badge.label} — $_statusHint',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (onPairing != null)
                  OutlinedButton.icon(
                    onPressed: onPairing,
                    icon: const Icon(Icons.link, size: 16),
                    label: const Text('Pairing'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                    ),
                  )
                else
                  Chip(
                    avatar: Icon(badge.icon, size: 16, color: badgeColor),
                    label: Text(badge.label),
                    visualDensity: VisualDensity.compact,
                    side: BorderSide(
                        color: badgeColor.withValues(alpha: 0.5)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
