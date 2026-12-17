import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/platform/drop_target_widget.dart';
import '../../features/discovery/peer.dart';
import '../../features/transfer/transfer_models.dart';
import '../dialogs/pairing_request_dialog.dart';
import '../theme/mesh_theme.dart';
import '../../core/errors/user_error_message.dart';
import '../peer_empty_state.dart';
import '../trusted_device_tile.dart';
import '../widgets/peer_card.dart';
import '../widgets/transfer_progress_sheet.dart';

/// Halaman utama MeshDrop (Poin 2): area drag-and-drop menonjol
/// sebagai fokus, panel daftar perangkat rapi di bawahnya.
///
/// Dipindah dari `HomePage` di `lib/app/app.dart` v0.2.5; perilaku
/// dipertahankan (drop, antrean file, pairing keluar, offer masuk,
/// trusted list, riwayat), yang berubah hanya strukturnya:
/// tampilan di `lib/ui/`, state tetap di [AppController], dan
/// `setState` lokal hanya untuk highlight drag.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _dragging = false;
  TransferOffer? _dialogOffer;

  /// Fingerprint sesi pairing yang pop-upnya sudah ditampilkan
  /// (dan diterima), supaya pop-up tidak muncul berulang untuk
  /// sesi yang sama setiap controller notify.
  String? _pairingDialogShownFor;
  BuildContext? _pairingDialogContext;

  AppController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_onControllerChanged);
    controller.start();
  }

  @override
  void dispose() {
    controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    _maybeShowOfferDialog();
    _maybeShowPairingDialog();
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
          '${offer.files.length} file (${formatBytes(totalBytes)}):\n'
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

  /// Pop-up pairing masuk (Poin 3): muncul sekali per sesi.
  /// Terima menutup pop-up tapi sesi tetap hidup (kartu PIN di
  /// halaman utama); Tolak membatalkan sesi beneran. Bila pairing
  /// selesai dari perangkat lawan selagi pop-up terbuka, controller
  /// mengosongkan kode dan pop-up ditutup dari sini.
  void _maybeShowPairingDialog() {
    if (!mounted) return;
    final fingerprint = controller.incomingPairingFingerprint;
    if (fingerprint == null || controller.incomingPairingCode == null) {
      final dialogContext = _pairingDialogContext;
      if (dialogContext != null && dialogContext.mounted) {
        Navigator.of(dialogContext).pop();
      }
      _pairingDialogContext = null;
      _pairingDialogShownFor = null;
      return;
    }
    if (_pairingDialogShownFor == fingerprint) return;
    _pairingDialogShownFor = fingerprint;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        _pairingDialogContext = dialogContext;
        return ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final pin = controller.incomingPairingCode;
            final expiresAt = controller.incomingPairingPinExpiresAt;
            if (pin == null || expiresAt == null) {
              return const SizedBox.shrink();
            }
            return PairingRequestDialog(
              deviceName: controller.incomingPairingName ?? 'Perangkat lain',
              fingerprint: fingerprint,
              pin: pin,
              pinExpiresAt: expiresAt,
              onRegenerate: controller.regenerateIncomingPairingPin,
              onReject: () {
                controller.dismissIncomingPairingCode();
                Navigator.of(dialogContext).pop();
              },
              onAccept: () => Navigator.of(dialogContext).pop(),
            );
          },
        );
      },
    ).whenComplete(() => _pairingDialogContext = null);
  }

  Future<void> _startPairing(Peer peer) async {
    try {
      await controller.requestPairing(peer);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(userErrorMessage(error, action: 'memulai pairing'))));
      }
      return;
    }
    if (!mounted || !controller.hasOutgoingPairing) return;
    final codeController = TextEditingController();
    final expiresAt = controller.outgoingPairingPinExpiresAt;
    final code = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Kode pairing ${peer.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Baca kode 6 digit di layar ${peer.name}, '
                'lalu masukkan di sini.'),
            if (expiresAt != null) ...[
              const SizedBox(height: 8),
              _CountdownText(
                expiresAt: expiresAt,
                prefix: 'Kode di layar sana berlaku ',
                suffix: ' lagi.',
              ),
            ],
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
            SnackBar(content: Text(userErrorMessage(error, action: 'pairing'))));
      }
    }
  }

  PeerCardStatus _statusFor(Peer peer) {
    final progress = controller.lastProgress;
    final transferring = progress != null &&
        (progress.phase == TransferPhase.offering ||
            progress.phase == TransferPhase.transferring) &&
        controller.selectedPeerId == peer.id;
    if (transferring) return PeerCardStatus.transferring;
    return controller.isTrustedPeer(peer.id)
        ? PeerCardStatus.trusted
        : PeerCardStatus.baru;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final progress = controller.lastProgress;
        final scheme = Theme.of(context).colorScheme;
        return Scaffold(
          appBar: AppBar(
            title: const Text('MeshDrop'),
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
          body: Stack(
            children: [
              LanDropTarget(
                onEntries: controller.handleIncomingEntries,
                onHoverChanged: (hovering) =>
                    setState(() => _dragging = hovering),
                onError: (error, _) => ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(userErrorMessage(error, action: 'menyiapkan file')))),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 120),
                  children: [
                    Text(controller.status,
                        style: Theme.of(context).textTheme.titleMedium),
                    if (controller.incomingPairingCode != null &&
                        controller.incomingPairingPinExpiresAt != null) ...[
                      const SizedBox(height: 12),
                      PairingPinCard(
                        deviceName: controller.incomingPairingName ??
                            'Perangkat lain',
                        pin: controller.incomingPairingCode!,
                        pinExpiresAt: controller.incomingPairingPinExpiresAt!,
                        onRegenerate: controller.regenerateIncomingPairingPin,
                        onDismiss: controller.dismissIncomingPairingCode,
                      ),
                    ],
                    const SizedBox(height: 12),
                    // Area drag-and-drop sebagai fokus utama.
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 28,
                      ),
                      decoration: BoxDecoration(
                        color: _dragging
                            ? scheme.primaryContainer
                            : scheme.surfaceContainerLow,
                        borderRadius:
                            BorderRadius.circular(MeshTheme.cardRadius),
                        border: Border.all(
                          color: _dragging
                              ? scheme.primary
                              : scheme.outlineVariant,
                          width: _dragging ? 2 : 1,
                        ),
                      ),
                      child: Column(
                        children: [
                          Icon(
                            Icons.file_upload_outlined,
                            size: 40,
                            color: scheme.primary,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            controller.selectedPeer == null
                                ? 'Drop file/folder ke sini, lalu pilih '
                                    'perangkat tujuan di bawah.'
                                : 'Drop file untuk mengirim ke '
                                    '${controller.selectedPeer!.name}.',
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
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
                    const SizedBox(height: 20),
                    Text('Perangkat sekitar',
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (controller.peers.isEmpty)
                      const PeerEmptyState()
                    else
                      for (final peer in controller.peers) ...[
                        PeerCard(
                          peer: peer,
                          status: _statusFor(peer),
                          selected: peer.id == controller.selectedPeerId,
                          onTap: () => controller.selectPeer(
                            peer.id == controller.selectedPeerId
                                ? null
                                : peer.id,
                          ),
                          onPairing: controller.isTrustedPeer(peer.id)
                              ? null
                              : () => _startPairing(peer),
                        ),
                        const SizedBox(height: 8),
                      ],
                    const SizedBox(height: 12),
                    Text('Keamanan & pairing',
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    Text(
                      'Fingerprint perangkat ini: '
                      '${controller.ownFingerprint ?? '…'}',
                    ),
                    const SizedBox(height: 8),
                    if (controller.trustedDevices.isEmpty)
                      const Text(
                          'Belum ada perangkat trusted. Perangkat asing '
                          'tetap bisa kirim lewat pop-up manual.')
                    else
                      for (final device in controller.trustedDevices)
                        TrustedDeviceTile(
                          name: device.name,
                          fingerprint: device.fingerprint,
                          onRevoke: () =>
                              controller.revokeTrusted(device.deviceId),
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
              if (progress != null)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: TransferProgressSheet(
                    progress: progress,
                    // Batal hanya untuk kirim keluar; transfer masuk
                    // belum punya jalur batal di controller/server.
                    onCancel: progress.direction == TransferDirection.sending &&
                            controller.canCancelOutgoingTransfer
                        ? controller.cancelOutgoingTransfer
                        : null,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Teks hitung mundur kecil (dialog pairing keluar).
class _CountdownText extends StatefulWidget {
  const _CountdownText({
    required this.expiresAt,
    required this.prefix,
    required this.suffix,
  });

  final DateTime expiresAt;
  final String prefix;
  final String suffix;

  @override
  State<_CountdownText> createState() => _CountdownTextState();
}

class _CountdownTextState extends State<_CountdownText> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.expiresAt.difference(DateTime.now());
    return Text(
      '${widget.prefix}${formatCountdown(remaining)}${widget.suffix}',
      style: Theme.of(context).textTheme.bodySmall,
    );
  }
}
