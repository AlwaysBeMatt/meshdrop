/// Pemetaan error mentah → pesan yang dimengerti pengguna (Poin 5, Aoi).
///
/// Murni Dart (tanpa Flutter) supaya bisa diuji unit dan dipakai dari
/// controller maupun UI. Sengaja tidak mengimpor `TransferException`
/// agar tidak ada dependensi melingkar: status HTTP dan frasa kunci
/// dibaca dari representasi string error, yang formatnya stabil
/// (`TransferException (403): ...`).
///
/// Aturan main:
/// - Pesan hasil pemetaan TIDAK memuat error mentah (host, path,
///   body respons) — aman ditampilkan ke pengguna.
/// - Error mentah tetap dicatat terpisah untuk debug bila perlu,
///   jangan dicampur ke pesan pengguna.
/// - Yang tidak dikenal jatuh ke pesan umum + saran langkah,
///   bukan string exception apa adanya.
library;

import 'dart:async';
import 'dart:io';

/// Pesan ramah untuk status HTTP dari peer/server lokal.
String userMessageForStatus(int statusCode) {
  return switch (statusCode) {
    400 => 'Permintaan tidak dikenali perangkat tujuan. '
        'Pastikan kedua perangkat memakai versi MeshDrop yang sama.',
    401 || 403 => 'Perangkat tujuan menolak kiriman ini. '
        'Mungkin pairing perlu diulang, atau kiriman belum disetujui di sana.',
    404 => 'Layanan di perangkat tujuan tidak ditemukan. '
        'Pastikan MeshDrop terbuka di sana dan versinya sama.',
    409 => 'Perangkat tujuan sedang sibuk menangani kiriman lain. '
        'Coba lagi sebentar lagi.',
    413 => 'File terlalu besar untuk diterima perangkat tujuan.',
    429 => 'Terlalu banyak percobaan dalam waktu singkat. '
        'Tunggu sebentar, lalu coba lagi.',
    >= 500 => 'Perangkat tujuan mengalami gangguan saat menerima. '
        'Coba lagi; bila tetap gagal, mulai ulang MeshDrop di sana.',
    _ => 'Perangkat tujuan membalas dengan status $statusCode. '
        'Coba lagi sebentar lagi.',
  };
}

/// Ubah [error] apa pun menjadi satu kalimat yang bisa ditindaklanjuti
/// pengguna. [action] adalah kata kerja konteksnya, mis. 'mengirim'
/// atau 'pairing', dipakai pada pesan umum.
String userErrorMessage(Object error, {String action = 'melakukan ini'}) {
  if (error is TimeoutException) {
    return 'Perangkat tujuan tidak menjawab tepat waktu. '
        'Pastikan kedua perangkat di Wi-Fi yang sama dan MeshDrop '
        'terbuka di sana, lalu coba lagi.';
  }
  if (error is HandshakeException) {
    return 'Identitas perangkat tujuan tidak bisa diverifikasi. '
        'Demi keamanan kiriman dihentikan — pairing ulang untuk '
        'memastikan perangkatnya benar.';
  }
  if (error is SocketException) {
    return 'Tidak bisa menjangkau perangkat tujuan. '
        'Periksa Wi-Fi yang sama dan izin Windows Firewall, lalu coba lagi.';
  }
  if (error is FileSystemException) {
    return 'File tidak bisa dibaca atau ditulis. '
        'Periksa file masih ada, tidak sedang dipakai aplikasi lain, '
        'dan ruang penyimpanan cukup.';
  }
  if (error is FormatException) {
    return 'Data dari perangkat tujuan tidak dikenali. '
        'Pastikan kedua perangkat memakai versi MeshDrop yang sama.';
  }

  final text = error.toString();
  final lower = text.toLowerCase();

  // Frasa kunci dari TransferException / server v0.2.5.
  if (lower.contains('cancelled by user')) {
    return 'Dibatalkan.';
  }
  if (lower.contains('nothing to send')) {
    return 'Tidak ada file yang dipilih untuk dikirim.';
  }
  if (lower.contains('cannot reach peer') ||
      lower.contains('connection lost')) {
    return 'Koneksi ke perangkat tujuan terputus. '
        'Periksa Wi-Fi yang sama dan izin Windows Firewall, lalu coba lagi.';
  }
  if (lower.contains('too many attempts')) {
    return 'Terlalu banyak percobaan pairing yang salah. '
        'Tunggu sebentar, lalu mulai pairing lagi.';
  }
  if (lower.contains('fingerprint') &&
      (lower.contains('mismatch') ||
          lower.contains('tidak sama') ||
          lower.contains('berbeda'))) {
    return 'Fingerprint perangkat tujuan berubah dari yang tersimpan. '
        'Demi keamanan kiriman dihentikan — verifikasi perangkatnya, '
        'lalu pairing ulang bila memang benar.';
  }
  if (lower.contains('unsafe file name') ||
      lower.contains('file name exceeds')) {
    return 'Nama file tidak bisa diterima perangkat tujuan. '
        'Ganti nama file jadi lebih pendek tanpa karakter khusus, '
        'lalu coba lagi.';
  }

  final statusMatch = RegExp(r'\((\d{3})\)').firstMatch(text);
  if (statusMatch != null) {
    return userMessageForStatus(int.parse(statusMatch.group(1)!));
  }

  return 'Gagal $action. Coba lagi; bila tetap gagal, '
      'mulai ulang MeshDrop di kedua perangkat.';
}
