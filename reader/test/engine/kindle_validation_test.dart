import 'dart:typed_data';

import 'package:archive/archive.dart' show ZLibEncoder;
import 'package:flutter_test/flutter_test.dart';
import 'package:kindle_unpack/kindle_unpack.dart';

void main() {
  test('bounds CDIC recursion and decoded phrase size', () {
    final huff = ByteData(24 + 256 * 4 + 256)
      ..setUint32(0, 0x48554646)
      ..setUint32(4, 24)
      ..setUint32(8, 24)
      ..setUint32(12, 24 + 256 * 4);

    for (var index = 0; index < 256; index++) {
      huff.setUint32(24 + index * 4, 0xff88);
    }

    final table = HuffTable.parse(huff.buffer.asUint8List());
    final literal = ByteData(21)
      ..setUint32(0, 0x43444943)
      ..setUint32(4, 16)
      ..setUint32(8, 1)
      ..setUint32(12, 1)
      ..setUint16(16, 2)
      ..setUint16(18, 0x8001)
      ..setUint8(20, 65);
    final dictionary = CdicTable.parse([literal.buffer.asUint8List()]);

    Uint8List decode(int index) => decompressHuffCdic(
      input: Uint8List.fromList([255 - index]),
      huff: table,
      cdic: dictionary,
    );

    expect(decode(0), [65]);

    for (var index = 0; index < 34; index++) {
      dictionary.entries.add(
        CdicEntry(bytes: Uint8List.fromList([255 - index]), precoded: false),
      );
    }

    expect(() => decode(34), throwsA(isA<HuffCdicException>()));
    expect(decode(1), [65]);

    // Cached literals still count towards the size of their parent phrase.
    final entries = dictionary.entries;
    final literalIndex = entries.length;
    entries.add(CdicEntry(bytes: Uint8List(2048), precoded: true));

    entries.add(
      CdicEntry(
        bytes: Uint8List.fromList(List.filled(33, 255 - literalIndex)),
        precoded: false,
      ),
    );

    expect(() => decode(literalIndex + 1), throwsA(isA<HuffCdicException>()));
  });

  test('compares FONT output with its declared size while inflating', () {
    final payload = 'OTTO'.codeUnits;
    final header = ByteData(24)
      ..setUint32(0, 0x464f4e54)
      ..setUint32(4, payload.length)
      ..setUint32(8, FontResource.flagZlib)
      ..setUint32(12, 24);

    final record = Uint8List.fromList([
      ...header.buffer.asUint8List(),
      ...ZLibEncoder().encode(payload),
    ]);

    expect(FontResource.parse(record).payload, payload);
    record[7] = 3;
    expect(() => FontResource.parse(record), throwsA(isA<HeaderException>()));
    record[7] = 5;
    expect(() => FontResource.parse(record), throwsA(isA<HeaderException>()));
    record[7] = 4;
    record[24] = 0;
    expect(() => FontResource.parse(record), throwsA(isA<HeaderException>()));
  });

  test('validates INDX children before indexing PDB records', () {
    expect(
      () => IndxData.read(_index(null), 0),
      throwsA(isA<HeaderException>()),
    );
  });

  test(
    'requires control bytes and complete tag values inside each INDX entry',
    () {
      final valid = IndxData.read(_index([2, 0x85]), 0);
      expect(valid.entries.single.tagMap[2], [5]);

      for (final tagBytes in <List<int>>[
        [],
        [2],
        [2, 5],
      ]) {
        expect(
          () => IndxData.read(_index(tagBytes), 0),
          throwsA(isA<HeaderException>()),
        );
      }
    },
  );
}

PdbFile _index(List<int>? tags) {
  final main = ByteData(84)
    ..setUint32(0, 0x494e4458)
    ..setUint32(4, 64)
    ..setUint32(24, 1)
    ..setUint32(64, 0x54414758)
    ..setUint32(68, 20)
    ..setUint32(72, 1)
    ..setUint32(76, 0x02010200)
    ..setUint32(80, 1);
  final idxt = 65 + (tags?.length ?? 0);

  final child = ByteData(idxt + 6)
    ..setUint32(0, 0x494e4458)
    ..setUint32(4, 64)
    ..setUint32(20, idxt)
    ..setUint32(24, 1)
    ..setUint32(idxt, 0x49445854)
    ..setUint16(idxt + 4, 64);

  final records = [
    main.buffer.asUint8List(),
    if (tags != null) child.buffer.asUint8List()..setAll(65, tags),
  ];
  var offset = 78 + records.length * 8;
  final header = ByteData(offset)..setUint16(76, records.length);

  for (var index = 0; index < records.length; index++) {
    header.setUint32(78 + index * 8, offset);
    offset += records[index].length;
  }

  return PdbFile.parse(
    Uint8List.fromList([
      ...header.buffer.asUint8List(),
      ...records.expand((record) => record),
    ]),
  );
}
