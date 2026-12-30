import 'dart:math' as math;

import 'package:characters/characters.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as parser;

import 'epub_styles.dart';
import 'epub_tables.dart';

final _pageLabel = RegExp(
  r'^(?:page\s*)?[{\[]?(\d+)[}\]]?$',
  caseSensitive: false,
);

int? parsePageNumber(String? label) {
  final digits = _pageLabel.firstMatch(label?.trim() ?? '')?.group(1);
  final number = digits == null ? null : int.tryParse(digits);
  return number != null && number > 0 ? number : null;
}

// In HTML, a self-closing XHTML title otherwise consumes the entire body.
final _emptyTitle = RegExp(
  r"""<title(?:\s(?:[^>"'/]|"[^"]*"|'[^']*')*)?/>""",
  caseSensitive: false,
);

/// Guard both the HTML library's recursive selectors and the semantic walk.
Document parseEpubMarkup(String html) {
  final document = parser.parse(
    html.replaceAllMapped(_emptyTitle, (match) {
      final tag = match[0]!;
      return '${tag.substring(0, tag.length - 2)}></title>';
    }),
  );
  const maxDepth = 128;

  void checkDepth(Node node, int depth) {
    if (depth > maxDepth) {
      throw const FormatException('EPUB markup is nested too deeply.');
    }

    for (final child in node.nodes) {
      if (child is Element) {
        checkDepth(child, depth + 1);
      }
    }
  }

  checkDepth(document, 0);
  return document;
}

