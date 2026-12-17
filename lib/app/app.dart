import 'package:flutter_riverpod/flutter_riverpod.dart';
// material_ui belum tersedia di SDK Flutter saat ini; pakai material.dart.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../ui/screens/home_screen.dart';
import '../ui/theme/mesh_theme.dart';
import 'app_controller.dart';

final appControllerProvider = Provider<AppController>((ref) {
  final controller = AppController();
  ref.onDispose(controller.dispose);
  return controller;
});

/// Bootstrap aplikasi saja. Seluruh UI tinggal di `lib/ui/`
/// (theme, screens, widgets, dialogs) sejak refactor Poin 2
/// spek Matt 2026-12-17; state tetap di [AppController].
class LanMeshApp extends ConsumerWidget {
  const LanMeshApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    return MaterialApp(
      title: 'MeshDrop',
      debugShowCheckedModeBanner: false,
      theme: MeshTheme.light(),
      darkTheme: MeshTheme.dark(),
      // v0.2.5 selalu dark; dipertahankan supaya refactor UI ini
      // tidak mengubah tampilan diam-diam. Ganti ke ThemeMode.system
      // bila Matt mau ikut pengaturan OS.
      themeMode: ThemeMode.dark,
      home: HomeScreen(controller: controller),
    );
  }
}
