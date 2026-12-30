import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:papyrus/utils/image_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('cover validation checks dimensions before rendering and rejects malformed data', () async {
    await validateCoverImage(image.encodePng(image.Image(width: 4, height: 6)));
    final wide = image.encodePng(image.Image(width: 8193, height: 1));
    await expectLater(validateCoverImage(wide), throwsFormatException);
    await expectLater(validateCoverImage(Uint8List.fromList([0xff, 0xd8, 0xff])), throwsA(anything));
  });

  test('unknown and partial image signatures are rejected', () {
    for (final bytes in [
      [],
      [0x47, 0x49, 0x46, 0, 0, 0, 0, 0],
      'RIFF1234WAVE'.codeUnits,
    ]) {
      expect(() => imageMimeType(Uint8List.fromList(bytes.cast<int>())), throwsFormatException);
    }
  });

  test('detects the content type and extension of picked cover bytes', () {
    expect(imageMimeType(Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])), 'image/png');
    expect(imageFileExtension(Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])), 'png');
    expect(imageMimeType(Uint8List.fromList([0xff, 0xd8, 0xff])), 'image/jpeg');
    expect(imageFileExtension(Uint8List.fromList([0xff, 0xd8, 0xff])), 'jpg');
  });
}