/// Styling never changes the normalized text used for anchors and locators.
Map<String, Object?> collectEpubContent(
  String html, {
  Map<int, int>? pageBreaks,
  EpubStyles? styles,
}) {
  final document = parseEpubMarkup(html);
  final body = document.body;
  final properties = styles?.resolve(document);
  var paragraph = const <String, Object?>{};
  final blocks = <Map<String, Object?>>[];
  final anchors = <String, int>{};
  var offset = 0;
  final runs = <Map<String, Object?>>[];
  String kind = 'p';
  var preformatted = false;
  EpubTable? table;
  var tableId = 0;
  var nestedTables = 0;
  int currentOffset() =>
      offset +
      runs.fold<int>(0, (sum, run) => sum + (run['text'] as String).length);
  final listCounters = <Element, int>{};

  String listMarker(Element item) {
    Element? owner = item.parent;
    while (owner != null &&
        !const {'ol', 'ul', 'menu'}.contains(owner.localName)) {
      owner = owner.parent;
    }
    if (owner == null || owner.localName != 'ol') return '• ';
    final reversed = owner.attributes.containsKey('reversed');
    final number =
        int.tryParse(item.attributes['value']?.trim() ?? '') ??
        listCounters[owner] ??
        int.tryParse(owner.attributes['start']?.trim() ?? '') ??
        (reversed
            ? owner.children.where((child) => child.localName == 'li').length
            : 1);
    listCounters[owner] = number + (reversed ? -1 : 1);
    return '$number. ';
  }

  // Split display fragments at a rule only after normalizing the complete
  // paragraph. Rules never create or consume a character in the locator.
  final dividers = <int, List<Map<String, Object?>>>{};

  void emitParagraph(String text) {
    final chunks = _ParagraphChunks(text);
    var start = 0;

    while (start < text.length) {
      if (dividers.remove(offset + start) case final rules?) {
        blocks.addAll(rules);
      }

      final limit = dividers.isEmpty
          ? text.length
          : dividers.keys.first - offset;
      final end = chunks.nextEnd(start, limit);
      blocks.add({
        'kind': kind,
        ..._paragraphFormatting(paragraph, start),
        'offset': offset + start,
        'length': end - start,
        'runs': _sliceRuns(runs, start, end),
        'paragraphEnd': end == text.length,
      });
      start = end;
    }

    offset += text.length + 1;
  }

  void flush() {
    if (runs.any((run) => (run['text'] as String).trim().isNotEmpty)) {
      emitParagraph(runs.map((run) => run['text'] as String).join());
    }

    blocks.addAll(dividers.values.expand((rules) => rules));
    dividers.clear();
    runs.clear();
  }

  void text(String value, Map<String, Object?> style) {
    if (!preformatted) {
      value = value.replaceAll(RegExp(r'\s+'), ' ');
      if (runs.isEmpty) value = value.trimLeft();
    }
    if (value.isEmpty) return;
    runs.add({
      'text': value,
      'font': ?styles?.fonts.slot(style),
      for (final key in [
        'bold',
        'italic',
        'underline',
        'strike',
        'code',
        'link',
        'href',
      ])
        if (style.containsKey(key)) key: style[key],
      if (style['scale'] != paragraph['scale']) 'scale': style['scale'],
    });
  }

  void recordAnchor(Element node) {
    final id = node.id.isEmpty ? node.attributes['name'] : node.id;
    if (id != null && id.isNotEmpty) {
      anchors[id] = currentOffset();
    }

    if (pageBreaks == null) return;
    final number = _pageBreakNumber(node);
    if (number != null) pageBreaks[currentOffset()] = number;
  }

  void addImage(Element node, Map<String, Object?> style) {
    final src = node.attributes['src'];

    final path = node.attributes['data-papyrus-image'];
    if (src == null && path == null) {
      return;
    }

    blocks.add({
      'kind': 'image',
      'offset': offset,
      'length': 1,
      'src': ?src,
      'imagePath': ?path,
      'href': ?style['href'],
      'alt': node.attributes['alt'] ?? 'Illustration',
      'aspect': _imageAspect(node),
      if (properties != null)
        'style': {
          'align': style['align'] ?? 'center',
          'boxes': _imageBoxes(node, properties, style),
        },
    });
    offset += 2;
  }

  void addRule(Element node, Map<String, String>? declarations) {
    final rule = epubRuleStyle(node, declarations);
    if (rule == null) return;
    final at = currentOffset();
    final divider = <String, Object?>{
      'kind': 'hr',
      'offset': at,
      'length': 0,
      'imagePath': ?rule.remove('imagePath'),
      'style': rule,
    };

    table?.recordRule(divider);

    if (runs.isEmpty) {
      blocks.add(divider);
    } else {
      (dividers[at] ??= []).add(divider);
    }
  }

  // Coalesce adjacent CSS breaks, including empty divider paragraphs.
  // Publisher page numbers are recorded independently in recordAnchor.
  void pageBoundary() {
    if (blocks.isNotEmpty && runs.isEmpty) {
      blocks.last['breakAfter'] = true;
    }
  }

  void visit(Node node, Map<String, Object?> inherited) {
    if (node is Text) {
      text(node.data, inherited);
      return;
    }
    if (node is! Element) return;
    final tag = node.localName ?? '';
    final isBlock = const {
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'p',
      'div',
      'li',
      'blockquote',
      'pre',
      'tr',
      'figure',
    }.contains(tag);
    final previousKind = kind;
    final previousPre = preformatted;
    if (isBlock) {
      flush();
      kind = tag;
      preformatted = tag == 'pre';
    }

    recordAnchor(node);

    if (tag == 'img') {
      flush();
    }

    final declarations = properties?[node];

    if (tag == 'hr' && _hiddenRule(node, properties)) {
      return;
    }

    final canBreak =
        isBlock ||
        const {
          'img',
          'section',
          'article',
          'hr',
          'header',
          'footer',
          'aside',
        }.contains(tag);

    if (canBreak && forcesEpubPage(declarations?['break-before'])) {
      pageBoundary();
    }

    if (tag == 'hr') addRule(node, declarations);

    final style = _elementStyle(node, inherited, declarations);
    final previousParagraph = paragraph;

    if (isBlock) {
      paragraph = epubParagraphStyle(style, declarations);
    }

    if (tag == 'br') runs.add({'text': '\n', ...style});
    if (tag == 'li') text(listMarker(node), style);

    final isCell = const {'td', 'th'}.contains(tag);
    if (runs.isNotEmpty && isCell) {
      text('  |  ', style);
    }

    if (tag == 'table') {
      if (table == null) {
        table = EpubTable(tableId++);
      } else {
        nestedTables++;
      }
    }
    final row = nestedTables == 0 && tag == 'tr' ? table : null;
    final cell = nestedTables == 0 && isCell ? table : null;
    final first = blocks.length;
    final start = offset;
    row?.startRow();
    cell?.startCell(node, declarations, currentOffset());
    if (tag == 'img') {
      addImage(node, style);
    } else {
      for (final child in node.nodes) {
        visit(child, style);
      }
    }
    if (isBlock) {
      flush();
      paragraph = previousParagraph;
      kind = previousKind;
      preformatted = previousPre;
    }

    cell?.finishCell(currentOffset());
    row?.finishRow(blocks, first, start, offset);
    if (tag == 'table') {
      if (nestedTables > 0) {
        nestedTables--;
      } else {
        table = null;
      }
    }

    if (canBreak && forcesEpubPage(declarations?['break-after'])) {
      pageBoundary();
    }
  }

  if (body != null) {
    final inherited = <String, Object?>{};

    for (final element in [document.documentElement, body]) {
      if (element != null) recordAnchor(element);
      if (properties?[element] case final declarations?) {
        applyEpubStyle(inherited, declarations);
      }
    }

    paragraph = epubParagraphStyle(inherited, null);

    for (final node in body.nodes) {
      visit(node, inherited);
    }
  }
  flush();
  return {
    'blocks': blocks,
    'anchors': anchors,
    'length': offset,
    if (styles != null && styles.fonts.candidates.isNotEmpty)
      'fonts': styles.fonts.candidates,
  };
}

bool _hiddenRule(Element rule, Map<Element, Map<String, String>>? properties) {
  for (Element? node = rule; node != null; node = node.parent) {
    final css = properties?[node];

    if (node.attributes.containsKey('hidden') ||
        css?['display'] == 'none' ||
        css?['visibility'] == 'hidden') {
      return true;
    }
  }

  return false;
}

