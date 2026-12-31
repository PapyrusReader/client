import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'profile_photo_format.dart';

// Flutter web runs compute on the UI thread. Let the browser decode and encode asynchronously.
Future<Uint8List> encodeProfilePhoto(Uint8List bytes) async {
  final type = photoMimeType(bytes);
  final data = ByteData.sublistView(bytes);
  final (sourceWidth, sourceHeight) = type == 'image/jpeg' ? _jpegSize(data) : _pngSize(data);
  validatePhotoSize(sourceWidth, sourceHeight);
  final source = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: type));
  final bitmap = await web.window.createImageBitmap(source).toDart;
  final web.OffscreenCanvas canvas;

  try {
    // The browser applies EXIF orientation, which can swap the dimensions.
    validatePhotoSize(bitmap.width, bitmap.height);
    final (width, height) = photoOutputSize(bitmap.width, bitmap.height);
    canvas = web.OffscreenCanvas(width, height);
    final context = canvas.getContext('2d')! as web.OffscreenCanvasRenderingContext2D;
    context.fillStyle = '#fff'.toJS;
    context.fillRect(0, 0, width, height);
    context.drawImage(bitmap, 0, 0, width, height);
  } finally {
    bitmap.close();
  }

  final encoded = await canvas.convertToBlob(web.ImageEncodeOptions(type: 'image/jpeg', quality: 0.9)).toDart;

  if (encoded.type != 'image/jpeg') {
    throw const FormatException('This photo could not be opened. Choose another image.');
  }

  return (await encoded.arrayBuffer().toDart).toDart.asUint8List();
}

// Read only the headers so the pixel budget is checked before decoding.
(int, int) _pngSize(ByteData data) {
  const ihdr = 0x49484452;

  if (data.lengthInBytes < 24 || data.getUint32(12) != ihdr) {
    throw invalidPhoto;
  }

  return (data.getUint32(16), data.getUint32(20));
}

(int, int) _jpegSize(ByteData data) {
  const frameMarkers = {0xc0, 0xc1, 0xc2}; // Baseline, extended sequential and progressive.
  var offset = 2; // Skip the start of image marker.

  while (offset + 4 <= data.lengthInBytes) {
    final markerOffset = _jpegMarkerOffset(data, offset);
    final marker = data.getUint8(markerOffset);
    final start = markerOffset + 1;
    final isFrame = frameMarkers.contains(marker);
    final length = _jpegSegmentLength(data, start, minimum: isFrame ? 8 : 2);

    if (isFrame) {
      return (data.getUint16(start + 5), data.getUint16(start + 3));
    }

    offset = start + length;
  }

  throw invalidPhoto;
}

int _jpegMarkerOffset(ByteData data, int offset) {
  const scanOrEnd = {0xda, 0xd9};

  if (data.getUint8(offset) != 0xff) throw invalidPhoto;

  // A marker may be preceded by extra 0xff padding bytes.
  while (offset + 3 < data.lengthInBytes && data.getUint8(offset) == 0xff) {
    offset++;
  }

  if (scanOrEnd.contains(data.getUint8(offset))) throw invalidPhoto;
  return offset;
}

int _jpegSegmentLength(ByteData data, int start, {required int minimum}) {
  final length = data.getUint16(start);

  if (length < minimum || start + length > data.lengthInBytes) {
    throw invalidPhoto;
  }

  return length;
}
