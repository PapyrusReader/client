import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as image;
import 'package:koni_archive_core/koni_archive_core.dart' as rar;
import 'package:koni_rar/koni_rar.dart';
import 'package:pdf/pdf.dart';

import 'archive_resource.dart';

const _maxEntries = 4096;
const _maxPages = 1500;
const _maxPageBytes = 32 * 1024 * 1024;
const _maxDecodedBytes = 384 * 1024 * 1024;
const _maxPdfBytes = 256 * 1024 * 1024;
const _maxEdge = 16384;
const _maxPixels = 24 * 1024 * 1024;
const _tooLarge = FormatException(
  'The comic archive exceeds the supported size.',
);

/// Build a transient page document inside the worker. Pages retain their
/// original dimensions and JPEG data; no library file or converted copy is saved.
Future<Uint8List> comicToPdf(Uint8List bytes, {required bool isRar}) async {
  if (bytes.length > _maxDecodedBytes) {
    throw _tooLarge;
  }

  final comic = _ComicDocument();

  if (isRar) {
    await _readRar(bytes, comic);
  } else {
    _readZip(bytes, comic);
  }

  return comic.save();
}

final class _ComicDocument {
  final _document = PdfDocument();
  int _count = 0;
  int _remainingBytes = _maxDecodedBytes;
  int _remainingPdfBytes = _maxPdfBytes;

  void reserveEntry(int length, {required bool page}) {
    final available = math.min(_maxPageBytes, _remainingBytes);

    if (length < 0 || length > available) {
      throw _tooLarge;
    }

    _remainingBytes -= length;

    if (!page) {
      return;
    }

    _count++;

    if (_count > _maxPages) {
      throw _tooLarge;
    }
  }

  void addPage(Uint8List bytes) {
    final decoder = image.findDecoderForData(bytes);
    final info = decoder?.startDecode(bytes);

    if (info == null) {
      throw const FormatException(
        'The comic archive contains an invalid page.',
      );
    }

    _validateDimensions(info);

    // JPEG stays encoded. Other formats are retained as RGB and an alpha mask
    // until the PDF is serialized. Allow space for each page's PDF objects.
    const pageOverhead = 4096;
    final retained = decoder is image.JpegDecoder
        ? bytes.length
        : info.width * info.height * 4;
    _remainingPdfBytes -= pageOverhead + retained;

    if (_remainingPdfBytes < 0) {
      throw _tooLarge;
    }

    final pageImage = PdfImage.file(_document, bytes: bytes);
    final width = pageImage.width.toDouble();
    final height = pageImage.height.toDouble();
    final page = PdfPage(_document, pageFormat: PdfPageFormat(width, height));
    page.getGraphics().drawImage(pageImage, 0, 0, width, height);
  }

  void _validateDimensions(image.DecodeInfo info) {
    for (final edge in [info.width, info.height]) {
      if (edge <= 0 || edge > _maxEdge) {
        throw _tooLarge;
      }
    }

    final pixels = info.width * info.height;

    if (math.max(1, info.numFrames) > _maxPixels ~/ pixels) {
      throw _tooLarge;
    }
  }

  Future<Uint8List> save() async {
    if (_count == 0) {
      throw const FormatException('The comic archive has no readable images.');
    }

    final pdf = await _document.save();

    if (pdf.length > _maxPdfBytes) {
      throw _tooLarge;
    }

    return pdf;
  }
}

Future<void> _readRar(Uint8List bytes, _ComicDocument comic) async {
  final source = rar.MemoryByteSource(bytes);
  rar.ArchiveReader? archive;

  try {
    archive = await const RarFormat().openReader(
      source,
      const rar.ArchiveReadOptions(
        maxEntrySize: _maxPageBytes,
        maxEntryCount: _maxEntries,
      ),
    );

    if (archive.entries.length > _maxEntries) {
      throw _tooLarge;
    }

    final pages = <rar.ArchiveEntry>[];

    // Solid archives may need to decode preceding non-image entries.
    for (final entry in archive.entries) {
      final page =
          entry.type == rar.ArchiveEntryType.file && isComicPage(entry.path);
      comic.reserveEntry(entry.uncompressedSize, page: page);

      if (page) {
        pages.add(entry);
      }
    }

    pages.sort((left, right) => compareComicPaths(left.path, right.path));

    for (final page in pages) {
      comic.addPage(await _readRarPage(archive, page));
    }
  } finally {
    await archive?.close();
    await source.close();
  }
}

