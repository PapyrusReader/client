part of 'epub_reader_engine.dart';

final class _EpubViewport extends StatefulWidget {
  const _EpubViewport({required this.engine});
  final EpubReaderEngine engine;
  @override
  State<_EpubViewport> createState() => _EpubViewportState();
}

final class _EpubViewportState extends State<_EpubViewport>
    with SingleTickerProviderStateMixin {
  late final _pager = _EpubPager(this);
  final Map<int, _PreparedSpread> _chapterEdges = {};
  ScrollController _scrollController = ScrollController();
  Future<List<EpubRichPage>>? _layout;
  List<EpubRichPage> _pages = const [];
  Object? _layoutKey;
  Object? _geometryKey;
  Size _contentSize = Size.zero;
  TextScaler _scaler = TextScaler.noScaling;
  TextDirection _direction = TextDirection.ltr;
  int _fontRevision = 0;
  final Map<(int, Object?), EpubPageLayout> _layoutCache = {};
  static const _spreadsAhead = 5;
  static const _spreadsBehind = 3;
  final Set<MemoryImage> _warmingImages = {};
  Timer? _prefetchTimer;
  int _prefetchGeneration = 0;
  ReaderPreferences? _displayPreferences;
  int _displayColumns = 1;
  Timer? _loadingTimer;
  bool _showLoading = false;
  int _restoration = -1;
  int _pageIndex = 0;
  bool _publishedCompleteLayout = false;
  int _columns = 1;
  final _swipe = ReaderSwipeTracker();
  bool get _animateTurns =>
      widget.engine.preferences.pageTurnAnimation &&
      !(MediaQuery.maybeOf(context)?.disableAnimations ?? false);

  double _startScroll = 0;
  double _scrollBoundaryDrag = 0;
  static const _scrollBoundaryThreshold = 48.0;
  bool _restoring = false;
  bool _busy = false;
  Completer<void>? _layoutReady;
  List<double> _scrollOffsets = const [];
  final _pageViewportKey = GlobalKey();
  final _selectionKey = GlobalKey<SelectionAreaState>();
  final _selectionMenuController = ContextMenuController();
  int _menuRevision = 0;
  String _selectedText = '';
  Rect? _menuBounds;

  Iterable<EpubSelectionFragmentState> get _fragments {
    final fragments = <EpubSelectionFragmentState>[];
    void visit(Element element) {
      final widget = element.widget;
      if (widget is EpubSpreadSelection && !widget.active) return;

      if (element is StatefulElement &&
          element.state is EpubSelectionFragmentState) {
        fragments.add(element.state as EpubSelectionFragmentState);
      }
      element.visitChildElements(visit);
    }

    _selectionKey.currentContext?.visitChildElements(visit);
    return fragments;
  }

  bool _canStartMouseDrag(Offset position) {
    if (_selectedText.isNotEmpty) return false;
    final viewport =
        _pageViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null) return false;
    final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
    // Neighbour pages may remain mounted while clipped. Their text rectangles
    // must not claim pointer input in the blank margins outside the page viewport.
    if (!bounds.contains(position)) return true;
    return !_fragments.any(
      (fragment) => fragment
          .rectangles(
            0,
            fragment.widget.fragment.end - fragment.widget.fragment.start,
          )
          .any((rectangle) => rectangle.contains(position)),
    );
  }

  Rect? _visibleBounds(Iterable<Rect> rectangles) {
    final box = context.findRenderObject() as RenderBox;
    final viewport = box.localToGlobal(Offset.zero) & box.size;
    Rect? bounds;
    for (final rectangle in rectangles) {
      final visible = rectangle.intersect(viewport);
      if (!visible.isEmpty) {
        bounds = bounds?.expandToInclude(visible) ?? visible;
      }
    }
    return bounds;
  }

  Rect? get _selectionBounds => _visibleBounds([
    for (final fragment in _fragments)
      if (fragment.range case final range?)
        ...fragment.rectangles(range.startOffset, range.endOffset),
  ]);

  ReaderHighlightTarget? _highlightAt(Offset position) {
    final highlights =
        ReaderInteractionScope.maybeOf(context)?.highlights ??
        const <ReaderHighlight>[];
    for (final highlight in highlights.reversed) {
      final start = highlight.selection.start;
      final end = highlight.selection.end;
      if (start is! EpubReaderLocator ||
          end is! EpubReaderLocator ||
          start.spineIndex != widget.engine.locator.spineIndex ||
          start.textOffset == null ||
          end.textOffset == null) {
        continue;
      }
      final rectangles = [
        for (final fragment in _fragments)
          ...fragment.rectangles(
            start.textOffset! - fragment.widget.fragment.offset,
            end.textOffset! - fragment.widget.fragment.offset,
          ),
      ];
      if (rectangles.any((rectangle) => rectangle.contains(position))) {
        final bounds = _visibleBounds(rectangles);
        if (bounds != null) return (highlight: highlight, bounds: bounds);
      }
    }
    return null;
  }

  ReaderSelection? _selectedPassage() {
    int? first;
    int? last;

    void visit(Element element) {
      final widget = element.widget;
      if (widget is EpubSpreadSelection && !widget.active) return;

      if (element is StatefulElement &&
          element.state is EpubSelectionFragmentState) {
        final state = element.state as EpubSelectionFragmentState;
        final selection = state.range;

        if (selection != null && selection.startOffset != selection.endOffset) {
          final start =
              state.widget.fragment.offset +
              math.min(selection.startOffset, selection.endOffset);
          final end =
              state.widget.fragment.offset +
              math.max(selection.startOffset, selection.endOffset);
          first = first == null
              ? start.toInt()
              : math.min(first!, start).toInt();
          last = last == null ? end.toInt() : math.max(last!, end).toInt();
        }
      }

      element.visitChildElements(visit);
    }

    _selectionKey.currentContext?.visitChildElements(visit);

    if (first == null || last == null || _selectedText.isEmpty) {
      return null;
    }

    final locator = widget.engine.locator;
    EpubReaderLocator at(int offset) => EpubReaderLocator(
      spineIndex: locator.spineIndex,
      textOffset: offset,
      localProgression: (offset / math.max(1, widget.engine.contentLength))
          .clamp(0, 1),
      totalProgression: locator.totalProgression,
    );

    return ReaderSelection(
      text: _selectedText,
      start: at(first!),
      end: at(last!),
    );
  }

  Widget _selectionMenu(BuildContext context, SelectableRegionState state) {
    final bounds = _menuBounds;
    if (bounds == null || _selectedText.isEmpty) return const SizedBox.shrink();
    return ReaderTextToolbar.selection(
      bounds: bounds,
      interactions: ReaderInteractionScope.maybeOf(this.context),
      invoke: (action) {
        final selection = _selectedPassage();
        _selectionMenuController.remove();
        state.hideToolbar();
        state.clearSelection();
        if (selection != null) action(selection);
      },
      standardActions: [
        for (final item in state.contextMenuButtonItems)
          item.copyWith(
            onPressed: () {
              _selectionMenuController.remove();
              item.onPressed?.call();
            },
          ),
      ],
    );
  }

  void _selectionStatusChanged(SelectableRegionSelectionStatus status) {
    final revision = ++_menuRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _menuRevision) return;
      _selectionMenuController.remove();
      final state = _selectionKey.currentState?.selectableRegion;
      if (status != SelectableRegionSelectionStatus.finalized ||
          _selectedText.isEmpty ||
          state == null) {
        return;
      }
      _menuBounds = _selectionBounds;
      _selectionMenuController.show(
        context: context,
        contextMenuBuilder: (context) => TapRegion(
          groupId: SelectableRegion,
          child: _selectionMenu(context, state),
        ),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void initState() {
    super.initState();
    widget.engine.addListener(_changed);
    widget.engine.moveViewport = _move;
    widget.engine._cancelTurns = _cancelTurns;
    widget.engine.prepareLocation = _prepareLocation;
    _scrollController.addListener(_scrollChanged);
    PaintingBinding.instance.systemFonts.addListener(_fontsChanged);
  }

  void _fontsChanged() {
    if (!mounted) return;
    setState(() {
      _fontRevision++;
      _layoutKey = null;
    });
  }

  @override
  void didUpdateWidget(covariant _EpubViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.engine != widget.engine) {
      oldWidget.engine.removeListener(_changed);
      oldWidget.engine.moveViewport = null;
      oldWidget.engine._cancelTurns = null;
      oldWidget.engine.prepareLocation = null;
      _clearLayouts();
      _pages = const [];
      widget.engine.addListener(_changed);
      widget.engine.moveViewport = _move;
      widget.engine._cancelTurns = _cancelTurns;
      widget.engine.prepareLocation = _prepareLocation;
      _layoutKey = null;
    }
  }

  void _changed() {
    if (mounted) {
      setState(() {});
    }
  }

  int _target(List<EpubRichPage> pages) {
    final locator = widget.engine.locator;
    final offset = locator.textOffset;
    if (offset != null) {
      for (var i = pages.length - 1; i >= 0; i--) {
        if (pages[i].offset <= offset) return i;
      }
      return 0;
    }
    return ((pages.length - 1) * locator.localProgression).round().clamp(
      0,
      pages.length - 1,
    );
  }

  void _restore(List<EpubRichPage> pages) {
    _pages = pages;
    if (_restoration == widget.engine.restorationRevision) return;
    _cancelTurns();
    _restoration = widget.engine.restorationRevision;
    final target = _target(pages);
    _restoring = true;
    _pageIndex = target ~/ _columns;
    if (widget.engine.preferences.layoutMode == ReaderLayoutMode.scroll) {
      final preferences = widget.engine.preferences;
      final heights = [
        for (final page in pages) _pageHeight(page, preferences),
      ];
      final extent = math.max(
        0.0,
        heights.fold<double>(0, (total, height) => total + height) -
            _contentSize.height -
            preferences.pageMargins.vertical,
      );
      final offset = widget.engine.locator.textOffset;
      var pixels = extent * widget.engine.locator.localProgression;
      if (offset != null) {
        pixels = heights
            .take(target)
            .fold<double>(0, (total, height) => total + height);
        pixels += preferences.pageMargins.top;
        for (final fragment in pages[target].fragments) {
          if (fragment.offset >= offset ||
              fragment.block.offset + fragment.end > offset) {
            break;
          }
          pixels += fragment.height + fragment.spacing(preferences);
        }
      }
      final previous = _scrollController;
      previous.removeListener(_scrollChanged);
      _scrollController = ScrollController(
        initialScrollOffset: pixels.clamp(0, extent),
        keepScrollOffset: false,
      )..addListener(_scrollChanged);
      WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !identical(_pages, pages)) return;
      _restoring = true;
      if (widget.engine.preferences.layoutMode == ReaderLayoutMode.scroll &&
          _scrollController.hasClients &&
          _scrollOffsets.isNotEmpty) {
        var pixels = _scrollOffsets[target];
        final offset = widget.engine.locator.textOffset;
        if (offset != null) {
          pixels += widget.engine.preferences.pageMargins.top;
          for (final fragment in pages[target].fragments) {
            if (fragment.offset >= offset ||
                fragment.block.offset + fragment.end > offset) {
              break;
            }
            pixels +=
                fragment.height + fragment.spacing(widget.engine.preferences);
          }
        } else {
          pixels =
              _scrollController.position.maxScrollExtent *
              widget.engine.locator.localProgression;
        }
        _scrollController.jumpTo(
          pixels.clamp(0, _scrollController.position.maxScrollExtent),
        );
      }
      _restoring = false;
      _busy = false;
      _loadingTimer?.cancel();
      _showLoading = false;
      if (_layoutReady?.isCompleted == false) _layoutReady!.complete();
      if (widget.engine.preferences.layoutMode == ReaderLayoutMode.paginated) {
        _publishPage(
          _pageIndex,
          restoredOffset: widget.engine.locator.textOffset,
        );
      } else {
        _scrollChanged();
      }
      _schedulePrefetch();
    });
  }

  Future<bool> _move(int direction, {required bool animate}) async {
    while (_busy && mounted) {
      final ready = _layoutReady;
      if (ready == null) return true;
      await ready.future;
    }
    if (!mounted || (_pages.isEmpty && widget.engine.renderer == null)) {
      return true;
    }
    if (widget.engine.preferences.layoutMode == ReaderLayoutMode.scroll) {
      if (!_scrollController.hasClients) return true;
      final position = _scrollController.position;
      if ((direction > 0 && position.pixels >= position.maxScrollExtent - 1) ||
          (direction < 0 && position.pixels <= position.minScrollExtent + 1)) {
        return false;
      }
      final next =
          (position.pixels + direction * position.viewportDimension * .85)
              .clamp(0.0, position.maxScrollExtent);
      if ((next - position.pixels).abs() < 1) return false;
      _scrollController.jumpTo(next);
      return true;
    }
    return _pager.turn(direction, animate: animate && _animateTurns);
  }

  void _cancelTurns() {
    _pausePrefetch();
    _chapterEdges.clear();
    _pager.reset();
  }

  void _pausePrefetch() {
    _prefetchGeneration++;
    _prefetchTimer?.cancel();
  }

  _PreparedSpread get _current => _PreparedSpread(
    widget.engine.locator.spineIndex,
    _pageIndex,
    _layoutCache[_layoutKey]!,
    widget.engine._currentChapter!,
    _columns,
  );

  _PreparedSpread? _neighbor(int direction) {
    final current = _current;
    final index = current.index + direction;
    if (index >= 0 && current.contains(index)) return current.at(index);
    // Reaching the end of read-ahead does not mean the chapter has ended.
    if (index >= 0 && !current.layout.complete) return null;
    return _chapterEdges[direction];
  }

  Future<_PreparedSpread?> _prepareAdjacent(
    int direction,
    bool Function() cancelled,
  ) async {
    final current = _current;
    final index = current.index + direction;

    if (index >= 0) {
      await current.layout.ensure(
        count: (index + 1) * _columns,
        cancelled: cancelled,
      );
      if (cancelled()) return null;
      if (current.contains(index)) return current.at(index);
    }

    return _prepareChapterEdge(direction, cancelled);
  }

  Future<_PreparedSpread?> _prepareChapterEdge(
    int direction,
    bool Function() cancelled,
  ) async {
    final cached = _chapterEdges[direction];
    if (cached != null) return cached;

    final spine = widget.engine.locator.spineIndex + direction;
    if (spine < 0 || spine >= widget.engine.chapterCount) return null;
    final chapter = await widget.engine.chapterContent(spine);
    if (cancelled()) return null;

    final pages = await _measure(
      spine,
      EpubContentBlocks(chapter['blocks'] as List),
      toEnd: direction < 0,
      cancelled: cancelled,
    );

    if (cancelled()) return null;
    final target = direction > 0 ? 0 : (pages.length - 1) ~/ _columns;
    final spread = _PreparedSpread(
      spine,
      target,
      _layoutCache[(spine, _geometryKey)]!,
      chapter,
      _columns,
    );
    if (widget.engine.preferences.layoutMode == ReaderLayoutMode.paginated) {
      _chapterEdges[direction] = spread;
    }
    return spread;
  }

  void _commitSpread(_PreparedSpread target, int direction) {
    final engine = widget.engine;
    final previous = _current;
    _selectionKey.currentState?.selectableRegion.clearSelection();
    if (target.spine != previous.spine) {
      _chapterEdges
        ..clear()
        ..[-direction] = previous;
      engine._setChapter(
        target.chapter,
        engine._locatorFor(target.spine),
        restore: false,
      );
      _layoutKey = (target.spine, _geometryKey);
      _pages = target.layout.pages;
      _layout = SynchronousFuture(_pages);
    }

    _publishPage(target.index);
  }

  void _publishPage(
    int index, {
    int? restoredOffset,
    double? preservedProgress,
  }) {
    if (_restoring ||
        _busy ||
        _pages.isEmpty ||
        index < 0 ||
        index >= (_pages.length / _columns).ceil()) {
      return;
    }

    _pageIndex = index;
    final page = (index * _columns).clamp(0, _pages.length - 1);
    final after = math.min(page + _columns, _pages.length);
    final spreads = (_pages.length / _columns).ceil();
    final layout = _layoutCache[_layoutKey];
    final complete = layout?.complete ?? true;
    final local = complete
        ? (spreads <= 1 ? 0.0 : index / (spreads - 1))
        : _pages[page].offset / math.max(1, widget.engine.contentLength);
    final int coverageEnd;
    if (after < _pages.length) {
      coverageEnd = _pages[after].offset;
    } else if (complete || _pages.last.fragments.isEmpty) {
      coverageEnd = widget.engine.contentLength;
    } else {
      final fragment = _pages.last.fragments.last;
      coverageEnd = fragment.block.offset + fragment.end;
    }

    _publishedCompleteLayout = complete;
    widget.engine.viewportChanged(
      preservedProgress ?? local,
      textOffset: restoredOffset ?? _pages[page].offset,
      pageNumber: page + 1,
      pageCount:
          layout?.estimatedPageCount(widget.engine.contentLength) ??
          _pages.length,
      pageCountEstimated: layout != null && layout.pageCount == null,
      coverageStart: _pages[page].offset,
      coverageEnd: coverageEnd,
      pageRanges: [
        for (var index = page; index < after; index++)
          (
            start: _pages[index].offset,
            end: index + 1 < after ? _pages[index + 1].offset : coverageEnd,
          ),
      ],
      atEnd: complete && after == _pages.length,
    );
  }

  void _scrollChanged() {
    if (widget.engine.renderer != null ||
        _restoring ||
        _busy ||
        !_scrollController.hasClients ||
        _pages.isEmpty) {
      return;
    }
    final pixels = _scrollController.position.pixels;
    var index = 0;
    for (var i = 1; i < _scrollOffsets.length; i++) {
      if (_scrollOffsets[i] > pixels) break;
      index = i;
    }
    var offset = _pages[index].offset;
    var within =
        pixels -
        _scrollOffsets[index] -
        widget.engine.preferences.pageMargins.top;
    for (final fragment in _pages[index].fragments) {
      if (within < 0) break;
      offset = fragment.offset;
      within -= fragment.height + fragment.spacing(widget.engine.preferences);
    }
    final max = _scrollController.position.maxScrollExtent;
    final atEnd = pixels >= max - 1;
    final bottom = pixels + _scrollController.position.viewportDimension;
    var lastOffset = offset;
    for (var i = index; i < _pages.length && _scrollOffsets[i] < bottom; i++) {
      var top = _scrollOffsets[i] + widget.engine.preferences.pageMargins.top;
      for (final fragment in _pages[i].fragments) {
        if (top >= bottom) break;
        lastOffset = fragment.block.offset + fragment.end;
        top += fragment.height + fragment.spacing(widget.engine.preferences);
      }
    }
    widget.engine.viewportChanged(
      max <= 0 ? 0 : (pixels / max).clamp(0, 1),
      textOffset: offset,
      pageNumber: index + 1,
      pageCount: _pages.length,
      coverageStart: offset,
      // Include the normalized separator after the final fragment.
      coverageEnd: atEnd
          ? widget.engine.contentLength
          : lastOffset.clamp(0, widget.engine.contentLength),
      pageRanges: [
        for (
          var page = index;
          page < _pages.length && _scrollOffsets[page] < bottom;
          page++
        )
          (
            start: _pages[page].offset,
            end: page + 1 < _pages.length
                ? _pages[page + 1].offset
                : widget.engine.contentLength,
          ),
      ],
      atEnd: atEnd,
    );
  }

  bool _trackScrollBoundary(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      final delta = notification.overscroll;
      if (_scrollBoundaryDrag.sign != delta.sign) _scrollBoundaryDrag = 0;
      _scrollBoundaryDrag += delta;
    } else if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      final metrics = notification.metrics;
      _scrollBoundaryDrag =
          metrics.pixels -
          metrics.pixels.clamp(
            metrics.minScrollExtent,
            metrics.maxScrollExtent,
          );
    }
    return false;
  }

  Widget _withSwipes({required bool scrolling, required Widget child}) {
    if (!scrolling) return child;
    return Listener(
      onPointerDown: (event) {
        _swipe.start(event);
        _scrollBoundaryDrag = 0;
        _startScroll = _scrollController.hasClients
            ? _scrollController.offset
            : 0;
      },
      onPointerMove: _swipe.update,
      onPointerCancel: (event) {
        _swipe.cancel(event);
        _scrollBoundaryDrag = 0;
      },
      onPointerUp: (event) {
        final offset = _swipe.end(event);

        if (offset == null) {
          return;
        }

        final drag = offset.dy;
        final crossAxis = offset.dx;

        if (drag.abs() < 70 || drag.abs() <= crossAxis.abs()) {
          return;
        }

        if (_scrollController.hasClients) {
          final position = _scrollController.position;

          final next =
              drag < 0 &&
              (_scrollBoundaryDrag >= _scrollBoundaryThreshold ||
                  (_startScroll >= position.maxScrollExtent - 1 &&
                      position.pixels >= position.maxScrollExtent - 1));
          final previous =
              drag > 0 &&
              (_scrollBoundaryDrag <= -_scrollBoundaryThreshold ||
                  (_startScroll <= position.minScrollExtent + 1 &&
                      position.pixels <= position.minScrollExtent + 1));
          if (next || previous) _requestTurn(next ? 1 : -1);
        }
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: _trackScrollBoundary,
        child: child,
      ),
    );
  }

  bool _canTurnWithWheel(Offset delta) {
    if (_busy || _restoring) return false;
    if (widget.engine.preferences.layoutMode == ReaderLayoutMode.paginated) {
      return true;
    }
    if (!_scrollController.hasClients || delta.dy.abs() <= delta.dx.abs()) {
      return false;
    }
    final position = _scrollController.position;
    return delta.dy < 0
        ? position.pixels <= position.minScrollExtent + 1
        : position.pixels >= position.maxScrollExtent - 1;
  }

  Future<void> _scrollBy(double distance) async {
    if (_busy || _restoring || !_scrollController.hasClients) return;
    if (_canTurnWithWheel(Offset(0, distance))) {
      await _turnWithWheel(distance.sign.toInt());
      return;
    }
    final position = _scrollController.position;
    _scrollController.jumpTo(
      (position.pixels + distance).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  Future<void> _turnWithWheel(int direction) {
    _selectionKey.currentState?.selectableRegion.clearSelection();
    return widget.engine.turnPage(direction, animate: false);
  }

  void _requestTurn(int direction) {
    final request = ReaderInteractionScope.maybeOf(context)?.onTurn;

    if (request != null) {
      request(direction);
      return;
    }

    unawaited(
      (direction > 0 ? widget.engine.goNext() : widget.engine.goPrevious())
          .catchError((Object error, StackTrace stack) {
            // At the book boundary the viewport remains in place. Other errors
            // are visible without destroying the readable current chapter.
            if (mounted && !error.toString().contains('navigationBoundary')) {
              ScaffoldMessenger.maybeOf(
                context,
              )?.showSnackBar(SnackBar(content: Text(error.toString())));
            }
          }),
    );
  }

  void _clearLayouts() {
    _cancelTurns();
    for (final layout in _layoutCache.values) {
      layout.dispose();
    }
    _layoutCache.clear();
  }

  Future<List<EpubRichPage>> _measure(
    int index,
    List<EpubContentBlock> blocks, {
    EpubReaderLocator? target,
    bool toEnd = false,
    bool Function()? cancelled,
  }) async {
    final geometry = _geometryKey;
    final key = (index, geometry);
    bool obsolete() =>
        !mounted || geometry != _geometryKey || (cancelled?.call() ?? false);
    final layout = _layoutCache.putIfAbsent(key, () {
      final contentSize = _contentSize;
      final preferences = widget.engine.preferences;
      final scaler = _scaler;
      final direction = _direction;
      late final EpubPageLayout cursor;
      Stream<EpubRichPage> paginate() => paginateEpub(
        blocks,
        contentSize: contentSize,
        preferences: preferences,
        textScaler: scaler,
        direction: direction,
        cancelled: () => !mounted || geometry != _geometryKey,
        yieldWork: () => _pager.yieldLayout(cursor),
      );
      cursor = EpubPageLayout(paginate(), countSource: paginate);
      return cursor;
    });

    while (_layoutCache.length > 3) {
      final current = widget.engine.locator.spineIndex;
      final evict = _layoutCache.keys
          .where((candidate) => candidate != _layoutKey && candidate != key)
          .reduce(
            (a, b) => (a.$1 - current).abs() >= (b.$1 - current).abs() ? a : b,
          );
      _layoutCache.remove(evict)!.dispose();
    }

    try {
      await layout.ensure(
        count: _columns,
        offset: target?.textOffset,
        toEnd:
            toEnd ||
            widget.engine.preferences.layoutMode == ReaderLayoutMode.scroll ||
            (target != null &&
                target.textOffset == null &&
                target.localProgression > 0),
        cancelled: obsolete,
      );
      final offset = target?.textOffset;
      if (offset != null && !layout.complete) {
        final targetPage = layout.pages.lastIndexWhere(
          (page) => page.offset <= offset,
        );
        await layout.ensure(
          count: ((targetPage ~/ _columns) + 1) * _columns,
          cancelled: obsolete,
        );
      }
    } catch (_) {
      if (!identical(layout.pages, _pages)) {
        if (identical(_layoutCache[key], layout)) _layoutCache.remove(key);
        layout.dispose();
      }
      rethrow;
    }

    return layout.pages;
  }

  Future<void> _prepareLocation(
    EpubReaderLocator target,
    List<EpubContentBlock> blocks,
    bool Function() cancelled,
  ) async {
    if (widget.engine.renderer != null &&
        widget.engine.preferences.layoutMode == ReaderLayoutMode.scroll) {
      return;
    }

    _pausePrefetch();
    // A resize can supersede measurement while navigation is waiting.
    Object? geometry;
    do {
      geometry = _geometryKey;
      await _measure(
        target.spineIndex,
        blocks,
        target: target,
        cancelled: cancelled,
      );
    } while (mounted && !cancelled() && geometry != _geometryKey);
  }

  void _publishPageCount(EpubPageLayout layout) {
    if (_busy ||
        _restoring ||
        widget.engine.preferences.layoutMode != ReaderLayoutMode.paginated ||
        !identical(layout, _layoutCache[_layoutKey])) {
      return;
    }

    widget.engine.viewportPaginationChanged(
      layout.estimatedPageCount(widget.engine.contentLength),
      _pageIndex * _columns + 1,
      estimated: layout.pageCount == null,
    );
  }

  Future<void> _mountDestination() {
    setState(() {});
    return WidgetsBinding.instance.endOfFrame;
  }

  bool _prefetchCancelled(int generation) =>
      !mounted || generation != _prefetchGeneration;

  void _warmImages(List<EpubRichPage> pages, int first, int end) {
    final limit = math.min(end, pages.length);
    for (var index = math.max(0, first); index < limit; index++) {
      for (final fragment in pages[index].fragments) {
        final bytes = fragment.block.image;
        if (bytes == null) continue;
        final image = MemoryImage(bytes);
        if (PaintingBinding.instance.imageCache.containsKey(image) ||
            !_warmingImages.add(image)) {
          continue;
        }
        unawaited(
          precacheImage(
            image,
            context,
            onError: (_, _) {},
          ).whenComplete(() => _warmingImages.remove(image)),
        );
      }
    }
  }

  Future<void> _countInBackground(EpubPageLayout layout, int generation) async {
    try {
      // Let nearby-page preparation start before spending time on exact totals.
      await layout.yieldWork();
      if (_prefetchCancelled(generation)) return;
      await layout.countPages(cancelled: () => _prefetchCancelled(generation));
      if (!_prefetchCancelled(generation)) _publishPageCount(layout);
    } catch (_) {
      // Keep the estimated total when speculative counting fails.
    }
  }

  Future<void> _prime(int direction, int generation) async {
    bool cancelled() => _prefetchCancelled(generation);

    try {
      final cached = _neighbor(direction);
      if (cached != null) {
        if (!_pager._rendered.containsKey(cached.key)) setState(() {});
        return;
      }
      final spread = await _prepareAdjacent(direction, cancelled);
      if (cancelled() || spread == null) return;
      final start = spread.index * _columns;
      _warmImages(spread.layout.pages, start, start + _columns);
      setState(() {});
    } catch (_) {
      // A foreground request retries preparation and reports any error.
    }
  }

  Future<void> _prefetchChapter(int direction, int generation) async {
    bool cancelled() => _prefetchCancelled(generation);

    try {
      final edge = await _prepareChapterEdge(direction, cancelled);
      if (cancelled() || edge == null) return;
      final layout = edge.layout;
      if (direction > 0) {
        await layout.ensure(
          count: _spreadsAhead * _columns,
          cancelled: cancelled,
        );
      }

      if (cancelled()) return;
      final pages = layout.pages;
      _warmImages(
        pages,
        direction < 0 ? pages.length - _spreadsBehind * _columns : 0,
        direction < 0 ? pages.length : _spreadsAhead * _columns,
      );
    } catch (_) {
      // Speculation must not invalidate readable content.
    }
  }

  void _schedulePrefetch() {
    if (!mounted || _busy || _restoring || !_pager.idle) return;
    _pausePrefetch();
    final generation = _prefetchGeneration;
    bool cancelled() => _prefetchCancelled(generation);

    _prefetchTimer = Timer(Duration.zero, () async {
      final current = _layoutCache[_layoutKey];
      if (current == null || cancelled()) return;
      final paginated =
          widget.engine.preferences.layoutMode == ReaderLayoutMode.paginated;

      if (paginated) {
        unawaited(_prime(-1, generation));
        unawaited(_prime(1, generation));
      }

      try {
        await current.ensure(
          count: (_pageIndex + _spreadsAhead + 1) * _columns + 1,
          cancelled: cancelled,
        );

        if (cancelled()) return;
        // A queued turn or an interrupted prefetch can exhaust the cursor
        // before this pass starts, without publishing final coverage.
        if (paginated && current.complete && !_publishedCompleteLayout) {
          _publishPage(
            _pageIndex,
            restoredOffset: widget.engine.locator.textOffset,
            preservedProgress: widget.engine.locator.localProgression,
          );
        } else {
          _publishPageCount(current);
        }

        _warmImages(
          current.pages,
          (_pageIndex - _spreadsBehind) * _columns,
          (_pageIndex + _spreadsAhead + 1) * _columns,
        );
        if (!paginated ||
            current.complete &&
                current.pages.length <=
                    (_pageIndex + _spreadsAhead + 1) * _columns) {
          unawaited(_prefetchChapter(1, generation));
        }
        if (_pageIndex < _spreadsBehind) {
          unawaited(_prefetchChapter(-1, generation));
        }
        if (paginated) await _countInBackground(current, generation);
      } catch (_) {
        // Foreground navigation surfaces errors. Speculation preserves the page.
      }
    });
  }

  @override
  void dispose() {
    _clearLayouts();
    _loadingTimer?.cancel();
    if (_layoutReady?.isCompleted == false) _layoutReady!.complete();
    widget.engine.removeListener(_changed);
    PaintingBinding.instance.systemFonts.removeListener(_fontsChanged);
    widget.engine.moveViewport = null;
    widget.engine._cancelTurns = null;
    widget.engine.prepareLocation = null;
    _selectionMenuController.remove();
    _pager.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preferences = widget.engine.preferences;
    if (preferences.layoutMode == ReaderLayoutMode.scroll &&
        widget.engine.renderer != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.engine.viewportCoverageChanged(0, 0);
      });
      return ReaderPageWheel(
        canTurn: _canTurnWithWheel,
        onScroll: _scrollBy,
        onTurn: _turnWithWheel,
        child: _withSwipes(
          scrolling: true,
          child: EpubScrollViewport(
            xhtml: widget.engine.currentChapterHtml,
            preferences: preferences,
            localProgression: widget.engine.locator.localProgression,
            restorationRevision: widget.engine.restorationRevision,
            renderer: widget.engine.renderer!,
            controller: _scrollController,
            onProgressChanged: (value) =>
                widget.engine.viewportPositionChanged(value),
          ),
        ),
      );
    }
    return ColoredBox(
      color: _pages.isEmpty
          ? ReaderLoadingScope.maybeOf(context)?.backgroundColor ??
                preferences.backgroundColor
          : preferences.backgroundColor,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(
            constraints.maxWidth.isFinite ? constraints.maxWidth : 600,
            constraints.maxHeight.isFinite ? constraints.maxHeight : 800,
          );
          final scaler =
              MediaQuery.maybeTextScalerOf(context) ?? TextScaler.noScaling;
          final direction = Directionality.of(context);
          final layout = preferences.textLayout(size, scaler);
          _columns = layout.columns;
          final width = layout.width;
          final contentSize = layout.contentSize;
          final geometry = (
            widget.engine.documentRevision,
            contentSize,
            preferences.fontFamily,
            preferences.fontSize,
            preferences.lineHeight,
            preferences.letterSpacing,
            preferences.paragraphSpacing,
            preferences.pageMargins,
            preferences.layoutMode,
            scaler,
            direction,
            _columns,
            _fontRevision,
          );

          if (_geometryKey != geometry) {
            _geometryKey = geometry;
            _contentSize = contentSize;
            _scaler = scaler;
            _direction = direction;
            _clearLayouts();
          }

          final key = (widget.engine.locator.spineIndex, geometry);

          if (_layoutKey != key) {
            _layoutKey = key;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _layoutKey == key && _busy) {
                widget.engine.viewportPreparing();
              }
            });
            _restoration = -1;
            _restoring = true;
            _busy = true;

            if (_layoutReady?.isCompleted == false) {
              _layoutReady!.complete();
            }

            _layoutReady = Completer<void>();
            _loadingTimer?.cancel();
            _showLoading = false;
            _loadingTimer = Timer(const Duration(milliseconds: 300), () {
              if (mounted && _busy) {
                setState(() => _showLoading = true);
              }
            });
            final cached = _layoutCache[key];
            _layout = cached == null
                ? _measure(
                    widget.engine.locator.spineIndex,
                    widget.engine.blocks,
                    target: widget.engine.locator,
                  )
                : SynchronousFuture(cached.pages);
          }
          return FutureBuilder<List<EpubRichPage>>(
            future: _layout,
            builder: (context, snapshot) {
              if (snapshot.hasError && _pages.isEmpty) {
                if (_layoutReady?.isCompleted == false) {
                  _layoutReady!.complete();
                }
                _busy = false;
                return ColoredBox(
                  color: preferences.backgroundColor,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Could not prepare these pages.',
                          style: TextStyle(color: preferences.foregroundColor),
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: () => setState(() => _layoutKey = null),
                          child: const Text('Try again'),
                        ),
                      ],
                    ),
                  ),
                );
              }
              final ready =
                  snapshot.connectionState == ConnectionState.done &&
                  snapshot.hasData &&
                  snapshot.data!.isNotEmpty;

              if (!ready && _pages.isEmpty) {
                return const ReaderLoading();
              }
              if (ready) {
                _displayPreferences = preferences;
                _displayColumns = _columns;
                _restore(snapshot.data!);
              } else if (snapshot.hasError) {
                _busy = false;
                _loadingTimer?.cancel();
                if (_layoutReady?.isCompleted == false) {
                  _layoutReady!.complete();
                }
              }

              final pages = ready ? snapshot.data! : _pages;
              final displayPreferences = ready
                  ? preferences
                  : _displayPreferences!;
              final columns = ready ? _columns : _displayColumns;
              Widget content;
              if (displayPreferences.layoutMode == ReaderLayoutMode.scroll) {
                final heights = [
                  for (final page in pages)
                    _pageHeight(page, displayPreferences),
                ];
                var cumulative = 0.0;
                _scrollOffsets = [
                  for (final height in heights)
                    (() {
                      final start = cumulative;
                      cumulative += height;
                      return start;
                    })(),
                ];
                content = ListView.custom(
                  key: ValueKey(_scrollController),
                  physics: const AlwaysScrollableScrollPhysics(),
                  controller: _scrollController,
                  itemExtentBuilder: (index, _) => heights[index],
                  childrenDelegate: _EpubScrollDelegate(
                    (context, index) => Align(
                      alignment: Alignment.topCenter,
                      child: SizedBox(
                        width: width,
                        child: _page(
                          pages[index],
                          displayPreferences,
                          scroll: true,
                        ),
                      ),
                    ),
                    childCount: pages.length,
                    extent: cumulative,
                  ),
                );
              } else {
                content = !ready
                    ? _spread(pages, _pageIndex, columns, displayPreferences)
                    : _pager.build(width, displayPreferences);
              }
              content = ReaderPageWheel(
                canTurn: (delta) => ready && _canTurnWithWheel(delta),
                onScroll:
                    displayPreferences.layoutMode == ReaderLayoutMode.scroll
                    ? _scrollBy
                    : null,
                onTurn: _turnWithWheel,
                child: content,
              );
              final surface = ReaderHighlightInteraction(
                hitTest: _highlightAt,
                isSelecting: () => _selectedText.isNotEmpty,
                child: _withSwipes(
                  scrolling:
                      displayPreferences.layoutMode == ReaderLayoutMode.scroll,
                  child:
                      Localizations.of<MaterialLocalizations>(
                            context,
                            MaterialLocalizations,
                          ) ==
                          null
                      ? content
                      : SelectionArea(
                          key: _selectionKey,
                          contextMenuBuilder: _selectionMenu,
                          onSelectionChanged: (selection) {
                            final selected =
                                selection?.plainText.isNotEmpty ?? false;
                            _selectedText = selection?.plainText ?? '';
                            if (!selected) {
                              _menuRevision++;
                              _menuBounds = null;
                              _selectionMenuController.remove();
                            }
                            _swipe.selectionChanged(selected);
                            ReaderInteractionScope.maybeOf(
                              context,
                            )?.onSelectionChanged(selected);
                          },
                          child: _SelectionStatusObserver(
                            onChanged: _selectionStatusChanged,
                            child: content,
                          ),
                        ),
                ),
              );
              return Stack(
                fit: StackFit.expand,
                children: [
                  IgnorePointer(ignoring: !ready, child: surface),
                  if (!ready && _showLoading && !snapshot.hasError)
                    const PositionedDirectional(
                      top: 8,
                      end: 8,
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  if (snapshot.hasError)
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: FilledButton(
                        onPressed: () => setState(() => _layoutKey = null),
                        child: const Text('Could not prepare pages. Try again'),
                      ),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _spread(
    List<EpubRichPage> pages,
    int index,
    int columns,
    ReaderPreferences preferences, {
    int? spine,
  }) => Row(
    key: ValueKey((
      'epub-spread',
      spine ?? widget.engine.locator.spineIndex,
      pages[index * columns].offset,
    )),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var column = 0; column < columns; column++)
        Expanded(
          child: index * columns + column < pages.length
              ? _page(
                  pages[index * columns + column],
                  preferences,
                  spine: spine,
                )
              : const SizedBox.shrink(),
        ),
    ],
  );

  double _pageHeight(EpubRichPage page, ReaderPreferences preferences) =>
      preferences.pageMargins.vertical +
      page.fragments.fold<double>(
        0,
        (sum, fragment) =>
            sum + fragment.height + fragment.spacing(preferences),
      );

  Widget _page(
    EpubRichPage page,
    ReaderPreferences preferences, {
    bool scroll = false,
    int? spine,
  }) {
    final highlights =
        ReaderInteractionScope.maybeOf(context)?.highlights.where((highlight) {
          final start = highlight.selection.start;
          return start is EpubReaderLocator &&
              start.spineIndex == (spine ?? widget.engine.locator.spineIndex);
        }).toList() ??
        const <ReaderHighlight>[];

    final children = [
      for (final fragment in page.fragments)
        Padding(
          padding: EdgeInsets.only(bottom: fragment.spacing(preferences)),
          child: buildEpubFragment(
            fragment,
            preferences,
            highlights: highlights,
          ),
        ),
    ];
    return Padding(
      padding: preferences.pageMargins,
      child: scroll
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            )
          // Oversized single lines remain reachable at extreme accessibility sizes.
          : ListView(
              physics: const ClampingScrollPhysics(),
              children: children,
            ),
    );
  }
}

final class _EpubScrollDelegate extends SliverChildBuilderDelegate {
  _EpubScrollDelegate(
    super.builder, {
    required super.childCount,
    required this.extent,
  });
  final double extent;
  @override
  double estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) => extent;
}

/// Observes selection completion without inserting a nested selection container.
final class _SelectionStatusObserver extends StatefulWidget {
  const _SelectionStatusObserver({
    required this.onChanged,
    required this.child,
  });
  final ValueChanged<SelectableRegionSelectionStatus> onChanged;
  final Widget child;

  @override
  State<_SelectionStatusObserver> createState() =>
      _SelectionStatusObserverState();
}

final class _SelectionStatusObserverState
    extends State<_SelectionStatusObserver> {
  ValueListenable<SelectableRegionSelectionStatus>? _status;

  void _changed() => widget.onChanged(_status!.value);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final status = SelectableRegionSelectionStatusScope.maybeOf(context);
    if (identical(status, _status)) return;
    _status?.removeListener(_changed);
    _status = status;
    _status?.addListener(_changed);
  }

  @override
  void dispose() {
    _status?.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
