// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Tema MeshDrop v0.2.8 (redesign UI/UX, Hana).
///
/// Satu sumber warna/tipografi/radius/spacing untuk seluruh UI di
/// `lib/ui/`. Seed teal yang sama dengan v0.2.5–v0.2.7 supaya
/// identitas visual tidak berubah; yang diperbaiki hierarkinya:
///
/// - Aksi utama (drop zone, tombol kirim) adalah satu-satunya elemen
///   berwarna penuh (`primary`/`primaryContainer`).
/// - Kartu informasi pasif netral (`surfaceContainerLow` + outline
///   tipis), tanpa elevasi.
/// - Judul bagian memakai label kecil kapital ([sectionLabel]) supaya
///   urutan baca halaman jelas: status → kirim → perangkat →
///   pengaturan.
/// - Skala tipografi ditegaskan (judul layar, judul kartu, isi,
///   keterangan) alih-alih semua teks berbobot sama.
abstract final class MeshTheme {
  static const Color seedColor = Color(0xFF0D9488);

  /// Radius kartu konsisten (peer card, drop zone, panel progres).
  static const double cardRadius = 16;

  /// Spacing halaman: jarak antar-bagian dan padding tepi layar.
  static const double pagePadding = 16;
  static const double sectionGap = 24;
  static const double itemGap = 8;

  static ThemeData light() => _build(Brightness.light);

  static ThemeData dark() => _build(Brightness.dark);

  /// Label judul bagian: kecil, kapital, renggang — penanda struktur,
  /// bukan judul yang berteriak. Pakai untuk "KIRIM FILE",
  /// "PERANGKAT SEKITAR", dsb.
  static TextStyle sectionLabel(BuildContext context) {
    final theme = Theme.of(context);
    return theme.textTheme.labelMedium!.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontWeight: FontWeight.w700,
      letterSpacing: 1.2,
    );
  }

  static ThemeData _build(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: brightness,
    );
    final base = ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
    );
    final text = base.textTheme;
    return base.copyWith(
      textTheme: text.copyWith(
        // Judul layar (nama app di AppBar).
        titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
        // Judul kartu / nama perangkat.
        titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        titleSmall: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        // Keterangan sekunder selalu lebih redup dari isi utama.
        bodySmall: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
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
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        filled: true,
        fillColor: scheme.surfaceContainerLowest,
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        linearTrackColor: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant),
      expansionTileTheme: const ExpansionTileThemeData(
        shape: Border(),
        collapsedShape: Border(),
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.only(bottom: 8),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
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
