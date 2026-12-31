import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:image/image.dart' as image;

import 'profile_photo_format.dart';

Future<Uint8List> encodeProfilePhoto(Uint8List bytes) => compute(_preparePhoto, bytes);

Uint8List _preparePhoto(Uint8List bytes) {
  final image.Decoder decoder = photoMimeType(bytes) == 'image/jpeg' ? image.JpegDecoder() : image.PngDecoder();
  final info = decoder.startDecode(bytes);

  if (info == null) {
    throw invalidPhoto;
  }

  validatePhotoSize(info.width, info.height);
  final decoded = decoder.decodeFrame(0);

  if (decoded == null) {
    throw const FormatException('This photo could not be opened. Choose another image.');
  }

  final oriented = image.bakeOrientation(decoded);
  final (width, height) = photoOutputSize(oriented.width, oriented.height);

  final resized = width == oriented.width && height == oriented.height
      ? oriented
      : image.copyResize(oriented, width: width, height: height);

  final clean = image.Image(width: resized.width, height: resized.height, numChannels: 3);
  image.fill(clean, color: image.ColorRgb8(255, 255, 255));
  image.compositeImage(clean, resized);
  return image.encodeJpg(clean, quality: 90);
}
