import 'dart:math' as math;

import 'package:html/dom.dart';

typedef _Block = Map<String, Object?>;

/// The original text walk is the authority for offsets, including whitespace,
/// paragraph boundaries and the separators used by older reader versions.
/// Partition that output by cell so bookmarks never depend on table geometry.
final class EpubTable {
  EpubTable(this.id);

  final int id;
  final _widths = <double?>[];
  final _occupied = <int, int>{};
  var _row = 0;
  var _column = 0;
  final _cells = <_Block>[];
  final _ruleOwners = <_Block, _Block>{};

  // Adjacent cells can have the same text range when they contain only rules.
  void recordRule(Map<String, Object?> rule) {
    if (_cells.isNotEmpty && !_cells.last.containsKey('end')) {
      _ruleOwners[rule] = _cells.last;
    }
  }

  void startRow() {
    _row++;
    _column = 0;
    _cells.clear();
    _ruleOwners.clear();
  }

  void startCell(Element node, Map<String, String>? css, int start) {
    while ((_occupied[_column] ?? 0) >= _row) {
      _column++;
    }
    int span(String attribute) =>
        (int.tryParse(node.attributes[attribute] ?? '') ?? 1).clamp(1, 64);

    final columns = span('colspan');
    final rows = span('rowspan');
    final end = _column + columns;
    if (end > 64) {
      // Keep plain content rather than allocating unbounded layout metadata.
      _column = end;
      return;
    }
    if (_widths.length < end) _widths.length = end;
    for (var i = _column; i < end; i++) {
      if (rows > 1) _occupied[i] = _row + rows - 1;
    }

    final width = css?['width'] ?? node.attributes['width'];
    if (columns == 1 && width != null && width.endsWith('%')) {
      final percent = double.tryParse(width.substring(0, width.length - 1));
      if (percent != null && percent > 0 && percent <= 100) {
        _widths[_column] ??= percent;
      }
    }

    _cells.add({
      'column': _column,
      'span': columns,
      'start': start,
      'align': ?(css?['text-align'] ?? node.attributes['align']),
      if (node.localName == 'th') 'header': true,
      'blocks': <_Block>[],
    });
    _column = end;
  }

  void finishCell(int end) {
    if (_column <= 64 && _cells.isNotEmpty) _cells.last['end'] = end;
  }

  void finishRow(
    List<Map<String, Object?>> blocks,
    int first,
    int offset,
    int end,
  ) {
    if (_cells.isEmpty || blocks.length == first || _column > 64) return;
    final content = blocks.sublist(first);
    for (final block in content) {
      if (_ruleOwners[block] case final owner?) {
        (owner['blocks'] as List<_Block>).add(block);
        continue;
      }

      final start = block['offset'] as int;
      final stop = start + (block['length'] as int);
      for (final cell in _cells) {
        final from = math.max(start, cell['start'] as int);
        final to = math.min(stop, cell['end'] as int);
        if (to <= from) continue;
        final parts = cell['blocks'] as List<_Block>;
        if (block['kind'] == 'image') {
          parts.add(block);
        } else {
          parts.add(_slice(block, cell, from, to));
        }
      }
    }

    blocks.removeRange(first, blocks.length);
    blocks.add({
      'kind': 'tr',
      'offset': offset,
      'length': math.max(0, end - offset - 1),
      'style': {'table': id, 'widths': _widths, 'cells': _cells.toList()},
      if (content.last['breakAfter'] == true) 'breakAfter': true,
    });
  }

  _Block _slice(_Block block, _Block cell, int from, int to) {
    final runs = <_Block>[];
    var cursor = block['offset'] as int;
    for (final run in (block['runs'] as List).cast<_Block>()) {
      final text = run['text'] as String;
      final left = math.max(0, from - cursor);
      final right = math.min(text.length, to - cursor);
      if (right > left) runs.add({...run, 'text': text.substring(left, right)});
      cursor += text.length;
      if (cursor >= to) break;
    }
    return {
      'kind': 'td',
      'offset': from,
      'length': to - from,
      'runs': runs,
      'style': {
        'align': ?cell['align'],
        ...?block['style'] as _Block?,
        'bottom': 0.0,
        'indent': 0.0,
      },
    };
  }
}
