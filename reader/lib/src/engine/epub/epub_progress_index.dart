import 'dart:math' as math;

import '../../domain/reader_locator.dart';
import '../../domain/reader_page_map.dart';

/// Stable content coordinates independent of pagination and chapter count.
final class EpubProgressIndex implements ReaderPageMap {
  EpubProgressIndex(
    List<int> lengths, {
    int? pageCount,
    List<List<int>> pages = const [],
  }) : lengths = List.unmodifiable(lengths),
       starts = [0] {
    for (final length in lengths) {
      starts.add(starts.last + math.max(1, length));
    }

    // Print editions can skip numbers, for example on illustration plates.
    // Keep the labels but only credit content between observed boundaries.
    for (final page in pages) {
      if (page[1] <= (_numbers.lastOrNull ?? 0) ||
          page[0] >= starts.last ||
          page[0] <= (_breaks.lastOrNull ?? -1)) {
        _numbers.clear();
        break;
      }

      _breaks.add(page[0]);
      _numbers.add(page[1]);
    }

    if (_numbers.length < 2) {
      _numbers.clear();
      _breaks.clear();
    }

    if (!estimated) {
      this.pageCount = _numbers.last;
    } else if (pageCount != null && pageCount > 0) {
      this.pageCount = pageCount;
    } else {
      for (
        var start = 0;
        start < starts.last;
        start += ReaderPageMap.charactersPerPage
      ) {
        _breaks.add(start);
      }

      this.pageCount = _breaks.length;
    }
  }

  final _breaks = <int>[];
  final _numbers = <int>[];

  @override
  late final int pageCount;

  @override
  bool get estimated => _numbers.isEmpty;

  @override
  int pageNumber(EpubReaderLocator locator) {
    // The final screen can start several book pages before the end.
    // Keep that offset for resume, but show the last page it contains.
    if (locator.totalProgression == 1) return pageCount;

    if (_breaks.isEmpty) {
      return ReaderPageMap.estimate(locator.totalProgression, pageCount);
    }

    final chapter = locator.spineIndex;
    final offset =
        locator.textOffset ??
        (locator.localProgression * lengths[chapter]).round();
    final index = _pageIndex(starts[chapter] + offset);
    return estimated ? index + 1 : _numbers[index];
  }

  int _pageIndex(int offset) {
    var low = 0;
    var high = _breaks.length;

    while (low + 1 < high) {
      final middle = (low + high) ~/ 2;

      if (_breaks[middle] <= offset) {
        low = middle;
      } else {
        high = middle;
      }
    }

    return low;
  }

  @override
  double pageProgress(int chapter, double chapterFraction) {
    final local = (lengths[chapter] * chapterFraction).round();

    if (_breaks.isEmpty) return progress(chapter, offset: local);

    final offset = starts[chapter] + local;
    final page = _pageIndex(offset);
    final start = _breaks[page];
    final end = page + 1 < _breaks.length ? _breaks[page + 1] : starts.last;
    return (page + ((offset - start) / (end - start)).clamp(0, 1)) / pageCount;
  }

  @override
  Iterable<({double start, double end, double pagesPerUnit})> coverage(
    int chapter,
    double from,
    double to,
  ) sync* {
    if (!estimated || _breaks.isEmpty) {
      yield (
        start: pageProgress(chapter, from),
        end: pageProgress(chapter, to),
        pagesPerUnit: pageCount.toDouble(),
      );
      return;
    }

    // Keep the same text coordinates as a book with an editable page count.
    // The last text page can be shorter, but still carries one page of credit.
    final total = starts.last;
    final start = starts[chapter] + (lengths[chapter] * from).round();
    final end = starts[chapter] + (lengths[chapter] * to).round();
    final last = _breaks.last;
    if (start < last) {
      yield (
        start: start / total,
        end: math.min(end, last) / total,
        pagesPerUnit: total / ReaderPageMap.charactersPerPage,
      );
    }
    if (end > last) {
      yield (
        start: math.max(start, last) / total,
        end: end / total,
        pagesPerUnit: total / (total - last),
      );
    }
  }

  final List<int> lengths;
  final List<int> starts;

  double progress(int chapter, {int? offset, double local = 0}) {
    final weight = starts[chapter + 1] - starts[chapter];
    final within = offset == null ? local * weight : offset.clamp(0, weight);
    return ((starts[chapter] + within) / starts.last).clamp(0, 1);
  }

  ({int chapter, int offset}) position(double progress) {
    final target = progress * starts.last;
    var chapter = lengths.length - 1;

    for (var index = 0; index < lengths.length; index++) {
      if (target < starts[index + 1]) {
        chapter = index;
        break;
      }
    }

    return (
      chapter: chapter,
      offset: (target - starts[chapter]).round().clamp(0, lengths[chapter]),
    );
  }
}
