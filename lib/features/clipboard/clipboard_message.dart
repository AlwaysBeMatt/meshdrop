/// Model + codec pesan clipboard mesh.
///
/// Mengikuti kontrak bersama di ARCHITECTURE.md:
/// `{"type":"clipboard","kind":"text|png","sha256":"...","fromId":"...",
///   "data":"base64-untuk-png-atau-teks"}`
///
/// File ini murni Dart (tanpa Flutter) supaya bisa diuji dengan `dart test`.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

enum ClipboardKind {
  text,
  png;

  String get wireName => name;

  static ClipboardKind? fromWireName(String value) => switch (value) {
        'text' => ClipboardKind.text,
        'png' => ClipboardKind.png,
        _ => null,
      };
}

/// Isi clipboard yang sudah dinormalisasi: teks disimpan sebagai byte UTF-8,
/// PNG sebagai byte mentah. Hash selalu dihitung dari [bytes].
class ClipboardContent {
  ClipboardContent({required this.kind, required Uint8List bytes})
      : bytes = Uint8List.fromList(bytes);

  factory ClipboardContent.text(String text) => ClipboardContent(
        kind: ClipboardKind.text,
        bytes: Uint8List.fromList(utf8.encode(text)),
      );

  factory ClipboardContent.png(Uint8List pngBytes) =>
      ClipboardContent(kind: ClipboardKind.png, bytes: pngBytes);

  final ClipboardKind kind;
  final Uint8List bytes;

  /// SHA-256 hex dari [bytes]; kunci guard anti-loop.
  String get sha256Hex => sha256.convert(bytes).toString();

  /// Kunci dedupe: hash saja tidak cukup, teks "abc" dan PNG dengan byte
  /// sama harus dianggap konten berbeda.
  String get dedupeKey => '${kind.wireName}:$sha256Hex';

  String get textValue {
    if (kind != ClipboardKind.text) {
      throw StateError('textValue hanya untuk ClipboardKind.text');
    }
    return utf8.decode(bytes);
  }

  bool get isEmpty => bytes.isEmpty;

  /// Cek magic bytes PNG (89 50 4E 47 0D 0A 1A 0A) supaya payload rusak /
  /// bukan PNG tidak diteruskan ke clipboard sistem.
  bool get hasValidPngSignature {
    const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    if (bytes.length < signature.length) return false;
    for (var i = 0; i < signature.length; i++) {
      if (bytes[i] != signature[i]) return false;
    }
    return true;
  }
}

/// Satu pesan clipboard di kabel (wire format kontrak bersama).
class ClipboardMessage {
  const ClipboardMessage({
    required this.fromId,
    required this.content,
    required this.declaredSha256,
  });

  final String fromId;
  final ClipboardContent content;

  /// Hash yang diklaim pengirim; wajib sama dengan hash hasil hitung ulang.
  final String declaredSha256;

  bool get hashMatches => declaredSha256 == content.sha256Hex;

  String encode() => jsonEncode({
        'type': 'clipboard',
        'kind': content.kind.wireName,
        'sha256': content.sha256Hex,
        'fromId': fromId,
        'data': content.kind == ClipboardKind.text
            ? content.textValue
            : base64Encode(content.bytes),
      });

  /// Parse + validasi pesan mentah dari WebSocket.
  ///
  /// Mengembalikan null (bukan throw) untuk semua input tidak valid supaya
  /// satu pesan rusak dari peer tidak menjatuhkan koneksi mesh.
  static ClipboardMessage? tryDecode(
    String raw, {
    required int maxTextBytes,
    required int maxPngBytes,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, Object?>) return null;
    if (decoded['type'] != 'clipboard') return null;

    final kindRaw = decoded['kind'];
    final shaRaw = decoded['sha256'];
    final fromRaw = decoded['fromId'];
    final dataRaw = decoded['data'];
    if (kindRaw is! String ||
        shaRaw is! String ||
        fromRaw is! String ||
        dataRaw is! String) {
      return null;
    }
    if (fromRaw.isEmpty || shaRaw.length != 64) return null;

    final kind = ClipboardKind.fromWireName(kindRaw);
    if (kind == null) return null;

    final ClipboardContent content;
    switch (kind) {
      case ClipboardKind.text:
        final bytes = utf8.encode(dataRaw);
        if (bytes.isEmpty || bytes.length > maxTextBytes) return null;
        content = ClipboardContent(
            kind: kind, bytes: Uint8List.fromList(bytes));
      case ClipboardKind.png:
        // Tolak sejak awal sebelum decode: base64 membengkak ~4/3.
        if (dataRaw.length > (maxPngBytes * 4 / 3).ceil() + 4) return null;
        final Uint8List bytes;
        try {
          bytes = base64Decode(dataRaw);
        } on FormatException {
          return null;
        }
        if (bytes.isEmpty || bytes.length > maxPngBytes) return null;
        content = ClipboardContent(kind: kind, bytes: bytes);
        if (!content.hasValidPngSignature) return null;
    }

    final message = ClipboardMessage(
      fromId: fromRaw,
      content: content,
      declaredSha256: shaRaw.toLowerCase(),
    );
    // Hash tidak cocok = payload rusak / dimanipulasi; jangan diterapkan.
    if (!message.hashMatches) return null;
    return message;
  }
}
