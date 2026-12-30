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
  (int, Object?)? _layoutKey;
  Object? _geometryKey;
  Size _contentSize = Size.zero;
  TextScaler _scaler = TextScaler.noScaling;
  TextDirection _direction = TextDirection.ltr;
  int _fontRevision = 0;
  final Map<(int, Object?), EpubPageLayout> _layoutCache = {};
  late final _prefetch = _EpubPrefetch(this);
  bool get _preparing => _restoring || _busy;
  bool get _paginated =>
      widget.engine.preferences.layoutMode == ReaderLayoutMode.paginated;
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
  _EpubScrollLayout? _scrollLayout;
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

  bool _overWideTable(Offset position) {
    var found = false;
    void visit(Element element) {
      if (found) return;
      final child = element.widget;
      if (child is EpubSpreadSelection && !child.active) return;
      if (child is EpubWideTable) {
        final box = element.findRenderObject();
        if (box is RenderBox && box.hasSize) {
          found = box.size.contains(box.globalToLocal(position));
        }
        return;
      }
      if (child is! EpubSelectionFragment) element.visitChildElements(visit);
    }

    (_selectionKey.currentContext ?? context).visitChildElements(visit);
    return found;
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
      final selection = highlight.selection;

      if (selection.start case EpubReaderLocator(
        spineIndex: final spine,
        textOffset: final start?,
      ) when spine == widget.engine.locator.spineIndex) {
        final end = selection.end;
        if (end is! EpubReaderLocator || end.textOffset == null) continue;
        final bounds = _highlightBoundsAt(position, start, end.textOffset!);

        if (bounds != null) return (highlight: highlight, bounds: bounds);
      }
    }

    return null;
  }

  Rect? _highlightBoundsAt(Offset position, int start, int end) {
    final rectangles = [
      for (final fragment in _fragments)
        ...fragment.rectangles(
          start - fragment.widget.fragment.offset,
          end - fragment.widget.fragment.offset,
        ),
    ];
    return rectangles.any((rectangle) => rectangle.contains(position))
        ? _visibleBounds(rectangles)
        : null;
  }

  ReaderSelection? _selectedPassage() {
    if (_selectedText.isEmpty) return null;
    int? first;
    int? last;

    for (final state in _fragments) {
      final selection = state.range;
      if (selection == null || selection.startOffset == selection.endOffset) {
        continue;
      }

      final offset = state.widget.fragment.offset;
      final start =
          (offset + math.min(selection.startOffset, selection.endOffset))
              .toInt();
      final end =
          (offset + math.max(selection.startOffset, selection.endOffset))
              .toInt();
      first = first == null ? start : math.min(first, start);
      last = last == null ? end : math.max(last, end);
    }

    if (first == null || last == null) return null;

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
      start: at(first),
      end: at(last),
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
      _scrollLayout = null;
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
    final engine = widget.engine;
    final preferences = engine.preferences;

    if (preferences.layoutMode != ReaderLayoutMode.scroll) {
      _scrollLayout = null;
    } else if (!identical(_scrollLayout?.pages, pages) ||
        _scrollLayout?.preferences != preferences) {
      _scrollLayout = _EpubScrollLayout(pages, preferences);
    }

    if (_restoration == engine.restorationRevision) return;

    _cancelTurns();
    _restoration = engine.restorationRevision;
    final target = _target(pages);
    _restoring = true;
    _pageIndex = target ~/ _columns;

    revealEpubTableColumn(pages[target], engine.locator, engine._tableOffsets);

    if (_scrollLayout case final layout?) {
      _resetScrollController(layout, target);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_pages, pages)) return;
      _finishRestoration(target);
    });
  }

  void _resetScrollController(_EpubScrollLayout layout, int target) {
    final extent = math.max(
      0.0,
      layout.extent -
          _contentSize.height -
          layout.preferences.pageMargins.vertical,
    );
    final previous = _scrollController;
    previous.removeListener(_scrollChanged);

    _scrollController = ScrollController(
      initialScrollOffset: layout.pixelsFor(
        widget.engine.locator,
        target,
        extent,
      ),
      keepScrollOffset: false,
    )..addListener(_scrollChanged);

    WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
  }

  void _finishRestoration(int target) {
    final layout = _scrollLayout;
    _restoring = true;

    if (layout != null && _scrollController.hasClients) {
      final extent = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(
        layout.pixelsFor(widget.engine.locator, target, extent),
      );
    }

    _restoring = false;
    _finishLayout();
    _showLoading = false;

    if (layout == null) {
      _publishPage(
        _pageIndex,
        restoredOffset: widget.engine.locator.textOffset,
      );
    } else {
      _scrollChanged();
    }

    _prefetch.schedule();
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
    if (!_paginated) return _moveScroll(direction);
    return _pager.turn(direction, animate: animate && _animateTurns);
  }

  bool _moveScroll(int direction) {
    if (!_scrollController.hasClients) return true;
    final position = _scrollController.position;

    if (direction > 0 && position.pixels >= position.maxScrollExtent - 1) {
      return false;
    }
    if (direction < 0 && position.pixels <= position.minScrollExtent + 1) {
      return false;
    }

    final next =
        (position.pixels + direction * position.viewportDimension * .85).clamp(
          0.0,
          position.maxScrollExtent,
        );

    if ((next - position.pixels).abs() < 1) return false;
    _scrollController.jumpTo(next);
    return true;
  }

  void _cancelTurns() {
    _prefetch.pause();
    _chapterEdges.clear();
    _pager.reset();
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
      widget.engine._chapterBlocks(chapter),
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
    final spreads = (_pages.length / _columns).ceil();
    if (_preparing || index < 0 || index >= spreads) return;

    _pageIndex = index;
    final page = index * _columns;
    final after = math.min(page + _columns, _pages.length);
    final layout = _layoutCache[_layoutKey];
    final complete = layout?.complete ?? true;
    final local = complete
        ? (spreads <= 1 ? 0.0 : index / (spreads - 1))
        : _pages[page].offset / math.max(1, widget.engine.contentLength);
    final coverageEnd = _coverageEnd(after, complete);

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

  int _coverageEnd(int after, bool complete) {
    if (after < _pages.length) return _pages[after].offset;
    if (complete || _pages.last.fragments.isEmpty) {
      return widget.engine.contentLength;
    }
    final fragment = _pages.last.fragments.last;
    return fragment.block.offset + fragment.end;
  }

  void _scrollChanged() {
    final layout = _scrollLayout;

    if (layout == null ||
        widget.engine.renderer != null ||
        _preparing ||
        !_scrollController.hasClients) {
      return;
    }

    final position = _scrollController.position;
    final pixels = position.pixels;
    final index = layout.pageAt(pixels);
    final offset = layout.firstOffset(index, pixels);
    final max = position.maxScrollExtent;
    final atEnd = pixels >= max - 1;
    final bottom = pixels + position.viewportDimension;
    final length = widget.engine.contentLength;

    widget.engine.viewportChanged(
      max <= 0 ? 0 : (pixels / max).clamp(0, 1),
      textOffset: offset,
      pageNumber: index + 1,
      pageCount: layout.pages.length,
      coverageStart: offset,
      // Include the normalized separator after the final fragment.
      coverageEnd: atEnd
          ? length
          : layout.lastOffset(index, bottom, offset).clamp(0, length),
      pageRanges: layout.visibleRanges(index, bottom, length),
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
      onPointerUp: _endScrollSwipe,
      child: NotificationListener<ScrollNotification>(
        onNotification: _trackScrollBoundary,
        child: child,
      ),
    );
  }

  void _endScrollSwipe(PointerUpEvent event) {
    final offset = _swipe.end(event);
    if (offset == null || !_scrollController.hasClients) return;

    final drag = offset.dy;
    if (drag.abs() < 70 || drag.abs() <= offset.dx.abs()) return;

    final direction = drag < 0 ? 1 : -1;
    final overscroll = direction * _scrollBoundaryDrag;

    if (overscroll >= _scrollBoundaryThreshold || _stayedAtEdge(direction)) {
      _requestTurn(direction);
    }
  }

  bool _stayedAtEdge(int direction) {
    final position = _scrollController.position;

    if (direction > 0) {
      final end = position.maxScrollExtent - 1;
      return _startScroll >= end && position.pixels >= end;
    }

    final start = position.minScrollExtent + 1;
    return _startScroll <= start && position.pixels <= start;
  }

  bool _canTurnWithWheel(Offset delta) {
    if (_preparing) return false;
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
    if (_preparing || !_scrollController.hasClients) return;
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

    _prefetch.pause();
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
    if (_preparing ||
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

  void _publishPrefetch(EpubPageLayout layout) {
    // A turn can exhaust the cursor before prefetch publishes final coverage.
    if (_paginated && layout.complete && !_publishedCompleteLayout) {
      _publishPage(
        _pageIndex,
        restoredOffset: widget.engine.locator.textOffset,
        preservedProgress: widget.engine.locator.localProgression,
      );
    } else {
      _publishPageCount(layout);
    }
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
      child: LayoutBuilder(builder: _buildLayout),
    );
  }

  Widget _buildLayout(BuildContext context, BoxConstraints constraints) {
    final preferences = widget.engine.preferences;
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
      _beginLayout(key);
    }

    return FutureBuilder<List<EpubRichPage>>(
      future: _layout,
      builder: (context, snapshot) => _buildPages(context, snapshot, width),
    );
  }

  void _beginLayout((int, Object) key) {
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

  void _finishLayout() {
    _busy = false;
    _loadingTimer?.cancel();
    if (_layoutReady?.isCompleted == false) _layoutReady!.complete();
  }

  void _retryLayout() => setState(() => _layoutKey = null);

  Widget _layoutError(ReaderPreferences preferences) {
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
              onPressed: _retryLayout,
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPages(
    BuildContext context,
    AsyncSnapshot<List<EpubRichPage>> snapshot,
    double width,
  ) {
    final ready =
        snapshot.connectionState == ConnectionState.done &&
        snapshot.hasData &&
        snapshot.data!.isNotEmpty;

    if (ready) {
      _displayPreferences = widget.engine.preferences;
      _displayColumns = _columns;
      _restore(snapshot.data!);
    } else if (snapshot.hasError) {
      _finishLayout();
      if (_pages.isEmpty) return _layoutError(widget.engine.preferences);
    } else if (_pages.isEmpty) {
      return const ReaderLoading();
    }

    final display = _displayPreferences!;
    final scrolling = display.layoutMode == ReaderLayoutMode.scroll;

    final content = ReaderPageWheel(
      canTurn: (delta) => ready && _canTurnWithWheel(delta),
      horizontalScrollAt: _overWideTable,
      onScroll: scrolling ? _scrollBy : null,
      onTurn: _turnWithWheel,
      child: _pageSurface(width, display, ready),
    );

    final surface = ReaderHighlightInteraction(
      hitTest: _highlightAt,
      isSelecting: () => _selectedText.isNotEmpty,
      child: _withSwipes(
        scrolling: scrolling,
        child: _withSelection(context, content),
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
              onPressed: _retryLayout,
              child: const Text('Could not prepare pages. Try again'),
            ),
          ),
      ],
    );
  }

  Widget _pageSurface(double width, ReaderPreferences preferences, bool ready) {
    if (preferences.layoutMode == ReaderLayoutMode.paginated) {
      return ready
          ? _pager.build(width, preferences)
          : _spread(_pages, _pageIndex, _displayColumns, preferences);
    }

    final layout = _scrollLayout!;

    return ListView.custom(
      key: ValueKey(_scrollController),
      physics: const AlwaysScrollableScrollPhysics(),
      controller: _scrollController,
      itemExtentBuilder: (index, _) => layout.heights[index],
      childrenDelegate: _EpubScrollDelegate(
        (context, index) => Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: width,
            child: _page(layout.pages[index], preferences),
          ),
        ),
        childCount: layout.pages.length,
        extent: layout.extent,
      ),
    );
  }

  Widget _withSelection(BuildContext context, Widget content) {
    if (Localizations.of<MaterialLocalizations>(
          context,
          MaterialLocalizations,
        ) ==
        null) {
      return content;
    }

    return SelectionArea(
      key: _selectionKey,
      contextMenuBuilder: _selectionMenu,
      onSelectionChanged: (selection) {
        final selected = selection?.plainText.isNotEmpty ?? false;
        _selectedText = selection?.plainText ?? '';
        if (!selected) {
          _menuRevision++;
          _menuBounds = null;
          _selectionMenuController.remove();
        }
        _swipe.selectionChanged(selected);
        ReaderInteractionScope.maybeOf(context)?.onSelectionChanged(selected);
      },
      child: _SelectionStatusObserver(
        onChanged: _selectionStatusChanged,
        child: content,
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

  Future<void> _followLink(String href) async {
    if (_preparing || _selectedText.isNotEmpty) return;
    final interactions = ReaderInteractionScope.maybeOf(context);
    try {
      await widget.engine.followLink(
        href,
        confirmNavigation: interactions?.confirmNavigation,
      );
    } on ReaderException catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  Widget _page(EpubRichPage page, ReaderPreferences preferences, {int? spine}) {
    final chapter = spine ?? widget.engine.locator.spineIndex;
    final highlights =
        ReaderInteractionScope.maybeOf(context)?.highlights.where((highlight) {
          final start = highlight.selection.start;
          return start is EpubReaderLocator && start.spineIndex == chapter;
        }).toList() ??
        const <ReaderHighlight>[];

    final children = buildEpubPageChildren(
      page,
      preferences,
      tableVisit: (spine: chapter, offsets: widget.engine._tableOffsets),
      render: (fragment) => Padding(
        padding: EdgeInsets.only(bottom: fragment.spacing(preferences)),
        child: buildEpubFragment(
          fragment,
          preferences,
          highlights: highlights,
          worker: widget.engine._worker,
          onLink: _followLink,
        ),
      ),
    );

    return Padding(
      padding: preferences.pageMargins,
      child: preferences.layoutMode == ReaderLayoutMode.scroll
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
