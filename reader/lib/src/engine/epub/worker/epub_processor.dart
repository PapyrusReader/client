import 'dart:typed_data';

import 'package:epub_pro/epub_pro.dart';
import 'package:html/dom.dart' as html_dom;
import 'package:kindle_unpack/kindle_unpack.dart';
import 'package:koni_archive_core/koni_archive_core.dart'
    show EncryptedArchiveException;

import '../../formats/comic_document.dart';
import '../../formats/reflow_document.dart';
import 'epub_content.dart';
import 'epub_fonts.dart';
import 'epub_images.dart';
import 'epub_package.dart';
import 'epub_styles.dart';

/// Pure Dart document session, shared by native isolates and browser workers.
final class EpubProcessor {
  EpubBookRef? _book;
  List<EpubChapterRef> _spine = const [];
  final _missing = <int>{};
  final Map<int, Map<String, Object?>> _chapters = {};

  Future<Map<String, Object?>> dispatch(
    String command,
    Object? argument,
  ) async {
    if (command == 'open') return _open(argument as Uint8List);
    if (command == 'open_txt') return _open(textToEpub(argument as Uint8List));
    if (command == 'open_mobi' || command == 'open_azw3') {
      return _open(kindleToEpub(argument as Uint8List));
    }
    if (command == 'prepare_cbz' || command == 'prepare_cbr') {
      return {
        'bytes': await comicToPdf(
          argument as Uint8List,
          isRar: command == 'prepare_cbr',
        ),
      };
    }
    if (command == 'font') {
      return readEpubFont(_book!, argument as String);
    }

    if (command == 'image') {
      final bytes = readEpubImage(_book!, argument as String);
      // The web transport transfers ownership. Never detach the ZIP buffer.
      return {
        'bytes': bytes.buffer.lengthInBytes == bytes.length
            ? bytes
            : Uint8List.fromList(bytes),
      };
    }
    if (command == 'chapter') return _chapter(argument as int);
    throw ArgumentError('Unknown EPUB worker command: $command');
  }

