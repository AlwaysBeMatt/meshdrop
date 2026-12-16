import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/widgets.dart';

import 'dropped_content.dart';

/// Callback menerima entri yang sudah diratakan (folder diurai rekursif).
/// Future-nya di-await di dalam `onDrop`, jadi konsumen boleh streaming /
/// menyalin file selagi akses provider masih hidup.
typedef DroppedEntriesHandler = Future<void> Function(
  List<DroppedEntry> entries,
);

/// Area drag-and-drop desktop (Windows/Linux) berbasis desktop_drop 0.9.x.
///
/// Catatan API 0.9.x (berubah dari 0.8.x): callback-nya `onDrop` (async),
/// item berupa [DropFileItem]/[DropDirectoryItem]/[DropStringItem], dan
/// akses file dilepas begitu `onDrop` selesai/throw — karena itu handler
/// di-await di sini, bukan di-fire-and-forget.
class LanDropTarget extends StatefulWidget {
  const LanDropTarget({
    super.key,
    required this.onEntries,
    required this.child,
    this.onHoverChanged,
    this.onError,
    this.enabled = true,
  });

  final DroppedEntriesHandler onEntries;
  final Widget child;

  /// Untuk highlight UI saat drag masuk/keluar.
  final ValueChanged<bool>? onHoverChanged;

  /// Error saat mengurai drop (mis. izin folder Android ditolak).
  final void Function(Object error, StackTrace stackTrace)? onError;

  final bool enabled;

  @override
  State<LanDropTarget> createState() => _LanDropTargetState();
}

class _LanDropTargetState extends State<LanDropTarget> {
  @override
  Widget build(BuildContext context) {
    return DropTarget(
      enabled: widget.enabled,
      acceptedKinds: const {DropItemKind.file, DropItemKind.directory},
      onEnter: (_) => widget.onHoverChanged?.call(true),
      onLeave: () => widget.onHoverChanged?.call(false),
      onDrop: (details) async {
        widget.onHoverChanged?.call(false);
        try {
          final entries = <DroppedEntry>[];
          for (final item in details.items) {
            switch (item) {
              case DropFileItem():
                entries.add(
                  await _entryFromXFile(
                    item.file,
                    item.name,
                    name: item.name,
                    mimeType: item.mimeType,
                    localPath: item.localPath,
                  ),
                );
              case DropDirectoryItem():
                await _flattenDirectory(item.directory, item.name, entries);
              case DropStringItem():
                // Representasi teks/URL dari drag yang sama sengaja diabaikan:
                // target ini khusus file/folder agar tidak dobel kirim.
                break;
            }
          }
          if (entries.isNotEmpty) {
            await widget.onEntries(entries);
          }
        } catch (error, stackTrace) {
          widget.onError?.call(error, stackTrace);
        }
      },
      child: widget.child,
    );
  }

  /// cross_file 0.4 (dipakai desktop_drop 0.9.x): `XFile.name()` async
  /// dan bisa null, tidak ada getter `path`/`mimeType` di XFile — nama,
  /// MIME, dan path lokal datang dari `DropFileItem` untuk item teratas,
  /// dan dari `name()`/URI untuk anak folder.
  Future<DroppedEntry> _entryFromXFile(
    XFile file,
    String relativePath, {
    String? name,
    String? mimeType,
    String? localPath,
  }) async {
    final resolvedName = (name != null && name.isNotEmpty)
        ? name
        : await _entityName(file);
    return DroppedEntry(
      name: resolvedName,
      relativePath: relativePath,
      mimeType: mimeType ?? 'application/octet-stream',
      sizeBytes: await file.length(),
      localPath: localPath ?? _localPathFromUri(file.uri),
      openRead: file.openRead,
    );
  }

  static String? _localPathFromUri(String uri) {
    final parsed = Uri.tryParse(uri);
    if (parsed == null || parsed.scheme != 'file') return null;
    try {
      final path = parsed.toFilePath();
      return path.isEmpty ? null : path;
    } on UnsupportedError {
      return null;
    }
  }

  Future<void> _flattenDirectory(
    XDirectory directory,
    String prefix,
    List<DroppedEntry> out,
  ) async {
    await for (final entity in directory.list()) {
      final name = await _entityName(entity);
      final relativePath = '$prefix/$name';
      switch (entity) {
        case XFile():
          out.add(await _entryFromXFile(entity, relativePath));
        case XDirectory():
          await _flattenDirectory(entity, relativePath, out);
      }
    }
  }

  Future<String> _entityName(XEntity entity) async {
    if (entity is XFile) {
      final name = await entity.name();
      if (name != null && name.isNotEmpty) return name;
    }
    final segments = Uri.parse(entity.uri).pathSegments;
    final last = segments.isEmpty ? '' : segments.last;
    return last.isEmpty ? 'unnamed' : Uri.decodeComponent(last);
  }
}
