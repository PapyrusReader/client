import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:epub_pro/epub_pro.dart';

import '../../formats/archive_resource.dart';
import 'epub_content.dart';

Future<EpubBookRef> openEpubPackage(Uint8List bytes) async {
  try {
    return await EpubReader.openBook(bytes);
  } on Exception catch (error) {
    // Some EPUB 2 packages declare the container version on the OPF too.
    // Retry only that specific mismatch, without modifying the host's bytes.
    if (error.toString() != 'Exception: Unsupported EPUB version: 1.0.') {
      rethrow;
    }

    final archive = ZipDecoder().decodeBytes(bytes);
    final repaired = _repairPackage(archive);
    if (repaired == null) rethrow;
    archive.add(repaired);
    return EpubReader.openBook(ZipEncoder().encodeBytes(archive));
  }
}

ArchiveFile? _repairPackage(Archive archive) {
  final entry = _packageEntry(archive);
  if (entry == null) return null;
  final opf = utf8.decode(
    readArchiveResource(entry.rawContent, 4 * 1024 * 1024),
  );
  if (!_mislabeledEpub2(opf)) return null;

  final version = RegExp(
    r'''(<package\s[^>]*?\bversion\s*=\s*["'])1\.0(["'])''',
  );
  final repaired = opf.replaceFirstMapped(version, (m) => '${m[1]}2.0${m[2]}');
  return repaired == opf ? null : ArchiveFile.string(entry.name, repaired);
}

ArchiveFile? _packageEntry(Archive archive) {
  final container = archive.findFile('META-INF/container.xml');
  if (container == null) return null;
  final document = parseEpubMarkup(
    utf8.decode(readArchiveResource(container.rawContent, 256 * 1024)),
  );
  final path = document.querySelector('rootfile')?.attributes['full-path'];
  return path == null ? null : archive.findFile(path);
}

bool _mislabeledEpub2(String opf) {
  final package = parseEpubMarkup(opf).querySelector('package');
  if (package == null || package.attributes['version'] != '1.0') return false;

  return package.attributes['xmlns'] == 'http://www.idpf.org/2007/opf' &&
      package.querySelector('spine[toc]') != null;
}

// The content map is keyed by the original manifest href, while navigation
// targets and ZIP entries can use either escaped or literal characters.
String decodedEpubPath(String path) {
  try {
    return Uri.decodeComponent(path);
  } on ArgumentError {
    return path;
  } on FormatException {
    return path;
  }
}

List<Map<String, Object?>> epubNavigation(
  EpubBookRef book,
  List<EpubChapterRef> spine,
  List<EpubNavigationPoint> points,
) {
  final package = book.schema!.package!;
  final items = package.manifest!.items;
  final ncx = package.version == EpubVersion.epub2;
  final navigation = items
      .where(
        (item) => ncx
            ? item.id == package.spine?.tableOfContents
            : item.properties?.split(RegExp(r'\s+')).contains('nav') == true,
      )
      .firstOrNull;
  final base = decodedEpubPath(navigation?.href ?? '');
  final indices = <String, int>{};
  for (var index = 0; index < spine.length; index++) {
    final path = spine[index].contentFileName;
    if (path != null) indices.putIfAbsent(decodedEpubPath(path), () => index);
  }

  int? target(Uri uri) {
    if (uri.hasScheme || uri.hasAuthority) return null;
    final path = decodedEpubPath(uri.path);
    if (path.isEmpty) return indices[base];

    // NCX links are relative to the NCX. For EPUB 3, epub_pro has already
    // prefixed the nav directory except for its first archive component.
    if (ncx) {
      return indices[decodedEpubPath(Uri(path: base).resolveUri(uri).path)] ??
          indices[path];
    }
    if ((book.schema!.contentDirectoryPath ?? '').isEmpty &&
        base.contains('/')) {
      final root = base.split('/').first;
      return indices['$root/$path'] ?? indices[path];
    }
    return indices[path];
  }

  List<Map<String, Object?>> visit(List<EpubNavigationPoint> entries) {
    final result = <Map<String, Object?>>[];
    for (final point in entries) {
      final children = visit(point.childNavigationPoints);
      final source = point.content?.source;
      final uri = source == null || source.isEmpty
          ? null
          : Uri.tryParse(source);
      final index = uri == null ? null : target(uri);
      if (index == null) {
        result.addAll(children);
        continue;
      }

      final title = point.navigationLabels
          .map((label) => label.text?.trim() ?? '')
          .firstWhere((title) => title.isNotEmpty, orElse: () => 'Chapter');
      result.add({
        'title': title,
        'index': index,
        'anchor': uri!.hasFragment ? decodedEpubPath(uri.fragment) : null,
        'children': children,
      });
    }
    return result;
  }

  return visit(points);
}
