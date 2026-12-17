/// Poin 4 (optimasi speed) unit tests: re-chunking must preserve
/// bytes exactly while emitting 1 MiB pieces (last piece smaller).
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:lan_file_drop_mesh/features/transfer/file_transfer_client.dart';

void main() {
  group('rechunkBytes', () {
    test('small chunks merge into exact-size pieces plus remainder',
        () async {
      final source = Stream.fromIterable([
        [1, 2, 3],
        [4, 5],
        [6, 7, 8, 9],
        [10],
      ]);
      final out = await rechunkBytes(source, 4).toList();
      expect(out, [
        [1, 2, 3, 4],
        [5, 6, 7, 8],
        [9, 10],
      ]);
    });

    test('oversized chunk splits without loss', () async {
      final data = List<int>.generate(10, (i) => i);
      final out = await rechunkBytes(Stream.value(data), 3).toList();
      expect(out.map((c) => c.length), [3, 3, 3, 1]);
      expect(out.expand((c) => c), data);
    });

    test('exact multiple leaves no empty tail', () async {
      final out = await rechunkBytes(
        Stream.fromIterable([
          [1, 2],
          [3, 4],
        ]),
        2,
      ).toList();
      expect(out, [
        [1, 2],
        [3, 4],
      ]);
    });

    test('empty source yields nothing', () async {
      expect(await rechunkBytes(const Stream.empty(), 1024).toList(),
          isEmpty);
    });

    test('non-positive chunk size is rejected', () async {
      expect(
        () => rechunkBytes(Stream.value([1]), 0).toList(),
        throwsArgumentError,
      );
    });
  });
}
