import 'dart:convert';
import 'dart:typed_data';

import 'package:epub_pro/epub_pro.dart';
import 'package:html/dom.dart';
import 'package:image/image.dart' as raster;

import '../../formats/archive_resource.dart';
import 'epub_asset_path.dart';

const _maxImageBytes = 16 * 1024 * 1024;
const _maxInlineCharacters = 32 * 1024 * 1024;

/// Only allow a stylesheet to refer to an image declared by this book.
String? epubBackgroundImage(EpubBookRef book, String base, String source) {
  final path = epubAssetPath(base, source);

  if (path == null) {
    return null;
  }

  try {
    final decoded = Uri.decodeComponent(path);
    final images = book.content?.images;
    final key = images?.containsKey(path) == true ? path : decoded;
    final image = images?[key];

    if (image?.contentMimeType?.toLowerCase().startsWith('image/') != true) {
      return null;
    }

    final size = image!.getContentFileEntry().size;
    return size > 0 && size <= _maxImageBytes ? key : null;
  } catch (_) {
    return null;
  }
}

Uint8List readEpubImage(EpubBookRef book, String path) {
  final image = book.content?.images[path];
  if (image == null ||
      image.contentMimeType?.toLowerCase().startsWith('image/') != true) {
    throw const FormatException('Unknown EPUB image.');
  }

  return readArchiveResource(
    image.getContentFileEntry().rawContent,
    _maxImageBytes,
  );
}

/// Keep ordinary chapters self-contained. For illustrated chapters over the
/// message budget, send layout metadata and fetch each visible image as bytes.
final class EpubImages {
  EpubImages(this.book);

  final EpubBookRef book;
  final _images = <Element, ({String path, String prefix, int size})>{};
  final _dimensions = <String, (int, int)?>{};
  // Limit the work spent inspecting raster headers in one chapter.
  var _remaining = 128 * 1024 * 1024;
  var _characters = 0;
  var _svgCharacters = 0;

  void add(Element element, String path) {
    final image = book.content!.images[path]!;
    final size = image.getContentFileEntry().size;
    if (size <= 0 || size > _maxImageBytes) {
      throw const FormatException('Unsupported archive resource size.');
    }
    final prefix = 'data:${image.contentMimeType};base64,';
    final encoded = prefix.length + ((size + 2) ~/ 3) * 4;
    _characters += encoded;
    // Complex SVG artwork has no standalone Flutter image block.
    if (element.localName == 'image') {
      _svgCharacters += encoded;
      if (_svgCharacters > _maxInlineCharacters) {
        throw const FormatException(
          'EPUB chapter images exceed the supported size.',
        );
      }
    }
    _images[element] = (path: path, prefix: prefix, size: size);
  }

  void apply() {
    for (final entry in _images.entries) {
      final element = entry.key;
      final image = entry.value;
      final svg = element.localName == 'image';
      final deferred = !svg && _characters > _maxInlineCharacters;
      late final bytes = readEpubImage(book, image.path);

      if (deferred) {
        element.attributes.remove('src');
        element.attributes['data-papyrus-image'] = image.path;
      } else {
        element.attributes[svg ? 'href' : 'src'] =
            '${image.prefix}${base64Encode(bytes)}';
      }
      if (svg) continue;

      final size = _dimensions.putIfAbsent(
        image.path,
        () => _measure(image.size, () => bytes),
      );
      if (size == null) continue;
      element.attributes['data-papyrus-width'] = size.$1.toString();
      element.attributes['data-papyrus-aspect'] = (size.$1 / size.$2)
          .toString();
    }
  }

  (int, int)? _measure(int size, Uint8List Function() load) {
    if (_remaining < size) return null;
    _remaining -= size;
    final bytes = load();
    try {
      final info = raster.findDecoderForData(bytes)?.startDecode(bytes);
      if (info == null) return null;
      if (info.width > 0 && info.height > 0) {
        return (info.width, info.height);
      }
    } catch (_) {
      // Keep declared dimensions and alt text for unsupported headers.
    }
    return null;
  }
}
