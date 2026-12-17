// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/errors/user_error_message.dart';
import '../../features/transfer/transfer_models.dart';
import '../theme/mesh_theme.dart';

/// Panel progres transfer (v0.2.8): arah + nama file + persen,
/// file ke-x dari y, kecepatan MB/s, ETA, dan aksi sesuai fase.
///
/// Perbaikan dari v0.2.7 (audit UX Aoi):
/// - Persen angka + "file 2 dari 5" tampil, bukan hanya bar.
/// - Fase selesai/gagal punya tombol tutup ([onDismiss]) — panel
///   tidak lagi menempel selamanya menutupi daftar.
/// - Selesai menerima punya tombol "Buka folder" ([onOpenFolder])
///   bila pemanggil menyediakannya.
/// - Error ditampilkan lewat [userErrorMessage], bukan string
///   exception mentah.
///
/// Murni tampilan dari [TransferProgress] terakhir controller.
/// [onCancel] null = tombol batal tidak ditampilkan; controller
/// hanya bisa membatalkan kirim keluar, transfer masuk belum punya
/// jalur batal — pemanggil wajib mengosongkan [onCancel] untuk arah
/// menerima, jangan menampilkan tombol yang tidak bekerja.
class TransferProgressSheet extends StatelessWidget {
  const TransferProgressSheet({
    super.key,
    required this.progress,
    this.peerName,
    this.onCancel,
    this.onDismiss,
    this.onOpenFolder,
  });

  final TransferProgress progress;

  /// Nama perangkat lawan bila pemanggil tahu (kirim keluar:
  /// perangkat terpilih). Null = tidak ditampilkan.
  final String? peerName;

  final VoidCallback? onCancel;

  /// Tutup panel; hanya ditawarkan pada fase akhir
  /// (selesai/gagal), tidak saat transfer berjalan.
  final VoidCallback? onDismiss;

  /// Buka folder terima; hanya ditawarkan setelah menerima selesai.
  final VoidCallback? onOpenFolder;

  bool get _isActive =>
      progress.phase == TransferPhase.offering ||
      progress.phase == TransferPhase.transferring;

  bool get _isDone =>
      progress.phase == TransferPhase.sessionDone ||
      progress.phase == TransferPhase.fileDone;

  /// Fase benar-benar akhir sesi. `fileDone` BUKAN terminal: pada
  /// sesi banyak file fase itu muncul di tengah, jadi tombol tutup /
  /// buka folder hanya ditawarkan di sini.
  bool get _isTerminal =>
      progress.phase == TransferPhase.sessionDone ||
      progress.phase == TransferPhase.failed;

  bool get _isFailed => progress.phase == TransferPhase.failed;

  String get _phaseLabel => switch (progress.phase) {
        TransferPhase.offering => 'menunggu persetujuan',
        TransferPhase.transferring => 'berjalan',
        TransferPhase.fileDone => 'file selesai',
        TransferPhase.sessionDone => 'selesai',
        TransferPhase.failed => 'gagal',
      };

  String _etaLabel() {
    final eta = progress.eta;
    if (eta == null) return 'sisa waktu belum diketahui';
    if (eta == Duration.zero) return 'hampir selesai';
    if (eta.inMinutes >= 1) {
      return 'sisa ±${eta.inMinutes} mnt ${eta.inSeconds % 60} dtk';
    }
    return 'sisa ±${eta.inSeconds} dtk';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final sending = progress.direction == TransferDirection.sending;
    final fraction = progress.overallFraction;
    final percent =
        fraction == null ? null : (fraction * 100).round().clamp(0, 100);
    final titleIcon = _isFailed
        ? Icons.error_outline
        : _isDone
            ? Icons.check_circle_outline
            : sending
                ? Icons.upload
                : Icons.download;
    final titleColor = _isFailed
        ? scheme.error
        : _isDone
            ? scheme.primary
            : scheme.onSurface;
    return Card(
      color: scheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(titleIcon, size: 20, color: titleColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${sending ? 'Mengirim' : 'Menerima'} '
                    '${progress.fileName} — $_phaseLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (percent != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Text(
                      '$percent%',
                      style: theme.textTheme.titleSmall
                          ?.copyWith(color: titleColor),
                    ),
                  ),
                if (_isActive && onCancel != null)
                  IconButton(
                    icon: const Icon(Icons.cancel),
                    tooltip: 'Batalkan transfer',
                    onPressed: onCancel,
                  ),
                if (_isTerminal && onDismiss != null)
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Tutup panel progres',
                    onPressed: onDismiss,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Semantics(
              label: percent == null
                  ? 'Progres transfer'
                  : 'Progres transfer $percent persen',
              child: LinearProgressIndicator(
                value: fraction,
                color: _isFailed ? scheme.error : null,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              [
                if (peerName != null)
                  sending ? 'ke $peerName' : 'dari $peerName',
                if (progress.fileCount > 1)
                  'file ${progress.fileIndex + 1} dari '
                      '${progress.fileCount}',
                '${formatBytes(progress.overallBytes)} / '
                    '${formatBytes(progress.overallTotalBytes)}',
                if (_isActive)
                  '${progress.megabytesPerSecond.toStringAsFixed(1)} MB/s',
                if (_isActive) _etaLabel(),
              ].join(' · '),
              style: theme.textTheme.bodySmall,
            ),
            if (_isFailed && progress.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  userErrorMessage(progress.error!,
                      action: sending ? 'mengirim' : 'menerima'),
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.error),
                ),
              ),
            if (progress.phase == TransferPhase.sessionDone &&
                !sending &&
                onOpenFolder != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: OutlinedButton.icon(
                  onPressed: onOpenFolder,
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                  label: const Text('Buka folder terima'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