  Future<Map<String, Object?>> _open(Uint8List bytes) async {
    final book = await openEpubPackage(bytes);
    final metadata = book.schema?.package?.metadata;
    if (metadata?.metaItems.any(
          (item) =>
              (item.property == 'rendition:layout' ||
                  item.name == 'rendition:layout') &&
              (item.content == 'pre-paginated' ||
                  item.attributes['content'] == 'pre-paginated'),
        ) ??
        false) {
      throw const EpubProcessingException(
        'unsupportedFixedLayout',
        'Fixed-layout EPUB documents are not supported.',
      );
    }
    final points = book.schema?.navigation?.navMap?.points;
    // getChapters validates every optional navigation target against the raw
    // manifest keys. A stale link must not prevent reading a valid spine.
    late final chapters = book.getChapters();
    final package = book.schema?.package;
    final html = book.content?.html ?? {};
    final manifest = {
      for (final item in package?.manifest?.items ?? <EpubManifestItem>[])
        item.id: item,
    };
    final spine = <EpubChapterRef>[];
    final filteredSpine = <int>[];

    // Keep the entire spine in publication order, including auxiliary covers.
    // epub_pro reports explicit linear="yes" as false. Only use its filtered
    // order to identify saved positions that skipped those chapters.
    for (final item in package?.spine?.items ?? <EpubSpineItemRef>[]) {
      final path = manifest[item.idRef]?.href;
      if (path == null) continue;
      if (item.isLinear) filteredSpine.add(spine.length);

      // Missing sections retain their indices so saved locations stay valid.
      final content = html[path];
      spine.add(
        EpubChapterRef(
          contentFileName: path,
          epubTextContentFileRef: content,
          title: path,
        ),
      );
    }
    if (spine.isEmpty) {
      final seen = <String>{};
      void visit(EpubChapterRef chapter) {
        final path = chapter.contentFileName?.split('#').first;
        if (path != null && seen.add(path)) spine.add(chapter);
        for (final child in chapter.subChapters) {
          visit(child);
        }
      }

      for (final chapter in chapters) {
        visit(chapter);
      }
    }
    if (spine.isEmpty) {
      throw const FormatException('The EPUB has no readable spine.');
    }
    Map<String, Object?> toc(EpubChapterRef chapter) {
      final path = chapter.contentFileName?.split('#').first;
      final index = spine.indexWhere((item) => item.contentFileName == path);
      return {
        'title': chapter.title ?? 'Chapter',
        'index': index < 0 ? 0 : index,
        'anchor': chapter.anchor,
        'children': chapter.subChapters.map(toc).toList(),
      };
    }

    final tableOfContents = points == null || points.isEmpty
        ? chapters.map(toc).toList()
        : epubNavigation(book, spine, points);
    _book = book;
    _spine = spine;
    _chapters.clear();
    _missing.clear();
    final lengths = <int>[];
    final targets = await _pageTargets(book);
    final pages = <List<int>>[];
    var start = 0;

    for (final chapter in spine) {
      try {
        final raw = await chapter.readHtmlContent();
        final sanitized = await _sanitize(
          raw,
          chapter,
          book,
          embedImages: false,
        );
        final breaks = <int, int>{};
        final content = collectEpubContent(sanitized, pageBreaks: breaks);
        final length = content['length'] as int;
        final anchors = content['anchors'] as Map<String, int>;
        final chapterTargets =
            targets[decodedEpubPath(chapter.contentFileName ?? '')];

        if (chapterTargets != null) {
          for (final entry in chapterTargets.entries) {
            final offset = entry.key.isEmpty ? 0 : anchors[entry.key];

            if (offset != null) breaks[offset] = entry.value;
          }
        }

        for (final offset in breaks.keys.toList()..sort()) {
          if (offset < length) pages.add([start + offset, breaks[offset]!]);
        }

        lengths.add(length);
      } catch (_) {
        // Distinguish an absent ZIP entry from a corrupt or unsupported file.
        // Leave genuine parsing errors to the foreground chapter request.
        final file = html[chapter.contentFileName];
        if (file != null) {
          try {
            file.getContentFileEntry();
          } on Exception {
            _missing.add(lengths.length);
          }
        }
        lengths.add(0);
      }

      start += lengths.last > 0 ? lengths.last : 1;
    }

    if (_missing.length == spine.length) {
      throw const FormatException('All EPUB sections are missing.');
    }
    return {
      'count': spine.length,
      'paths': [for (final chapter in spine) chapter.contentFileName ?? ''],
      if (filteredSpine.isNotEmpty &&
          filteredSpine.last >= filteredSpine.length)
        'filteredSpine': filteredSpine,
      'toc': tableOfContents,
      'lengths': lengths,
      'pages': pages,
    };
  }

