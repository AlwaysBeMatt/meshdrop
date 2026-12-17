import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// Sesuaikan path paket bila nama paket berubah saat rebranding (Poin 1).
import 'package:lan_file_drop_mesh/core/errors/user_error_message.dart';

void main() {
  group('userErrorMessage', () {
    test('timeout menyarankan cek Wi-Fi yang sama', () {
      final message = userErrorMessage(TimeoutException('x'));
      expect(message, contains('Wi-Fi yang sama'));
    });

    test('socket menyarankan cek firewall', () {
      final message =
          userErrorMessage(const SocketException('refused'));
      expect(message, contains('Firewall'));
    });

    test('frasa TransferException dipetakan, bukan diteruskan mentah', () {
      final message = userErrorMessage(
        Exception('TransferException: cannot reach peer 192.168.1.9:51234'),
      );
      expect(message, contains('terputus'));
      expect(message, isNot(contains('192.168.1.9')));
    });

    test('status HTTP dibaca dari string TransferException', () {
      final message = userErrorMessage(
        Exception('TransferException (413): upload of a.bin failed: {}'),
      );
      expect(message, contains('terlalu besar'));
      expect(message, isNot(contains('a.bin')));
    });

    test('batal oleh pengguna bukan error', () {
      expect(
        userErrorMessage(Exception('TransferException: cancelled by user')),
        'Dibatalkan.',
      );
    });

    test('error tak dikenal jatuh ke pesan umum tanpa isi mentah', () {
      final message = userErrorMessage(
        StateError('rahasia internal /path/ke/file'),
        action: 'mengirim',
      );
      expect(message, contains('Gagal mengirim'));
      expect(message, isNot(contains('/path/ke/file')));
    });
  });

  group('userMessageForStatus', () {
    test('403 menyarankan pairing ulang / persetujuan', () {
      expect(userMessageForStatus(403), contains('pairing'));
    });

    test('500 menyarankan mulai ulang di tujuan', () {
      expect(userMessageForStatus(500), contains('mulai ulang'));
    });
  });
}
