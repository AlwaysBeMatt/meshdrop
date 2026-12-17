import 'dart:async';
import 'dart:io' show Platform, Process;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_controller.dart';
import '../../core/errors/user_error_message.dart';
import '../../core/platform/drop_target_widget.dart';
import '../../features/discovery/peer.dart';
import '../../features/transfer/transfer_models.dart';
import '../dialogs/pairing_request_dialog.dart';
import '../peer_empty_state.dart';
import '../theme/mesh_theme.dart';
import '../trusted_device_tile.dart';
import '../widgets/peer_card.dart';
import '../widgets/transfer_progress_sheet.dart';

/// Halaman utama MeshDrop v0.2.8 (redesign UI/UX, Hana).
///
/// Struktur halaman mengikuti urutan tugas pengguna, bukan urutan
/// fitur ditambahkan (audit UX Aoi):
///
/// 1. Header status ringkas (titik online + nama perangkat ini),
///    tanpa jargon port di posisi menonjol.
/// 2. "Kirim file": drop zone sebagai satu-satunya elemen berwarna
///    penuh + antrean "Siap dikirim" yang isinya terlihat
///    (nama + ukuran + total), bukan sekadar angka di tombol.
/// 3. "Perangkat sekitar": kartu berlabel status bahasa manusia.
/// 4. "Pengaturan" terlipat: folder terima (v0.2.7), sinkron
///    clipboard (sebelumnya toggle tanpa penjelasan di AppBar),
///    keamanan & perangkat terpercaya.
/// 5. "Riwayat" terlipat: log tidak lagi bersaing bobot visual
///    dengan aksi utama.
///
/// P0 audit UX Aoi ditutup di patch ini (disetujui Raphael):
/// drop selalu masuk antrean "Siap dikirim" untuk diperiksa dulu
/// (nama + ukuran + total + tujuan), bisa dihapus per-entri atau
/// dikosongkan, dan hanya terkirim lewat tombol Kirim eksplisit —
/// tidak ada lagi drop yang langsung terkirim. Panel progres bisa
/// ditutup ([TransferProgressSheet.onDismiss] ter-wire ke state
/// sesi yang ditutup), selesai menerima ada tombol Buka folder,
/// dan error panel lewat `userErrorMessage`. State tetap di
/// [AppController]; `setState` lokal hanya untuk highlight drag
/// dan panel progres yang ditutup.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _dragging = false;
  TransferOffer? _dialogOffer;

  /// Sesi progres terakhir yang panelnya ditutup pengguna; panel
  /// muncul lagi begitu sesi baru (sessionId beda) berjalan.
  String? _dismissedProgressSessionId;

  /// Kolom path folder terima (v0.2.7); disinkronkan dari
  /// controller tiap path aktif berubah di luar ketikan pengguna.
  final TextEditingController _receiveFolderController =
      TextEditingController();
  String? _syncedReceiveFolder;

  /// Fingerprint sesi pairing yang pop-upnya sudah ditampilkan,
  /// supaya pop-up tidak muncul berulang untuk sesi yang sama
  /// setiap controller notify.
  String? _pairingDialogShownFor;
  BuildContext? _pairingDialogContext;

  AppController get controller => widget.controller;

  bool get _isOnline => controller.status.startsWith('Online');
  bool get _isStarting => controller.status.startsWith('Menyiapkan');

  @override
  void initState() {
    super.initState();
    controller.addListener(_onControllerChanged);
    controller.start();
  }

  @override
  void dispose() {
    controller.removeListener(_onControllerChanged);
    _receiveFolderController.dispose();
    super.dispose();
  }

  Future<void> _saveReceiveFolder(String rawPath) async {
    final error = await controller.setReceiveFolder(rawPath);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(error ??
            'Folder terima sekarang: ${controller.receiveFolderPath}'),
      ),
    );
  }

  Future<void> _resetReceiveFolder() async {
    final error = await controller.resetReceiveFolder();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(error ??
            'Folder terima dikembalikan ke '
                '${controller.receiveFolderPath}'),
      ),
    );
  }

  /// Buka folder terima di file manager OS (desktop saja; di
  /// Android tombolnya tidak ditampilkan pemanggil).
  Future<void> _openReceiveFolder() async {
    final path = controller.receiveFolderPath;
    if (path == null) return;
    try {
      if (Platform.isWindows) {
        await Process.start('explorer', [path]);
      } else if (Platform.isMacOS) {
        await Process.start('open', [path]);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', [path]);
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
              userErrorMessage(error, action: 'membuka folder terima')),
        ),
      );
    }
  }

  void _onControllerChanged() {
    final active = controller.receiveFolderPath;
    if (active != null && active != _syncedReceiveFolder) {
      _syncedReceiveFolder = active;
      _receiveFolderController.text = active;
    }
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
        icon: const Icon(Icons.download_outlined),
        title: Text('${offer.fromName} mau mengirim file'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Perangkat ini belum pairing, jadi kiriman hanya '
                'masuk kalau kamu menyetujuinya.',
              ),
              const SizedBox(height: 8),
              Text(
                'Fingerprint: '
                '${PairingRequestDialog.shortFingerprint(offer.fromFingerprint)}',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Text(
                '${offer.files.length} file '
                '(${formatBytes(totalBytes)}):',
                style: Theme.of(dialogContext).textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              for (final file in offer.files.take(8))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      const Icon(Icons.insert_drive_file_outlined,
                          size: 16),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        file.size > 0 ? formatBytes(file.size) : '—',
                        style:
                            Theme.of(dialogContext).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              if (offer.files.length > 8)
                Text(
                  '…dan ${offer.files.length - 8} file lainnya',
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
              const SizedBox(height: 8),
              Text(
                'File tersimpan ke: '
                '${controller.receiveFolderPath ?? 'folder terima'}',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
            ],
          ),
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

  /// Pop-up pairing masuk: muncul sekali per sesi. Tombol
  /// "Saya sudah lihat kodenya" menutup pop-up tapi sesi tetap
  /// hidup (kartu PIN di halaman utama); Tolak membatalkan sesi
  /// beneran. Bila pairing selesai dari perangkat lawan selagi
  /// pop-up terbuka, controller mengosongkan kode dan pop-up
  /// ditutup dari sini.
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
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                userErrorMessage(error, action: 'memulai pairing'))));
      }
      return;
    }
    if (!mounted || !controller.hasOutgoingPairing) return;
    // Kode salah tidak lagi membuang pengguna keluar: dialog dibuka
    // lagi dengan pesan errornya, sesi pairing yang sama tetap
    // hidup sampai pengguna membatalkan atau kode hangus.
    String? errorText;
    while (mounted && controller.hasOutgoingPairing) {
      final code = await _showPairingCodeDialog(peer, errorText);
      if (!mounted) return;
      if (code == null || code.trim().isEmpty) {
        controller.cancelOutgoingPairing();
        return;
      }
      try {
        await controller.completeOutgoingPairing(code);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('${peer.name} sekarang terpercaya.')));
        }
        return;
      } catch (error) {
        errorText = userErrorMessage(error, action: 'pairing');
      }
    }
  }

  /// Dialog masukkan kode pairing keluar. Terkirim otomatis begitu
  /// 6 digit penuh (termasuk hasil tempel), hanya menerima angka.
  Future<String?> _showPairingCodeDialog(Peer peer, String? errorText) {
    final codeController = TextEditingController();
    final expiresAt = controller.outgoingPairingPinExpiresAt;
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.link),
        title: Text('Kode pairing ${peer.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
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
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                labelText: 'Kode 6 digit',
                errorText: errorText,
                counterText: '',
              ),
              onChanged: (value) {
                if (value.length == 6) {
                  Navigator.of(dialogContext).pop(value);
                }
              },
              onSubmitted: (value) =>
                  Navigator.of(dialogContext).pop(value),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Batal'),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: codeController,
            builder: (context, value, _) => FilledButton(
              onPressed: value.text.length == 6
                  ? () => Navigator.of(dialogContext).pop(value.text)
                  : null,
              child: const Text('Pairing'),
            ),
          ),
        ],
      ),
      // Dispose setelah animasi tutup dialog selesai, bukan saat
      // pop, supaya TextField tidak memakai controller yang sudah
      // dibuang di tengah animasi.
    ).whenComplete(
      () => Future<void>.delayed(
        const Duration(milliseconds: 400),
        codeController.dispose,
      ),
    );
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

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.only(bottom: MeshTheme.itemGap),
        child: Text(text, style: MeshTheme.sectionLabel(context)),
      );

  Widget _statusHeader(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dotColor = _isOnline
        ? Colors.green
        : _isStarting
            ? Colors.amber
            : scheme.error;
    final title = _isOnline
        ? 'Online sebagai ${controller.deviceName}'
        : _isStarting
            ? 'Menyiapkan MeshDrop…'
            : 'MeshDrop belum online';
    final subtitle = _isOnline
        ? 'Terlihat oleh perangkat lain di Wi-Fi yang sama.'
        : _isStarting
            ? 'Menyiapkan layanan lokal, sebentar…'
            : controller.status;
    return Row(
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: theme.textTheme.titleMedium),
              Text(subtitle, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
        if (_isStarting)
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
      ],
    );
  }

  Widget _dropZone(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = controller.selectedPeer;
    final String headline;
    final String subline;
    if (Platform.isAndroid) {
      headline = selected == null
          ? 'Bagikan file dari aplikasi lain ke MeshDrop'
          : 'Bagikan file untuk mengirim ke ${selected.name}';
      subline = selected == null
          ? 'File yang dibagikan menunggu di antrean sampai kamu '
              'memilih perangkat tujuan di bawah.'
          : 'File masuk antrean "Siap dikirim" dulu — periksa, '
              'lalu tekan Kirim. Belum terkirim.';
    } else if (selected == null) {
      headline = 'Drop file/folder ke sini';
      subline = 'Lalu pilih perangkat tujuan di bawah — file '
          'menunggu di antrean "Siap dikirim", belum terkirim.';
    } else {
      headline = 'Drop file/folder untuk ${selected.name}';
      subline = 'File masuk antrean "Siap dikirim" dulu — periksa '
          'isinya, lalu tekan Kirim. Belum terkirim begitu di-drop.';
    }
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
      decoration: BoxDecoration(
        color: _dragging
            ? scheme.primaryContainer
            : scheme.primaryContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(MeshTheme.cardRadius),
        border: Border.all(
          color: _dragging ? scheme.primary : scheme.primary.withValues(alpha: 0.45),
          width: _dragging ? 2 : 1,
        ),
      ),
      child: Column(
        children: [
          CircleAvatar(
            radius: 26,
            backgroundColor: scheme.primary,
            foregroundColor: scheme.onPrimary,
            child: Icon(
              _dragging ? Icons.file_download_outlined : Icons.upload_file,
              size: 26,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            headline,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            subline,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  /// Antrean "Siap dikirim" = layar review sebelum kirim (P0
  /// Aoi): isi terlihat semua (nama + ukuran + total), tujuan +
  /// status pairing-nya jelas, tiap entri bisa dihapus (x), ada
  /// "Kosongkan", dan pengiriman hanya lewat tombol Kirim ini.
  Widget _pendingQueue(BuildContext context) {
    final theme = Theme.of(context);
    final entries = controller.pendingEntries;
    final knownTotal = entries.fold<int>(
      0,
      (sum, entry) => sum + (entry.sizeBytes ?? 0),
    );
    final allKnown = entries.every((entry) => entry.sizeBytes != null);
    final selected = controller.selectedPeer;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.inventory_2_outlined, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Siap dikirim — ${entries.length} file'
                    '${allKnown ? ' (${formatBytes(knownTotal)})' : ''}',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                TextButton(
                  onPressed: controller.clearPendingEntries,
                  child: const Text('Kosongkan'),
                ),
              ],
            ),
            Text(
              selected == null
                  ? 'Tujuan: belum dipilih — pilih perangkat di bawah, '
                      'file belum terkirim.'
                  : 'Tujuan: ${selected.name} '
                      '(${controller.isTrustedPeer(selected.id) ? 'Terpercaya — diterima otomatis' : 'Belum pairing — penerima menyetujui manual'})',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    for (final entry in entries)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          children: [
                            const Icon(Icons.insert_drive_file_outlined,
                                size: 16),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                entry.relativePath,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              entry.sizeBytes == null
                                  ? '—'
                                  : formatBytes(entry.sizeBytes!),
                              style: theme.textTheme.bodySmall,
                            ),
                            IconButton(
                              icon: const Icon(Icons.close, size: 18),
                              tooltip: 'Hapus dari antrean',
                              visualDensity: VisualDensity.compact,
                              onPressed: () =>
                                  controller.removePendingEntry(entry),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed:
                    selected == null ? null : controller.sendPendingToSelected,
                icon: const Icon(Icons.send),
                label: Text(
                  selected == null
                      ? 'Pilih perangkat tujuan dulu'
                      : 'Kirim ${entries.length} file ke ${selected.name}'
                          '${allKnown ? ' (${formatBytes(knownTotal)})' : ''}',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _settings(BuildContext context) {
    final theme = Theme.of(context);
    return ExpansionTile(
      leading: const Icon(Icons.settings_outlined),
      title: const Text('Pengaturan'),
      subtitle: Text(
        'Folder terima, sinkron clipboard, keamanan',
        style: theme.textTheme.bodySmall,
      ),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Folder terima file', style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              Text(
                'File yang masuk disimpan ke: '
                '${controller.receiveFolderPath ?? '…'}'
                '${controller.isCustomReceiveFolder ? ' (pilihanmu)' : ' (default)'}',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _receiveFolderController,
                decoration: const InputDecoration(
                  labelText: 'Path folder terima',
                  hintText: r'D:\MeshDrop',
                  helperText: 'Folder dibuat otomatis bila belum '
                      'ada. File lama tidak ikut dipindah.',
                ),
                onSubmitted: _saveReceiveFolder,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () =>
                        _saveReceiveFolder(_receiveFolderController.text),
                    icon: const Icon(Icons.folder_open_outlined),
                    label: const Text('Simpan folder'),
                  ),
                  if (Platform.isWindows)
                    OutlinedButton(
                      onPressed: () => _saveReceiveFolder(r'D:\MeshDrop'),
                      child: const Text(r'Pakai D:\MeshDrop'),
                    ),
                  OutlinedButton(
                    onPressed: controller.isCustomReceiveFolder
                        ? _resetReceiveFolder
                        : null,
                    child: const Text('Reset ke default'),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Divider(),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Sinkron clipboard'),
                subtitle: Text(
                  'Clipboard disalin otomatis antar perangkat '
                  'terpercaya saja. Mati secara bawaan; nyalakan '
                  'hanya bila kamu memang menginginkannya.',
                  style: theme.textTheme.bodySmall,
                ),
                value: controller.clipboardEnabled,
                onChanged: controller.setClipboardEnabled,
              ),
              const Divider(),
              const SizedBox(height: 8),
              Text('Keamanan & pairing', style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              Tooltip(
                message: controller.ownFingerprint ?? '',
                child: Text(
                  'Fingerprint perangkat ini: '
                  '${controller.ownFingerprint == null ? '…' : PairingRequestDialog.shortFingerprint(controller.ownFingerprint!)}',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              const SizedBox(height: 8),
              if (controller.trustedDevices.isEmpty)
                Text(
                  'Belum ada perangkat terpercaya. Perangkat yang '
                  'belum pairing tetap bisa mengirim, tapi kamu '
                  'menyetujuinya manual lewat pop-up.',
                  style: theme.textTheme.bodySmall,
                )
              else
                for (final device in controller.trustedDevices)
                  TrustedDeviceTile(
                    name: device.name,
                    fingerprint: device.fingerprint,
                    onRevoke: () =>
                        controller.revokeTrusted(device.deviceId),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _history(BuildContext context) {
    final theme = Theme.of(context);
    return ExpansionTile(
      leading: const Icon(Icons.history),
      title: const Text('Riwayat'),
      subtitle: Text(
        controller.log.isEmpty
            ? 'Belum ada aktivitas'
            : '${controller.log.length} catatan terakhir',
        style: theme.textTheme.bodySmall,
      ),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: controller.log.isEmpty
              ? Text('Belum ada aktivitas.', style: theme.textTheme.bodySmall)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final line in controller.log.take(30))
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(line, style: theme.textTheme.bodySmall),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final progress = controller.lastProgress;
        return Scaffold(
          appBar: AppBar(
            title: Row(
              children: [
                Image.asset(
                  'assets/tray_icon.png',
                  width: 28,
                  height: 28,
                  errorBuilder: (context, error, stackTrace) =>
                      const Icon(Icons.hub_outlined, size: 28),
                ),
                const SizedBox(width: 10),
                const Text('MeshDrop'),
              ],
            ),
          ),
          body: Stack(
            children: [
              LanDropTarget(
                onEntries: controller.handleIncomingEntries,
                onHoverChanged: (hovering) =>
                    setState(() => _dragging = hovering),
                onError: (error, _) => ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(
                        content: Text(userErrorMessage(error,
                            action: 'menyiapkan file')))),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(
                    MeshTheme.pagePadding,
                    MeshTheme.pagePadding,
                    MeshTheme.pagePadding,
                    140,
                  ),
                  children: [
                    _statusHeader(context),
                    if (controller.incomingPairingCode != null &&
                        controller.incomingPairingPinExpiresAt != null) ...[
                      const SizedBox(height: MeshTheme.itemGap * 2),
                      PairingPinCard(
                        deviceName: controller.incomingPairingName ??
                            'Perangkat lain',
                        pin: controller.incomingPairingCode!,
                        pinExpiresAt: controller.incomingPairingPinExpiresAt!,
                        onRegenerate: controller.regenerateIncomingPairingPin,
                        onDismiss: controller.dismissIncomingPairingCode,
                      ),
                    ],
                    const SizedBox(height: MeshTheme.sectionGap),
                    _sectionLabel('KIRIM FILE'),
                    _dropZone(context),
                    if (controller.pendingEntries.isNotEmpty) ...[
                      const SizedBox(height: MeshTheme.itemGap * 1.5),
                      _pendingQueue(context),
                    ],
                    const SizedBox(height: MeshTheme.sectionGap),
                    _sectionLabel('PERANGKAT SEKITAR'),
                    if (controller.peers.isEmpty)
                      PeerEmptyState(searching: !_isOnline)
                    else ...[
                      Text(
                        'Ketuk perangkat untuk memilihnya sebagai '
                        'tujuan. Perangkat terpercaya menerima '
                        'otomatis; yang belum pairing meminta '
                        'persetujuan manual di perangkatnya.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: MeshTheme.itemGap * 1.5),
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
                        const SizedBox(height: MeshTheme.itemGap),
                      ],
                    ],
                    const SizedBox(height: MeshTheme.sectionGap),
                    _settings(context),
                    _history(context),
                  ],
                ),
              ),
              if (progress != null &&
                  progress.sessionId != _dismissedProgressSessionId)
                Positioned(
                  left: MeshTheme.pagePadding,
                  right: MeshTheme.pagePadding,
                  bottom: MeshTheme.pagePadding,
                  child: TransferProgressSheet(
                    progress: progress,
                    peerName:
                        progress.direction == TransferDirection.sending
                            ? controller.selectedPeer?.name
                            : null,
                    // Batal hanya untuk kirim keluar; transfer masuk
                    // belum punya jalur batal di controller/server.
                    onCancel: progress.direction == TransferDirection.sending &&
                            controller.canCancelOutgoingTransfer
                        ? controller.cancelOutgoingTransfer
                        : null,
                    onDismiss: () => setState(
                      () => _dismissedProgressSessionId = progress.sessionId,
                    ),
                    onOpenFolder: Platform.isAndroid
                        ? null
                        : _openReceiveFolder,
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