  Future<Map<String, Map<String, int>>> _pageTargets(EpubBookRef book) async {
    final targets = <String, Map<String, int>>{};

    void add(String base, String? href, int? number) {
      if (number == null || href == null || href.isEmpty) return;
      final uri = Uri.tryParse(href);

      if (uri == null || uri.hasScheme || uri.hasAuthority) {
        return;
      }

      try {
        final path = uri.path.isEmpty
            ? base
            : _resolvePath(base, Uri.decodeComponent(uri.path));
        final anchor = Uri.decodeComponent(uri.fragment);
        (targets[path] ??= {})[anchor] = number;
      } on FormatException {
        // Ignore an invalid link without losing the rest of the page list.
      }
    }

    for (final item
        in book.schema?.package?.manifest?.items ?? <EpubManifestItem>[]) {
      final path = item.href;
      final ncx = item.mediaType == 'application/x-dtbncx+xml';
      final navDocument =
          item.properties?.split(RegExp(r'\s+')).contains('nav') == true;

      if (path == null || (!ncx && !navDocument)) continue;

      try {
        final source = await book.content?.allFiles[path]?.readContentAsText();

        if (source == null || (ncx && !source.contains('pageList'))) continue;
        final document = parseEpubMarkup(source);

        if (ncx) {
          // Read the original links. Some decoded NCX targets retain only labels.
          for (final target in document.querySelectorAll(
            'pagelist pagetarget',
          )) {
            // Front matter can have Roman labels and a separate numeric sequence.
            if (target.attributes['type'] == 'front') continue;
            add(
              path,
              target.querySelector('content')?.attributes['src'],
              parsePageNumber(target.querySelector('navlabel text')?.text) ??
                  parsePageNumber(target.attributes['value']),
            );
          }

          continue;
        }

        for (final nav in document.querySelectorAll('nav')) {
          if (nav.attributes['epub:type']
                      ?.split(RegExp(r'\s+'))
                      .contains('page-list') !=
                  true &&
              nav.attributes['role'] != 'doc-pagelist') {
            continue;
          }

          for (final link in nav.querySelectorAll('a[href]')) {
            add(
              path,
              link.attributes['href'],
              parsePageNumber(link.text) ??
                  parsePageNumber(link.attributes['aria-label']) ??
                  parsePageNumber(link.attributes['title']),
            );
          }
        }
      } catch (_) {
        // Optional navigation resources may be missing in otherwise readable books.
      }
    }

    return targets;
  }

  Future<Map<String, Object?>> _chapter(int index) async {
    final cached = _chapters.remove(index);
    if (cached != null) {
      _chapters[index] = cached;
      return cached;
    }
    if (_book == null || index < 0 || index >= _spine.length) {
      throw const FormatException('Chapter is outside the EPUB spine.');
    }
    if (_missing.contains(index)) {
      // A notice is navigable but contributes no text or reading coverage.
      const notice = 'This section is missing from the EPUB file.';
      return {
        'missing': true,
        'html': '<p>$notice</p>',
        'length': 0,
        'anchors': <String, int>{},
        'blocks': [
          {'kind': 'missing', 'offset': 0, 'length': 0, 'alt': notice},
        ],
      };
    }
    final chapter = _spine[index];
    final raw = await chapter.readHtmlContent();
    final styles = EpubStyles(
      chapterPath: chapter.contentFileName ?? '',
      resolveImage: (base, source) => epubBackgroundImage(_book!, base, source),
    );

    final sanitized = await _sanitize(raw, chapter, _book!, styles: styles);
    final content = collectEpubContent(sanitized, styles: styles);
    final result = <String, Object?>{'html': sanitized, ...content};
    _chapters[index] = result;
    // Bound by both count and encoded chapter size; a large chapter is returned
    // but not retained in addition to its engine copy.
    var size = _chapters.values.fold<int>(
      0,
      (sum, value) => sum + (value['html'] as String).length,
    );
    while (_chapters.length > 3 || size > 4 * 1024 * 1024) {
      final removed = _chapters.remove(_chapters.keys.first)!;
      size -= (removed['html'] as String).length;
    }
    return result;
  }

  Future<void> _readStyles(
    html_dom.Document document,
    EpubStyles styles,
    String path,
    EpubBookRef book,
  ) async {
    var remaining = 512 * 1024;

    for (final element in document.querySelectorAll(
      'style, link[rel~="stylesheet"]',
    )) {
      if (element.attributes['media'] == 'print') {
        continue;
      }

      if (element.localName == 'style') {
        final source = element.text;

        if (source.length <= remaining) {
          remaining -= source.length;
          styles.add(source, path);
        }

        continue;
      }

      final uri = Uri.tryParse(element.attributes['href'] ?? '');

      if (uri == null ||
          uri.hasScheme ||
          uri.hasAuthority ||
          uri.path.isEmpty) {
        continue;
      }

      try {
        final resolved = _resolvePath(path, Uri.decodeComponent(uri.path));
        final file = book.content?.css[resolved];

        if (file == null || file.getContentFileEntry().size > remaining) {
          continue;
        }

        final source = await file.readContentAsText();
        remaining -= source.length;
        styles.add(source, resolved);
      } catch (_) {
        // Missing or malformed optional resources do not invalidate the text.
      }
    }
  }

