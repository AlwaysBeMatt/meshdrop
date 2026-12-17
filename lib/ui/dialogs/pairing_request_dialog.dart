import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/mesh_theme.dart';

/// Pop-up permintaan pairing masuk (Poin 3 spek Matt, 2026-12-17).
///
/// Menampilkan nama perangkat peminta, short fingerprint, PIN 6 angka
/// yang harus dimasukkan pengguna di perangkat peminta, hitung mundur
/// masa berlaku PIN (`04:59`, dst.), tombol salin/regenerate, dan
/// tombol **Saya sudah lihat kodenya / Tolak** (v0.2.8: label lama
/// "Terima" menyesatkan karena tombol itu hanya menutup pop-up):
///
/// - **Tolak** = batalkan sesi pairing beneran (kode hangus, tidak
///   bisa dipakai lagi dari perangkat lawan).
/// - **Saya sudah lihat kodenya** = tutup pop-up, sesi tetap hidup;
///   kode + hitung mundur tetap tampil di kartu pairing halaman
///   utama sampai pairing selesai atau pengguna membatalkannya
///   dari sana.
///
/// PIN sendiri tidak pernah dikirim lewat jaringan oleh UI ini;
/// yang memverifikasi tetap `PairingService` di sisi penerima.
/// Saat PIN kedaluwarsa, service menghanguskan kode lama dan
/// membuat kode baru (auto-reset 5 menit); pemanggil membangun ulang
/// dialog ini dengan [pin]/[pinExpiresAt] terbaru lewat
/// `ListenableBuilder` pada controller, jadi hitung mundur di sini
/// selalu mengikuti kode yang sedang berlaku.
class PairingRequestDialog extends StatefulWidget {
  const PairingRequestDialog({
    super.key,
    required this.deviceName,
    required this.fingerprint,
    required this.pin,
    required this.pinExpiresAt,
    required this.onAccept,
    required this.onReject,
    required this.onRegenerate,
  });

  final String deviceName;

  /// Fingerprint penuh (hex) perangkat peminta; yang ditampilkan
  /// versi pendeknya.
  final String fingerprint;

  /// PIN 6 angka yang sedang berlaku.
  final String pin;

  /// Kapan [pin] hangus dan diganti otomatis.
  final DateTime pinExpiresAt;

  final VoidCallback onAccept;
  final VoidCallback onReject;

  /// Buat PIN baru sekarang (kode lama langsung hangus).
  final VoidCallback onRegenerate;

  /// Short fingerprint untuk dibandingkan mata: 8 hex pertama dan
  /// terakhir, mis. `a4e6a322…eec130`.
  static String shortFingerprint(String fingerprint) {
    final clean = fingerprint.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
    if (clean.length <= 16) return clean;
    return '${clean.substring(0, 8)}…${clean.substring(clean.length - 8)}';
  }

  @override
  State<PairingRequestDialog> createState() => _PairingRequestDialogState();
}

class _PairingRequestDialogState extends State<PairingRequestDialog> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // Hitung mundur real-time; 250 ms supaya pergantian detik tidak
    // terasa telat, tapi tetap jauh lebih ringan dari rebuild
    // per-frame. Timer dimatikan di dispose.
    _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _copyPin() async {
    await Clipboard.setData(ClipboardData(text: widget.pin));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('PIN disalin.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.pinExpiresAt.difference(DateTime.now());
    return AlertDialog(
      icon: const Icon(Icons.link),
      title: Text('${widget.deviceName} minta pairing'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Fingerprint: '
            '${PairingRequestDialog.shortFingerprint(widget.fingerprint)}',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          const Text(
            'Masukkan kode ini di perangkat itu:',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            widget.pin,
            style: Theme.of(context)
                .textTheme
                .displayMedium
                ?.copyWith(letterSpacing: 8),
          ),
          const SizedBox(height: 4),
          Text(
            'Kode berlaku ${formatCountdown(remaining)} lagi, '
            'lalu diganti otomatis.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TextButton.icon(
                onPressed: _copyPin,
                icon: const Icon(Icons.copy),
                label: const Text('Salin'),
              ),
              TextButton.icon(
                onPressed: widget.onRegenerate,
                icon: const Icon(Icons.refresh),
                label: const Text('Kode baru'),
              ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: widget.onReject,
          child: const Text('Tolak'),
        ),
        FilledButton(
          onPressed: widget.onAccept,
          child: const Text('Saya sudah lihat kodenya'),
        ),
      ],
    );
  }
}

/// Kartu PIN pairing di halaman utama: versi ringkas dialog di atas
/// setelah pengguna menutup pop-up (atau pop-up sudah tertutup).
/// Hitung mundur + salin/regenerate/batal yang sama, tanpa modal.
/// Tombol batal berlabel jujur "Batalkan pairing" (v0.2.8) karena
/// menutup kartu ini menghanguskan kode, bukan sekadar menyembunyikan.
class PairingPinCard extends StatefulWidget {
  const PairingPinCard({
    super.key,
    required this.deviceName,
    required this.pin,
    required this.pinExpiresAt,
    required this.onRegenerate,
    required this.onDismiss,
  });

  final String deviceName;
  final String pin;
  final DateTime pinExpiresAt;
  final VoidCallback onRegenerate;

  /// Tutup = batalkan sesi pairing (kode hangus).
  final VoidCallback onDismiss;

  @override
  State<PairingPinCard> createState() => _PairingPinCardState();
}

class _PairingPinCardState extends State<PairingPinCard> {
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

  Future<void> _copyPin() async {
    await Clipboard.setData(ClipboardData(text: widget.pin));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('PIN disalin.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.pinExpiresAt.difference(DateTime.now());
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Text(
              '${widget.deviceName} minta pairing. '
              'Masukkan kode ini di perangkat itu:',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              widget.pin,
              style: Theme.of(context)
                  .textTheme
                  .displayMedium
                  ?.copyWith(letterSpacing: 8),
            ),
            Text(
              'Berlaku ${formatCountdown(remaining)} lagi, '
              'lalu diganti otomatis.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                TextButton.icon(
                  onPressed: _copyPin,
                  icon: const Icon(Icons.copy),
                  label: const Text('Salin'),
                ),
                TextButton.icon(
                  onPressed: widget.onRegenerate,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Kode baru'),
                ),
                TextButton(
                  onPressed: widget.onDismiss,
                  child: const Text('Batalkan pairing'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
