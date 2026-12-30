part of 'epub_reader_engine.dart';

/// One generation owns all speculative work until a drag, turn or reflow.
final class _EpubPrefetch {
  _EpubPrefetch(this.host);

  final _EpubViewportState host;
  static const _spreadsAhead = 5;
  static const _spreadsBehind = 3;
  final Set<MemoryImage> _warmingImages = {};
  Timer? _timer;
  int _generation = 0;

  void pause() {
    _generation++;
    _timer?.cancel();
  }

  bool Function() cancellationCheck() {
    final revision = _generation;
    return () => !host.mounted || revision != _generation;
  }

  void schedule() {
    if (!host.mounted) return;
    if (host._preparing || !host._pager.idle) return;

    pause();
    final cancelled = cancellationCheck();
    _timer = Timer(Duration.zero, () => _prepareWindow(cancelled));
  }

  Future<void> _prepareWindow(bool Function() cancelled) async {
    final current = host._layoutCache[host._layoutKey];
    if (current == null || cancelled()) return;

    final paginated = host._paginated;
    final end = (host._pageIndex + _spreadsAhead + 1) * host._columns;

    if (paginated) {
      unawaited(prime(-1, cancelled));
      unawaited(prime(1, cancelled));
    }

    try {
      await current.ensure(count: end + 1, cancelled: cancelled);
      if (cancelled()) return;

      if (host._paginated) _publishWindow(current);
      _warmWindow(current, end);

      _prepareChapterEdges(current, end, cancelled);

      if (paginated) await _countInBackground(current, cancelled);
    } catch (_) {
      // Foreground navigation surfaces errors. Speculation preserves the page.
    }
  }

  void _warmWindow(EpubPageLayout layout, int end) {
    final first = math.max(0, host._pageIndex - _spreadsBehind) * host._columns;
    _warmImages(layout.pages.take(end).skip(first));
  }

  void _publishWindow(EpubPageLayout layout) {
    if (!layout.complete || host._publishedCompleteLayout) {
      _publishPageCount(layout);
      return;
    }

    // A turn can exhaust the cursor before prefetch publishes final coverage.
    final locator = host.widget.engine.locator;
    host._publishPage(
      host._pageIndex,
      restoredOffset: locator.textOffset,
      preservedProgress: locator.localProgression,
    );
  }

  void _publishPageCount(EpubPageLayout layout) {
    if (host._preparing || !host._paginated) return;
    if (!identical(layout, host._layoutCache[host._layoutKey])) return;

    final engine = host.widget.engine;
    engine.viewportPaginationChanged(
      layout.estimatedPageCount(engine.contentLength),
      host._pageIndex * host._columns + 1,
      estimated: layout.pageCount == null,
    );
  }

  void _prepareChapterEdges(
    EpubPageLayout layout,
    int end,
    bool Function() cancelled,
  ) {
    final nearEnd = layout.complete && layout.pages.length <= end;

    if (!host._paginated || nearEnd) {
      unawaited(_prefetchChapter(1, cancelled));
    }

    if (host._pageIndex < _spreadsBehind) {
      unawaited(_prefetchChapter(-1, cancelled));
    }
  }

  void _warmImages(Iterable<EpubRichPage> pages) {
    for (final page in pages) {
      for (final fragment in page.fragments) {
        final bytes = fragment.block.image;
        if (bytes != null) _warmImage(MemoryImage(bytes));
      }
    }
  }

  void _warmImage(MemoryImage image) {
    if (PaintingBinding.instance.imageCache.containsKey(image) ||
        !_warmingImages.add(image)) {
      return;
    }

    unawaited(
      precacheImage(
        image,
        host.context,
        onError: (_, _) {},
      ).whenComplete(() => _warmingImages.remove(image)),
    );
  }

  Future<void> _countInBackground(
    EpubPageLayout layout,
    bool Function() cancelled,
  ) async {
    try {
      // Let nearby-page preparation start before spending time on exact totals.
      await layout.yieldWork();
      if (cancelled()) return;
      await layout.countPages(cancelled: cancelled);
      if (!cancelled()) _publishPageCount(layout);
    } catch (_) {
      // Keep the estimated total when speculative counting fails.
    }
  }

  Future<void> prime(int direction, bool Function() cancelled) async {
    try {
      final cached = host._neighbor(direction);
      if (cached != null) {
        if (!host._pager.hasRendered(cached)) host._changed();
        return;
      }
      final spread = await host._prepareAdjacent(direction, cancelled);
      if (cancelled() || spread == null) return;
      final start = spread.index * host._columns;
      _warmImages(spread.layout.pages.skip(start).take(host._columns));
      host._changed();
    } catch (_) {
      // A foreground request retries preparation and reports any error.
    }
  }

  Future<void> _prefetchChapter(
    int direction,
    bool Function() cancelled,
  ) async {
    try {
      final edge = await host._prepareChapterEdge(direction, cancelled);
      if (cancelled() || edge == null) return;
      final layout = edge.layout;
      if (direction > 0) {
        await layout.ensure(
          count: _spreadsAhead * host._columns,
          cancelled: cancelled,
        );
      }

      if (cancelled()) return;
      final pages = layout.pages;
      final count = _spreadsBehind * host._columns;
      _warmImages(
        direction < 0
            ? pages.skip(math.max(0, pages.length - count))
            : pages.take(_spreadsAhead * host._columns),
      );
    } catch (_) {
      // Speculation must not invalidate readable content.
    }
  }
}
