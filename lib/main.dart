import 'package:flutter_riverpod/flutter_riverpod.dart';
// material_ui belum tersedia di SDK Flutter saat ini; pakai material.dart.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'app/app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: LanMeshApp()));
}