Future<Uint8List> _readRarPage(
  rar.ArchiveReader archive,
  rar.ArchiveEntry page,
) async {
  final content = BytesBuilder(copy: false);

  await for (final chunk in archive.openRead(page)) {
    if (chunk.length > page.uncompressedSize - content.length) {
      throw _tooLarge;
    }

    content.add(chunk);
  }

  if (content.length != page.uncompressedSize) {
    throw const FormatException('Incomplete comic page.');
  }

  return content.takeBytes();
}

void _readZip(Uint8List bytes, _ComicDocument comic) {
  final files = InputMemoryStream(bytes);
  final directory = _zipDirectory(bytes);
  final pages = <ZipFile>[];
  var entries = 0;

  while (!directory.isEOS &&
      directory.readUint32() == ZipFileHeader.signature) {
    if (++entries > _maxEntries) {
      throw _tooLarge;
    }

    final header = ZipFileHeader()..read(directory, fileBytes: files);
    final file = header.file!;

    final page = isComicPage(file.filename);
    comic.reserveEntry(file.uncompressedSize, page: page);

    if (page) {
      pages.add(file);
    }
  }

  pages.sort((left, right) => compareComicPaths(left.filename, right.filename));

  for (final page in pages) {
    comic.addPage(readArchiveResource(page, _maxPageBytes));
  }
}

/// Read the ZIP directory one entry at a time so the count is enforced
/// before allocating the full index or decoding any entry contents.
InputMemoryStream _zipDirectory(Uint8List bytes) {
  final view = ByteData.sublistView(bytes);
  final offset = _zipFooter(view);
  final size = view.getUint32(offset + 12, Endian.little);
  final start = view.getUint32(offset + 16, Endian.little);

  if (view.getUint16(offset + 10, Endian.little) > _maxEntries ||
      start + size > offset) {
    throw _tooLarge;
  }

  return InputMemoryStream(bytes, offset: start, length: size);
}

int _zipFooter(ByteData view) {
  const footerSize = 22;
  const maxComment = 65535;
  final last = view.lengthInBytes - footerSize;
  final first = last > maxComment ? last - maxComment : 0;

  for (var offset = last; offset >= first; offset--) {
    if (view.getUint32(offset, Endian.little) == ZipDirectory.eocdSignature &&
        view.getUint16(offset + 20, Endian.little) == last - offset) {
      return offset;
    }
  }

  throw const FormatException('Missing comic ZIP directory.');
}

bool isComicPage(String path) {
  final segments = path.replaceAll('\\', '/').split('/');
  return !segments.any((part) => part.startsWith('.') || part == '__MACOSX') &&
      RegExp(
        r'\.(jpe?g|png|gif|webp|bmp)$',
        caseSensitive: false,
      ).hasMatch(path);
}

/// Natural ordering: page2 precedes page10, including nested chapter folders.
int compareComicPaths(String left, String right) {
  final parts = RegExp(r'\d+|\D+');
  final first = parts
      .allMatches(left.toLowerCase())
      .map((match) => match[0]!)
      .toList();
  final second = parts
      .allMatches(right.toLowerCase())
      .map((match) => match[0]!)
      .toList();

  for (var index = 0; index < first.length && index < second.length; index++) {
    final a = first[index];
    final b = second[index];
    final numeric = int.tryParse(a);
    final other = int.tryParse(b);
    final comparison = numeric != null && other != null
        ? numeric.compareTo(other)
        : a.compareTo(b);

    if (comparison != 0) {
      return comparison;
    }
  }

  final length = first.length.compareTo(second.length);
  return length != 0 ? length : left.compareTo(right);
}
