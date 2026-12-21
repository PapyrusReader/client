part of 'epub_reader_engine.dart';

/// Pixel geometry of one fully paginated, continuously scrolling chapter.
/// Restoration and visible coverage must use the same fragment spacing.
final class _EpubScrollLayout {
  _EpubScrollLayout(this.pages, this.preferences) {
    var total = 0.0;

    for (final page in pages) {
      final height =
          preferences.pageMargins.vertical +
          page.fragments.fold<double>(
            0,
            (sum, fragment) =>
                sum + fragment.height + fragment.spacing(preferences),
          );
      offsets.add(total);
      heights.add(height);
      total += height;
    }

    extent = total;
  }

  final List<EpubRichPage> pages;
  final ReaderPreferences preferences;
  final offsets = <double>[];
  final heights = <double>[];
  late final double extent;

  double _contentTop(int page) => offsets[page] + preferences.pageMargins.top;

  double pixelsFor(EpubReaderLocator locator, int page, double maxExtent) {
    final offset = locator.textOffset;

    if (offset == null) {
      return (maxExtent * locator.localProgression).clamp(0, maxExtent);
    }

    var pixels = _contentTop(page);

    for (final fragment in pages[page].fragments) {
      if (fragment.offset >= offset ||
          fragment.block.offset + fragment.end > offset) {
        break;
      }

      pixels += fragment.height + fragment.spacing(preferences);
    }

    return pixels.clamp(0, maxExtent);
  }

  int pageAt(double pixels) {
    var index = 0;

    while (index + 1 < offsets.length && offsets[index + 1] <= pixels) {
      index++;
    }

    return index;
  }

  int firstOffset(int page, double pixels) {
    var offset = pages[page].offset;
    var within = pixels - _contentTop(page);

    for (final fragment in pages[page].fragments) {
      if (within < 0) break;
      offset = fragment.offset;
      within -= fragment.height + fragment.spacing(preferences);
    }

    return offset;
  }

  int lastOffset(int page, double bottom, int start) {
    var end = start;

    for (
      var index = page;
      index < pages.length && offsets[index] < bottom;
      index++
    ) {
      var top = _contentTop(index);

      for (final fragment in pages[index].fragments) {
        if (top >= bottom) break;
        end = fragment.block.offset + fragment.end;
        top += fragment.height + fragment.spacing(preferences);
      }
    }

    return end;
  }

  List<({int start, int end})> visibleRanges(
    int first,
    double bottom,
    int contentLength,
  ) => [
    for (
      var page = first;
      page < pages.length && offsets[page] < bottom;
      page++
    )
      (
        start: pages[page].offset,
        end: page + 1 < pages.length ? pages[page + 1].offset : contentLength,
      ),
  ];
}
