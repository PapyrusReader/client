import 'dart:math' as math;
import 'dart:typed_data';

import 'package:papyrus/utils/image_utils.dart';

const invalidPhoto = FormatException('Choose a JPEG or PNG photo up to 25 megapixels.');
const _maxSide = 512;

String photoMimeType(Uint8List bytes) {
  final String type;

  try {
    type = imageMimeType(bytes);
  } on FormatException {
    throw invalidPhoto;
  }

  if (type != 'image/jpeg' && type != 'image/png') {
    throw invalidPhoto;
  }

  return type;
}

void validatePhotoSize(int width, int height) {
  if (math.min(width, height) <= 0 || width * height > 25000000) {
    throw invalidPhoto;
  }
}

(int, int) photoOutputSize(int width, int height) {
  final longest = math.max(width, height);

  if (longest <= _maxSide) {
    return (width, height);
  }

  int scale(int side) => math.max(1, (side * _maxSide / longest).round());
  return (scale(width), scale(height));
}
