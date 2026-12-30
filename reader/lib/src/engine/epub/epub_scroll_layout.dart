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

  static _EpubScrollLayout? forChapter(
    List<EpubRichPage> pages,
    ReaderPreferences preferences, {
    required _EpubScrollLayout? previous,
  }) {
    if (preferences.layoutMode != ReaderLayoutMode.scroll) return null;

    if (identical(previous?.pages, pages) &&
        previous?.preferences == preferences) {
      return previous;
    }

    return _EpubScrollLayout(pages, preferences);
  }

  ScrollController controllerFor(
    EpubReaderLocator locator,
    int page,
    Size contentSize,
  ) {
    final available =
        extent - contentSize.height - preferences.pageMargins.vertical;

    return ScrollController(
      initialScrollOffset: pixelsFor(locator, page, math.max(0.0, available)),
      keepScrollOffset: false,
    );
  }

  // Reconcile the initial estimate once Flutter has measured the viewport.
  void restore(
    ScrollController controller,
    EpubReaderLocator locator,
    int page,
  ) {
    if (!controller.hasClients) return;

    controller.jumpTo(
      pixelsFor(locator, page, controller.position.maxScrollExtent),
    );
  }

  void publishVisible(ScrollPosition position, EpubReaderEngine engine) {
    final pixels = position.pixels;
    final index = pageAt(pixels);
    final offset = firstOffset(index, pixels);
    final max = position.maxScrollExtent;
    final atEnd = pixels >= max - 1;
    final bottom = pixels + position.viewportDimension;
    final length = engine.contentLength;

    engine.viewportChanged(
      max <= 0 ? 0 : (pixels / max).clamp(0, 1),
      textOffset: offset,
      pageNumber: index + 1,
      pageCount: pages.length,
      coverageStart: offset,
      // Include the normalized separator after the final fragment.
      coverageEnd: atEnd
          ? length
          : lastOffset(index, bottom, offset).clamp(0, length),
      pageRanges: visibleRanges(index, bottom, length),
      atEnd: atEnd,
    );
  }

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
