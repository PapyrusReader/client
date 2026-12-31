import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:papyrus/services/profile_photo.dart';

void main() {
  test('photo preparation rotates, resizes and removes metadata from a JPEG', () async {
    final source = image.Image(width: 1200, height: 600);
    source.exif.imageIfd.orientation = 6;
    source.exif.imageIfd[0x010e] = image.IfdValueAscii('Private description');
    final prepared = await prepareProfilePhoto(image.encodeJpg(source));
    final result = image.decodeJpg(prepared)!;
    expect(result.width, 256);
    expect(result.height, 512);
    expect(result.exif.imageIfd.orientation, isNull);
    expect(result.exif.imageIfd[0x010e], isNull);
    expect(prepared.length, lessThan(maxProfilePhotoBytes));
  });

  test('transparent PNGs get a white background without upscaling', () async {
    final source = image.Image(width: 8, height: 12, numChannels: 4);
    final prepared = await prepareProfilePhoto(image.encodePng(source));
    final result = image.decodeJpg(prepared)!;
    expect((result.width, result.height), (8, 12));
    expect(result.getPixel(0, 0).luminance, greaterThan(250));
  });

  test('invalid and oversized photos are rejected before upload', () async {
    await expectLater(prepareProfilePhoto(Uint8List.fromList([1, 2, 3])), throwsFormatException);
    await expectLater(prepareProfilePhoto(Uint8List(maxProfilePhotoBytes + 1)), throwsFormatException);
  });
}