  Future<String> _sanitize(
    String raw,
    EpubChapterRef chapter,
    EpubBookRef book, {
    bool embedImages = true,
    EpubStyles? styles,
  }) async {
    final document = parseEpubMarkup(raw);
    final images = EpubImages(book);

    // Gutenberg and Calibre commonly wrap a raster cover in an SVG image.
    // Normalize that wrapper before applying the regular image sanitizer.
    for (final svg in document.querySelectorAll('svg').toList()) {
      final images = svg.querySelectorAll('image');

      if (images.length != 1 ||
          svg
              .querySelectorAll('*')
              .any(
                (element) => !const {
                  'image',
                  'title',
                  'desc',
                }.contains(element.localName),
              )) {
        continue;
      }

      final image = images.single;
      final source =
          image.attributes['href'] ??
          image.attributes.entries
              .where(
                (entry) =>
                    entry.key.toString() == 'xlink:href' ||
                    entry.key.toString() == 'href',
              )
              .map((entry) => entry.value)
              .firstOrNull;
      final replacement = html_dom.Element.tag('img');
      replacement.attributes['src'] = source ?? '';
      replacement.attributes['alt'] =
          svg.querySelector('title')?.text ?? 'Cover';

      for (final dimension in ['width', 'height']) {
        final value = image.attributes[dimension];

        if (value != null) {
          replacement.attributes[dimension] = value;
        }
      }

      svg.replaceWith(replacement);
    }

    if (styles != null) {
      await _readStyles(document, styles, chapter.contentFileName ?? '', book);
    }

    const blockedTags = {
      'script',
      'form',
      'iframe',
      'object',
      'embed',
      'input',
      'button',
      'link',
      'style',
      'video',
      'audio',
      'source',
      'track',
      'use',
      'foreignObject',
      'animate',
      'animateMotion',
      'animateTransform',
      'set',
    };
    for (final tag in blockedTags) {
      for (final element in document.querySelectorAll(tag).toList()) {
        element.remove();
      }
    }

    for (final element in document.querySelectorAll('*').toList()) {
      final isSvgImage = element.localName == 'image';
      final imageSource = isSvgImage
          ? element.attributes.entries
                .where(
                  (entry) => const {
                    'href',
                    'xlink:href',
                  }.contains(entry.key.toString()),
                )
                .map((entry) => entry.value)
                .firstOrNull
          : element.attributes['src'];
      if (element.localName == 'hr') {
        styles?.rememberRuleStyle(element.attributes['style']);
      }

      _sanitizeAttributes(element);
      if (element.localName != 'img' && !isSvgImage) {
        continue;
      }

      element.attributes.remove('data-papyrus-image');
      element.attributes.remove('data-papyrus-width');
      element.attributes.remove('data-papyrus-aspect');
      final source = imageSource?.trim();
      final uri = source == null ? null : Uri.tryParse(source);
      if (source == null ||
          source.isEmpty ||
          source.startsWith('//') ||
          uri == null ||
          uri.hasScheme) {
        element.remove();
        continue;
      }

      final resolved = _resolvePath(
        chapter.contentFileName ?? '',
        Uri.decodeComponent(uri.path),
      );
      final image = book.content?.images.entries
          .where((entry) => _normalized(entry.key) == _normalized(resolved))
          .firstOrNull;
      if (image == null) {
        element.remove();
        continue;
      }

      final mime = image.value.contentMimeType ?? 'application/octet-stream';
      if (!mime.toLowerCase().startsWith('image/')) {
        element.remove();
        continue;
      }
      if (embedImages) images.add(element, image.key);
    }
    images.apply();
    return document.outerHtml;
  }

