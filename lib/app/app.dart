import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
// material_ui belum tersedia di SDK Flutter saat ini; pakai material.dart.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../core/platform/drop_target_widget.dart';
import '../features/discovery/peer.dart';
import '../features/transfer/transfer_models.dart';
import 'app_controller.dart';

final appControllerProvider = Provider<AppController>((ref) {
  final controller = AppController();
  ref.onDispose(controller.dispose);
  return controller;
});

class LanMeshApp extends ConsumerWidget {
  const LanMeshApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    return MaterialApp(
      title: 'LAN File Drop & Clipboard Mesh',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0D9488),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: HomePage(controller: controller),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.controller});

  final AppController controller;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  bool _dragging = false;
  TransferOffer? _dialogOffer;

  AppController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_maybeShowOfferDialog);
    controller.start();
  }

  @override
  void dispose() {
    controller.removeListener(_maybeShowOfferDialog);
    super.dispose();
  }

  void _maybeShowOfferDialog() {
    final offer = controller.pendingOffer;
    if (offer == null || identical(offer, _dialogOffer) || !mounted) return;
    _dialogOffer = offer;
    final totalBytes = offer.files.fold<int>(
      0,
      (sum, file) => sum + (file.size > 0 ? file.size : 0),
    );
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text('${offer.fromName} mau mengirim file'),
        content: Text(
          'Perangkat asing (belum pairing). Fingerprint:\n'
          '${offer.fromFingerprint}\n\n'
          '${offer.files.length} file (${_formatBytes(totalBytes)}):\n'
          '${offer.files.take(8).map((f) => '• ${f.name}').join('\n')}'
          '${offer.files.length > 8 ? '\n• …dan ${offer.files.length - 8} lainnya' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () {
              controller.answerOffer(false);
              Navigator.of(dialogContext).pop();
            },
            child: const Text('Tolak'),
          ),
          FilledButton(
            onPressed: () {
              controller.answerOffer(true);
              Navigator.of(dialogContext).pop();
            },
            child: const Text('Terima'),
          ),
        ],
      ),
    ).whenComplete(() => _dialogOffer = null);
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Future<void> _startPairing(Peer peer) async {
    try {
      await controller.requestPairing(peer);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Pairing gagal dimulai: $error')));
      }
      return;
    }
    if (!mounted || !controller.hasOutgoingPairing) return;
    final codeController = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Kode pairing ${peer.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Baca kode 6 digit di layar ${peer.name}, '
                'lalu masukkan di sini.'),
            const SizedBox(height: 12),
            TextField(
              controller: codeController,
              keyboardType: TextInputType.number,
              maxLength: 6,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Kode 6 digit'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(codeController.text),
            child: const Text('Pairing'),
          ),
        ],
      ),
    );
    if (code == null || code.trim().isEmpty) {
      controller.cancelOutgoingPairing();
      return;
    }
    try {
      await controller.completeOutgoingPairing(code);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${peer.name} sekarang trusted.')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Pairing gagal: $error')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final progress = controller.lastProgress;
        return Scaffold(
          appBar: AppBar(
            title: const Text('LAN File Drop & Clipboard Mesh'),
            actions: [
              Row(
                children: [
                  const Text('Live Clipboard Mesh'),
                  Switch(
                    value: controller.clipboardEnabled,
                    onChanged: controller.setClipboardEnabled,
                  ),
                ],
              ),
            ],
          ),
          body: LanDropTarget(
            onEntries: controller.handleIncomingEntries,
            onHoverChanged: (hovering) =>
                setState(() => _dragging = hovering),
            onError: (error, _) => ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text('Drop gagal: $error'))),
            child: Container(
              decoration: BoxDecoration(
                border: Border.all(
                  color: _dragging
                      ? Theme.of(context).colorScheme.primary
                      : Colors.transparent,
                  width: 3,
                ),
              ),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(controller.status,
                      style: Theme.of(context).textTheme.titleMedium),
                  if (controller.incomingPairingCode != null) ...[
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          children: [
                            Text(
                              '${controller.incomingPairingName ?? 'Perangkat lain'} '
                              'minta pairing. Masukkan kode ini di perangkat itu:',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              controller.incomingPairingCode!,
                              style: Theme.of(context)
                                  .textTheme
                                  .displayMedium
                                  ?.copyWith(letterSpacing: 8),
                            ),
                            TextButton(
                              onPressed:
                                  controller.dismissIncomingPairingCode,
                              child: const Text('Tutup'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    controller.selectedPeer == null
                        ? 'Pilih peer di radar, lalu drop file/folder ke jendela ini.'
                        : 'Drop file untuk mengirim ke ${controller.selectedPeer!.name}.',
                  ),
                  const SizedBox(height: 12),
                  _Radar(
                    peers: controller.peers,
                    selectedPeerId: controller.selectedPeerId,
                    selfName: controller.deviceName,
                    onSelect: controller.selectPeer,
                  ),
                  if (controller.pendingEntries.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: controller.selectedPeer == null
                          ? null
                          : controller.sendPendingToSelected,
                      icon: const Icon(Icons.send),
                      label: Text(
                        'Kirim ${controller.pendingEntries.length} file menunggu'
                        '${controller.selectedPeer == null ? ' (pilih peer dulu)' : ' ke ${controller.selectedPeer!.name}'}',
                      ),
                    ),
                  ],
                  if (progress != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      '${progress.direction == TransferDirection.sending ? 'Mengirim' : 'Menerima'} '
                      '${progress.fileName} — ${progress.phase.name}',
                    ),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      value: progress.overallTotalBytes > 0
                          ? progress.overallBytes /
                              progress.overallTotalBytes
                          : null,
                    ),
                    Text(
                      '${_formatBytes(progress.overallBytes)} / '
                      '${_formatBytes(progress.overallTotalBytes)} · '
                      '${(progress.bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MB/s',
                    ),
                  ],
                  const SizedBox(height: 20),
                  Text('Keamanan & pairing',
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    'Fingerprint perangkat ini: '
                    '${controller.ownFingerprint ?? '…'}',
                  ),
                  const SizedBox(height: 8),
                  if (controller.selectedPeer != null &&
                      !controller
                          .isTrustedPeer(controller.selectedPeer!.id))
                    FilledButton.icon(
                      onPressed: () =>
                          _startPairing(controller.selectedPeer!),
                      icon: const Icon(Icons.link),
                      label: Text(
                          'Pairing dengan ${controller.selectedPeer!.name}'),
                    ),
                  if (controller.trustedDevices.isEmpty)
                    const Text(
                        'Belum ada perangkat trusted. Perangkat asing '
                        'tetap bisa kirim lewat pop-up manual.')
                  else
                    for (final device in controller.trustedDevices)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.verified_user),
                        title: Text(device.name),
                        subtitle: Text(device.fingerprint),
                        trailing: IconButton(
                          icon: const Icon(Icons.link_off),
                          tooltip: 'Cabut kepercayaan',
                          onPressed: () =>
                              controller.revokeTrusted(device.deviceId),
                        ),
                      ),
                  const SizedBox(height: 20),
                  Text('Riwayat',
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  if (controller.log.isEmpty)
                    const Text('Belum ada aktivitas.')
                  else
                    for (final line in controller.log.take(60))
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(line),
                      ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Radar extends StatelessWidget {
  const _Radar({
    required this.peers,
    required this.selectedPeerId,
    required this.selfName,
    required this.onSelect,
  });

  final List<Peer> peers;
  final String? selectedPeerId;
  final String selfName;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1.6,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final center = Offset(
            constraints.maxWidth / 2,
            constraints.maxHeight / 2,
          );
          final radius = math.min(constraints.maxWidth, constraints.maxHeight) *
              0.36;
          return Stack(
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _RadarPainter(
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
              Positioned(
                left: center.dx - 56,
                top: center.dy - 28,
                width: 112,
                child: _PeerChip(
                  label: selfName,
                  sublabel: 'perangkat ini',
                  icon: Icons.hub,
                  selected: false,
                  onTap: null,
                ),
              ),
              for (var i = 0; i < peers.length; i++)
                () {
                  final angle = -math.pi / 2 +
                      (peers.length == 1
                          ? 0
                          : i * 2 * math.pi / peers.length);
                  final pos = center +
                      Offset(math.cos(angle), math.sin(angle)) * radius;
                  final peer = peers[i];
                  return Positioned(
                    left: pos.dx - 64,
                    top: pos.dy - 28,
                    width: 128,
                    child: _PeerChip(
                      label: peer.name,
                      sublabel: '${peer.os} · ${peer.host}:${peer.port}',
                      icon: peer.os == 'android'
                          ? Icons.smartphone
                          : Icons.computer,
                      selected: peer.id == selectedPeerId,
                      onTap: () => onSelect(
                        peer.id == selectedPeerId ? null : peer.id,
                      ),
                    ),
                  );
                }(),
              if (peers.isEmpty)
                const Positioned(
                  left: 0,
                  right: 0,
                  bottom: 8,
                  child: Text(
                    'Belum ada peer terlihat di jaringan lokal.',
                    textAlign: TextAlign.center,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _PeerChip extends StatelessWidget {
  const _PeerChip({
    required this.label,
    required this.sublabel,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String sublabel;
  final IconData icon;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected ? scheme.primaryContainer : scheme.surfaceContainer,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(sublabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  const _RadarPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxRadius = math.min(size.width, size.height) / 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final fraction in [0.36, 0.68, 1.0]) {
      paint.color = color.withValues(alpha: 0.35 - fraction * 0.18);
      canvas.drawCircle(center, maxRadius * fraction, paint);
    }
    paint.color = color.withValues(alpha: 0.18);
    canvas.drawLine(
        Offset(center.dx - maxRadius, center.dy),
        Offset(center.dx + maxRadius, center.dy),
        paint);
    canvas.drawLine(
        Offset(center.dx, center.dy - maxRadius),
        Offset(center.dx, center.dy + maxRadius),
        paint);
  }

  @override
  bool shouldRepaint(_RadarPainter oldDelegate) => oldDelegate.color != color;
}
