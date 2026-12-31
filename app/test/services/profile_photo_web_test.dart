@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/services/profile_photo.dart';
import 'package:web/web.dart' as web;

void main() {
  test('preparing a camera photo lets the browser process other events', () async {
    final canvas = web.OffscreenCanvas(4000, 3000);
    canvas.getContext('2d');
    final source = await canvas.convertToBlob(web.ImageEncodeOptions(type: 'image/jpeg')).toDart;
    final bytes = (await source.arrayBuffer().toDart).toDart.asUint8List();
    var processedEvent = false;
    Timer.run(() => processedEvent = true);
    final photo = await prepareProfilePhoto(bytes);
    expect(processedEvent, isTrue);
    final bitmap = await web.window.createImageBitmap(web.Blob([photo.toJS].toJS)).toDart;
    addTearDown(() => bitmap.close());
    expect((bitmap.width, bitmap.height), (512, 384));
  });

  test('rejects oversized dimensions from headers before decoding pixels', () async {
    final jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 0, 2, 0xff, 0xff, 0xc2, 0, 8, 8, 0, 0, 0, 0, 3]);

    ByteData.sublistView(jpeg)
      ..setUint16(12, 5000)
      ..setUint16(14, 5001);

    final png = Uint8List(24);
    png.setAll(0, [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]);
    png.setAll(12, 'IHDR'.codeUnits);

    ByteData.sublistView(png)
      ..setUint32(8, 13)
      ..setUint32(16, 5000)
      ..setUint32(20, 5001);

    for (final header in [jpeg, png]) {
      await expectLater(
        prepareProfilePhoto(header),
        throwsA(isA<FormatException>().having((error) => error.message, 'message', contains('25 megapixels'))),
      );
    }
  });
}