  void _sanitizeAttributes(html_dom.Element element) {
    for (final name in element.attributes.keys.toList()) {
      final normalizedName = name.toString().toLowerCase();
      if (normalizedName.startsWith('on') ||
          normalizedName == 'srcset' ||
          normalizedName == 'xlink:href' ||
          (normalizedName != 'style' &&
              RegExp(
                r'url\s*\(',
                caseSensitive: false,
              ).hasMatch(element.attributes[name]!) &&
              !RegExp(
                r'''^url\(\s*(['"]?)#[\w:.-]+\1\s*\)$''',
              ).hasMatch(element.attributes[name]!))) {
        element.attributes.remove(name);
      }
    }

    final style = element.attributes['style'];
    if (style != null) {
      final declarations = style
          .split(';')
          .map((declaration) => declaration.trim())
          .where(
            (declaration) =>
                declaration.isNotEmpty &&
                !RegExp(
                  r'(?:url\s*\(|@import|expression\s*\()',
                  caseSensitive: false,
                ).hasMatch(declaration),
          )
          .toList();
      if (declarations.isEmpty) {
        element.attributes.remove('style');
      } else {
        element.attributes['style'] = declarations.join('; ');
      }
    }

    for (final attribute in const ['poster', 'background']) {
      element.attributes.remove(attribute);
    }
    if (element.localName != 'img') {
      element.attributes.remove('src');
    }

    final href = element.attributes['href'];
    if (href == null) {
      return;
    }
    if (element.localName != 'a' || !_isSafeLink(href)) {
      element.attributes.remove('href');
    }
  }

  bool _isSafeLink(String href) {
    final normalized = href
        .replaceAll(RegExp(r'[\u0000-\u0020]+'), '')
        .toLowerCase();
    return !normalized.startsWith('javascript:') &&
        !normalized.startsWith('data:') &&
        !normalized.startsWith('vbscript:') &&
        !normalized.startsWith('file:');
  }

  String _resolvePath(String chapterPath, String relative) {
    final parts = chapterPath.split('/')..removeLast();
    for (final part in relative.split('/')) {
      if (part == '..') {
        if (parts.isNotEmpty) {
          parts.removeLast();
        }
      } else if (part != '.' && part.isNotEmpty) {
        parts.add(part);
      }
    }
    return parts.join('/');
  }

  String _normalized(String path) =>
      path.replaceFirst(RegExp(r'^OEBPS/'), '').replaceFirst(RegExp(r'^/'), '');
}

final class EpubProcessingException implements Exception {
  const EpubProcessingException(this.code, this.message);
  final String code;
  final String message;
}

Future<Map<String, Object?>> processEpubMessage(
  EpubProcessor processor,
  Map<String, Object?> message,
) async {
  try {
    return {
      'id': message['id'],
      'result': await processor.dispatch(
        message['command'] as String,
        message['argument'],
      ),
    };
  } on EpubProcessingException catch (error) {
    return {'id': message['id'], 'error': error.code, 'message': error.message};
  } on HeaderException catch (error) {
    return {
      'id': message['id'],
      'error': error.message.contains('encrypted')
          ? 'encryptedDocument'
          : 'invalidDocument',
      'message': error.message.contains('encrypted')
          ? 'This book is encrypted. Open a DRM-free copy.'
          : 'The Kindle document is invalid or malformed.',
    };
  } on EncryptedArchiveException {
    return {
      'id': message['id'],
      'error': 'encryptedDocument',
      'message': 'This comic archive requires a password.',
    };
  } catch (_) {
    return {
      'id': message['id'],
      'error': 'invalidDocument',
      'message': 'The book document or chapter is invalid or malformed.',
    };
  }
}
