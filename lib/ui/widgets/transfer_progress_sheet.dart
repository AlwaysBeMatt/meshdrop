// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../features/transfer/transfer_models.dart';
import '../theme/mesh_theme.dart';

/// Panel/floating bar progres transfer real-time (Poin 2):
/// kecepatan MB/s, sisa waktu (ETA), dan tombol batal.
///
/// Murni tampilan dari [TransferProgress] terakhir controller.
/// [onCancel] null = tombol batal tidak ditampilkan; saat ini
/// controller hanya bisa membatalkan kirim keluar
/// (`TransferCancelToken`), transfer masuk belum punya jalur batal —
/// pemanggil wajib mengosongkan [onCancel] untuk arah menerima,
/// jangan menampilkan tombol yang tidak bekerja.
class TransferProgressSheet extends StatelessWidget {
  const TransferProgressSheet({
    super.key,
    required this.progress,
    this.onCancel,
  });

  final TransferProgress progress;
  final VoidCallback? onCancel;

  bool get _isActive =>
      progress.phase == TransferPhase.offering ||
      progress.phase == TransferPhase.transferring;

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
    final scheme = Theme.of(context).colorScheme;
    final sending = progress.direction == TransferDirection.sending;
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
                Icon(sending ? Icons.upload : Icons.download, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${sending ? 'Mengirim' : 'Menerima'} '
                    '${progress.fileName} — $_phaseLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (_isActive && onCancel != null)
                  IconButton(
                    icon: const Icon(Icons.cancel),
                    tooltip: 'Batalkan transfer',
                    onPressed: onCancel,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: progress.overallFraction),
            const SizedBox(height: 6),
            Text(
              '${formatBytes(progress.overallBytes)} / '
              '${formatBytes(progress.overallTotalBytes)} · '
              '${progress.megabytesPerSecond.toStringAsFixed(1)} MB/s · '
              '${_etaLabel()}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (progress.phase == TransferPhase.failed &&
                progress.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${progress.error}',
                  style: TextStyle(color: scheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