double? _imageAspect(Element node) {
  final measured = double.tryParse(
    node.attributes['data-papyrus-aspect'] ?? '',
  );

  if (measured != null && measured.isFinite && measured > 0) {
    return measured;
  }

  final width = double.tryParse(node.attributes['width'] ?? '') ?? 0;
  final height = double.tryParse(node.attributes['height'] ?? '') ?? 0;
  final ratio = width / height;
  return ratio.isFinite && ratio > 0 ? ratio : null;
}

// Preserve the containing boxes of an illustration. A full-width image
// inside a narrow wrapper must be measured against that wrapper.
List<Map<String, Object?>> _imageBoxes(
  Element image,
  Map<Element, Map<String, String>> properties,
  Map<String, Object?> style,
) {
  final boxes = <Map<String, Object?>>[];
  final scale = style['scale'] as double? ?? 1.0;
  var first = true;
  var last = true;

  for (
    Element? node = image;
    node != null && node.localName != 'body';
    node = node.parent
  ) {
    final box = epubImageBox(node, properties[node], scale);

    if (!first) {
      box.remove('top');
      box.remove('padding-top');
    }

    if (!last) {
      box.remove('bottom');
      box.remove('padding-bottom');
    }

    if (box.isNotEmpty) boxes.add(box);
    first = first && node.previousElementSibling == null;
    last = last && node.nextElementSibling == null;
  }

  return boxes.reversed.toList();
}

Map<String, Object?> _elementStyle(
  Element node,
  Map<String, Object?> inherited,
  Map<String, String>? declarations,
) {
  final tag = node.localName;
  final link = tag == 'a' && node.attributes.containsKey('href');

  final heading = const {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'}.contains(tag);

  final style = <String, Object?>{
    ...inherited,
    if (const {'strong', 'b', 'th'}.contains(tag)) 'bold': true,
    if (const {'em', 'i'}.contains(tag)) 'italic': true,
    if (tag == 'u' || link) 'underline': true,
    if (link) ...{'link': true, 'href': node.attributes['href']},
    if (const {'s', 'del'}.contains(tag)) 'strike': true,
    if (const {'code', 'pre'}.contains(tag)) 'code': true,
  };

  if (heading) {
    // The renderer supplies heading defaults unless the heading overrides them.
    style.remove('bold');

    if (declarations?['font-size'] == null) {
      style.remove('scale');
    }
  }

  if (declarations != null) {
    applyEpubStyle(style, declarations);
  }

  return style;
}

int? _pageBreakNumber(Element node) {
  if (!_isPageBreak(node)) return null;

  return parsePageNumber(node.attributes['title']) ??
      parsePageNumber(node.attributes['aria-label']) ??
      parsePageNumber(node.text);
}

bool _isPageBreak(Element node) =>
    node.attributes['role'] == 'doc-pagebreak' ||
    node.attributes['epub:type']?.split(RegExp(r'\s+')).contains('pagebreak') ==
        true;

/// Keep UTF-16 offsets while splitting long paragraphs at grapheme boundaries.
/// Most paragraphs fit in a single block and need no character scan.
final class _ParagraphChunks {
  _ParagraphChunks(this.text);

  final String text;
  late final _characters = text.characters.iterator;
  int _boundary = 0;

  static const _maxLength = 4096;

  int _preferredEnd(int start) {
    final end = start + _maxLength;
    final space = text.substring(start, end).lastIndexOf(RegExp(r'\s'));
    return space > _maxLength ~/ 2 ? start + space + 1 : end;
  }

  int nextEnd(int start, int limit) {
    if (limit - start <= _maxLength) return limit;

    final preferred = _preferredEnd(start);
    var previous = _boundary;

    while (_boundary < preferred && _characters.moveNext()) {
      previous = _boundary;
      _boundary += _characters.current.length;
    }

    if (_boundary == preferred || previous <= start) {
      return math.min(limit, _boundary);
    }

    return previous;
  }
}

List<Map<String, Object?>> _sliceRuns(
  List<Map<String, Object?>> runs,
  int start,
  int end,
) {
  final slice = <Map<String, Object?>>[];
  var runOffset = 0;

  for (final run in runs) {
    final value = run['text'] as String;
    final from = math.max(0, start - runOffset);
    final to = math.min(value.length, end - runOffset);
    if (to > from) slice.add({...run, 'text': value.substring(from, to)});
    runOffset += value.length;
    if (runOffset >= end) break;
  }

  return slice;
}

// Long paragraphs are split into worker blocks before pagination.
Map<String, Object?> _paragraphFormatting(
  Map<String, Object?> paragraph,
  int start,
) {
  if (paragraph.isEmpty) {
    return const {};
  }

  return {
    'style': start == 0
        ? paragraph
        : {...paragraph, 'indent': 0.0, 'top': 0.0, 'padding-top': 0.0},
  };
}
