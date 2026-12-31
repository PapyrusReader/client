import 'dart:typed_data';

import 'profile_photo_native.dart' if (dart.library.js_interop) 'profile_photo_web.dart';

const maxProfilePhotoBytes = 5 * 1024 * 1024;

/// Bounds decoding and strips source metadata before uploading a small JPEG.
Future<Uint8List> prepareProfilePhoto(Uint8List bytes) async {
  if (bytes.length > maxProfilePhotoBytes) {
    throw const FormatException('Choose a photo smaller than 5 MB.');
  }

  try {
    return await encodeProfilePhoto(bytes);
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('This photo could not be opened. Choose another image.');
  }
}
