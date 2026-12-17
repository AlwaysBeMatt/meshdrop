/// Poles Trusted Device (Poin 5, Aoi): fingerprint pendek yang
/// gampang dicocokkan + dialog konfirmasi sebelum kepercayaan
/// dicabut (sebelumnya satu ketukan langsung mencabut).
///
/// Widget terpisah, tidak bergantung pada model/store: pemanggil
/// menyerahkan nama, fingerprint kanonis, dan callback cabut.
///
/// Cara pasang (menggantikan ListTile trusted di app.dart:319-331,
/// atau di home_screen.dart Hana):
/// ```dart
/// import 'trusted_device_tile.dart'; // sesuaikan path relatif
///
/// for (final device in controller.trustedDevices)
///   TrustedDeviceTile(
///     name: device.name,
///     fingerprint: device.fingerprint,
///     onRevoke: () => controller.revokeTrusted(device.deviceId),
///   )
/// ```
library;

// material_ui belum tersedia di SDK Flutter saat ini; pakai material.dart.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Bentuk pendek fingerprint untuk dicocokkan sekilas, mis.
/// `ab12 cd34 … 9a78 bc90` (dua grup awal + dua grup akhir dari
/// format grup-4). Masukan boleh kanonis (64 hex) atau sudah
/// berpemisah; pemisah dilucuti dulu. Bila terlalu pendek untuk
/// dipotong dengan aman, kembalikan apa adanya.
String shortFingerprint(String fingerprint) {
  final cleaned = fingerprint.replaceAll(RegExp(r'[:\s-]'), '').toLowerCase();
  if (cleaned.length < 24) return fingerprint;
  String group(String s) =>
      '${s.substring(0, 4)} ${s.substring(4, 8)}';
  return '${group(cleaned)} … ${group(cleaned.substring(cleaned.length - 8))}';
}

class TrustedDeviceTile extends StatelessWidget {
  const TrustedDeviceTile({
    super.key,
    required this.name,
    required this.fingerprint,
    required this.onRevoke,
  });

  final String name;

  /// Fingerprint kanonis perangkat trusted.
  final String fingerprint;

  /// Dipanggil hanya setelah pengguna mengonfirmasi di dialog.
  final VoidCallback onRevoke;

  Future<void> _confirmRevoke(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Cabut kepercayaan $name?'),
        content: Text(
          'Perangkat ini (${shortFingerprint(fingerprint)}) tidak '
          'lagi diterima otomatis. Kiriman berikutnya dari '
          'perangkat ini akan meminta persetujuan manual, dan '
          'clipboard mesh ke perangkat ini berhenti. Kamu bisa '
          'pairing ulang kapan saja.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Cabut'),
          ),
        ],
      ),
    );
    if (confirmed == true) onRevoke();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      leading: const Icon(Icons.verified_user),
      title: Text(name),
      subtitle: Text(shortFingerprint(fingerprint)),
      trailing: IconButton(
        icon: const Icon(Icons.link_off),
        tooltip: 'Cabut kepercayaan',
        onPressed: () => _confirmRevoke(context),
      ),
    );
  }
}
