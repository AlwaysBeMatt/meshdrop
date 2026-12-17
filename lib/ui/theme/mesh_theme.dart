// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Tema MeshDrop (Poin 2 spek Matt, 2026-12-17).
///
/// Satu sumber warna/tipografi/radius untuk seluruh UI di `lib/ui/`,
/// menggantikan [ThemeData] inline yang dulu menumpuk di
/// `lib/app/app.dart`. Seed teal yang sama dengan v0.2.5 supaya
/// refactor ini tidak mengubah identitas visual yang sudah ada;
/// ganti [seedColor] di sini saja bila branding resmi (Poin 1, Rio)
/// memutuskan warna lain.
abstract final class MeshTheme {
  static const Color seedColor = Color(0xFF0D9488);

  /// Radius kartu konsisten (peer card, drop zone, panel progres).
  static const double cardRadius = 16;

  static ThemeData light() => _build(Brightness.light);

  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
    );
    final base = ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
    );
    return base.copyWith(
      cardTheme: CardThemeData(
        elevation: 0,
        color: scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(cardRadius),
          side: BorderSide(color: scheme.outlineVariant),
        ),
        margin: EdgeInsets.zero,
      ),
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(cardRadius + 4),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
        ),
      ),
    );
  }
}

/// Format byte untuk UI (dipakai home screen + panel progres).
/// Dipindah dari `_formatBytes` privat di `app.dart` v0.2.5.
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Format hitung mundur PIN sebagai `04:59` (Poin 3).
/// Nilai negatif/lewat tampil `00:00`, tidak pernah minus.
String formatCountdown(Duration remaining) {
  final totalSeconds = remaining.inSeconds < 0 ? 0 : remaining.inSeconds;
  final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}
