part of 'epub_reader_engine.dart';

/// The layout belongs to one document, chapter and geometry. Its tail can
/// grow during read-ahead, but the fragments of a prepared spread are stable.
final class _PreparedSpread {
  const _PreparedSpread(
    this.spine,
    this.index,
    this.layout,
    this.chapter,
    this.columns,
  );

  final int spine;
  final int index;
  final EpubPageLayout layout;
  final Map<String, Object?> chapter;
  final int columns;

  bool contains(int index) =>
      (index + 1) * columns <= layout.pages.length ||
      (layout.complete && index * columns < layout.pages.length);

  // The layout is unique to this spine, document revision and text geometry.
  // A separator-only page can share its text offset with the next page.
  (EpubPageLayout, int) get key => (layout, index);

  _PreparedSpread at(int index) =>
      _PreparedSpread(spine, index, layout, chapter, columns);
}

final class _Turn {
  _Turn(this.direction, this.animate, this.touch);

  final int direction;
  final bool animate;
  final bool touch;
  final result = Completer<bool>();
}

enum _TurnPhase { idle, waiting, dragging, settling }

/// One translation for the entire window. The committed page stays at slot
/// zero until the destination fills the viewport, including across chapters.
final class _EpubPager {
  _EpubPager(this.host)
    : _position = AnimationController.unbounded(vsync: host);

  final _EpubViewportState host;
  final AnimationController _position;
  final List<_Turn> _pending = [];
  final Set<int> _pointers = {};
  Map<(EpubPageLayout, int), Widget> _rendered = {};
  ReaderPreferences? _preferences;
  List<ReaderHighlight>? _highlights;
  _TurnPhase _phase = _TurnPhase.idle;
  Completer<void>? _layoutBarrier;

  int _revision = 0;
  double _width = 1;
  double _distance = 0;
  double _lastDelta = 0;
  double _origin = 0;
  int _firstSlot = 0;
  int _lastSlot = 0;
  int _requestedSlot = 0;
  bool _multiple = false;
  ValueChanged<int>? _guardedTurn;

  bool get idle => _phase == _TurnPhase.idle;

  // An in-flight counting cursor may still be measuring its current page
  // when read-ahead is cancelled. Pause it when the paginator next yields.
  Future<void> yieldLayout(EpubPageLayout cursor) async {
    await cursor.yieldWork();

    while ((_phase == _TurnPhase.dragging && _requestedSlot == 0) ||
        _phase == _TurnPhase.settling) {
      await (_layoutBarrier ??= Completer<void>()).future;
    }
  }

  void _resumeLayout() {
    _layoutBarrier?.complete();
    _layoutBarrier = null;
  }

  bool hasRendered(_PreparedSpread spread) => _rendered.containsKey(spread.key);

  void reset() {
    _revision++;
    _phase = _TurnPhase.idle;
    _resumeLayout();
    _position.value = 0;
    _resetPending();
    _requestedSlot = 0;
    _pointers.clear();
    _rendered.clear();
    _highlights = null;
  }

  void dispose() {
    reset();
    _position.dispose();
  }

  Future<bool> turn(
    int direction, {
    required bool animate,
    bool touch = false,
  }) {
    final request = _Turn(direction, animate, touch);
    _pending.add(request);
    if (idle) _advance();
    return request.result.future;
  }

  void _advance() {
    if (_pending.isEmpty) {
      _phase = _TurnPhase.idle;
      _resumeLayout();
      host._prefetch.schedule();
      return;
    }

    unawaited(_settle(_pending.first));
  }

  Future<void> _settle(_Turn? request) async {
    host._prefetch.pause();
    _requestedSlot = 0;
    final revision = ++_revision;
    bool cancelled() => revision != _revision;
    final direction = request?.direction ?? 0;
    _phase = _TurnPhase.waiting;

    try {
      var target = direction == 0 ? null : host._neighbor(direction);

      if (direction != 0 && target == null) {
        _resumeLayout();
        target = await host._prepareAdjacent(direction, cancelled);
        if (cancelled()) return;
      }

      if (target != null && request!.animate && !hasRendered(target)) {
        await host._mountDestination();
        if (cancelled()) return;
      }

      _phase = _TurnPhase.settling;
      final end = target == null ? 0.0 : direction.toDouble();
      final animation = _animateTo(end, request);

      if (animation != null) {
        await animation;
        if (cancelled()) return;
      }

      if (target != null) host._commitSpread(target, direction);
      if (cancelled()) return;
      _position.value = 0;
      if (request != null) {
        _pending.removeAt(0);
        request.result.complete(target != null);
      }
    } on TickerCanceled {
      return;
    } catch (error, stack) {
      if (cancelled()) return;
      if (request != null) {
        _pending.removeAt(0);
        request.result.completeError(error, stack);
      }
      reset();
    }

    _advance();
  }

  // Instant turns must commit synchronously, without yielding to another drag.
  Future<void>? _animateTo(double end, _Turn? request) {
    final remaining = (end - _position.value).abs();

    if (request?.animate == false || !host._animateTurns || remaining == 0) {
      return null;
    }

    final duration = request?.touch == true
        ? (180 * math.sqrt(remaining)).round().clamp(
            32,
            _pending.length > 1 ? 64 : 180,
          )
        : (120 + 120 * remaining).round().clamp(120, 240);

    return _position
        .animateTo(
          end,
          duration: Duration(milliseconds: duration),
          curve: Curves.easeOutCubic,
        )
        .orCancel;
  }

  void _down(DragDownDetails details) {
    _revision++;
    _position.stop();
    host._prefetch.pause();
    _phase = _TurnPhase.dragging;
    _requestedSlot = 0;
    _origin = _position.value;
    _distance = 0;
    _lastDelta = 0;
  }

  void _update(DragUpdateDetails details) {
    if (_multiple || _phase != _TurnPhase.dragging) return;
    final delta = -details.primaryDelta!;

    if (delta != 0) {
      _lastDelta = delta;
    }

    _distance += delta;

    if (!host._animateTurns || _guardedTurn != null) {
      return;
    }

    final pending = _pending.firstOrNull;

    if (pending != null && _reachedDestination(pending)) {
      _crossEdge(pending);
      if (_phase != _TurnPhase.dragging) return;
    }

    _followDrag();
  }

  bool _reachedDestination(_Turn turn) =>
      turn.touch &&
      _origin.sign == turn.direction &&
      _dragPosition == turn.direction;

  void _followDrag() {
    final value = _dragPosition;
    final slot = value.sign.toInt();

    if (_requestedSlot != 0 && _requestedSlot != slot) {
      host._prefetch.pause();
      _requestedSlot = 0;
    }

    if (slot >= _firstSlot && slot <= _lastSlot) {
      _position.value = value;
      return;
    }

    _position.value = 0;

    if (_requestedSlot != slot) {
      unawaited(_prepareDrag(slot));
    }
  }

  double get _dragPosition => (_origin + _distance / _width).clamp(-1.0, 1.0);

  // The next drag has brought the previous destination fully on screen.
  // Rebase the window under the finger and carry the excess distance forward.
  void _crossEdge(_Turn request) {
    final direction = request.direction;
    final target = host._neighbor(direction);

    if (target == null) {
      return;
    }

    final revision = _revision;
    host._commitSpread(target, direction);

    if (_revision != revision) {
      return;
    }

    _pending.removeAt(0);
    request.result.complete(true);
    _origin -= direction;
    _firstSlot = host._neighbor(-1) == null ? 0 : -1;
    _lastSlot = host._neighbor(1) == null ? 0 : 1;
  }

  // Keep the source in place until the requested spread can paint. The user
  // can keep moving, reverse or lift while the shared cursor is preparing it.
  Future<void> _prepareDrag(int slot) async {
    final cancelled = host._prefetch.cancellationCheck();
    _requestedSlot = slot;
    _resumeLayout();
    await host._prefetch.prime(slot, cancelled);

    if (cancelled() || _requestedSlot != slot || host._neighbor(slot) == null) {
      return;
    }

    _requestedSlot = 0;
    final value = _dragPosition;

    if (value.sign == slot) {
      _position.value = value;
    }
  }

  void _release(DragEndDetails details, _TouchStroke? stroke) {
    if (_phase != _TurnPhase.dragging) return;
    if (_multiple) return _cancel();

    final velocity = details.primaryVelocity ?? 0;
    final fling =
        stroke == null && velocity.abs() >= 500 && velocity * _lastDelta < 0;
    final direction = _distance.sign.toInt();
    final valid =
        stroke?.commits(_distance, _width) ?? _commitsMouseDrag(fling);
    final interrupted = _pending.firstOrNull;

    if (interrupted != null) {
      _resolveInterruption(
        interrupted,
        valid: valid,
        fling: fling,
        touch: stroke != null,
      );
      if (_pending.isNotEmpty) return _advance();
    } else if (valid &&
        direction != 0 &&
        !(fling && _distance * _lastDelta < 0)) {
      _swipe(direction, touch: stroke != null);
      return _advance();
    }

    unawaited(_settle(null));
  }

  void _resolveInterruption(
    _Turn interrupted, {
    required bool valid,
    required bool fling,
    required bool touch,
  }) {
    final direction = _distance.sign.toInt();

    if (direction == interrupted.direction && valid) {
      _swipe(direction, touch: touch);
    } else if (direction == -interrupted.direction &&
        (valid || fling || _draggedBack)) {
      _resetPending();
    }
  }

  bool _commitsMouseDrag(bool fling) {
    final threshold = host._animateTurns ? _width / 2 : 70;
    return _distance.abs() >= threshold ||
        (fling && _distance * _lastDelta > 0);
  }

  bool get _draggedBack =>
      _origin != 0 &&
      _distance.abs() >= kTouchSlop &&
      _position.value.abs() < .5;

  void _resetPending() {
    for (final request in _pending) {
      request.result.complete(true);
    }
    _pending.clear();
  }

  void _cancel() {
    if (_phase != _TurnPhase.dragging) return;
    if (_pending.isNotEmpty) {
      _advance();
    } else {
      unawaited(_settle(null));
    }
  }

  void _swipe(int direction, {required bool touch}) {
    final guardedTurn = _guardedTurn;
    if (guardedTurn != null) {
      guardedTurn(direction);
      return;
    }

    unawaited(
      turn(direction, animate: host._animateTurns, touch: touch).then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          if (!host.mounted) return;
          ScaffoldMessenger.maybeOf(host.context)?.showSnackBar(
            SnackBar(
              content: Text(error.toString()),
              action: SnackBarAction(
                label: 'Try again',
                onPressed: () {
                  if (host.mounted) host._requestTurn(direction);
                },
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _layer(_PreparedSpread spread, int slot, Widget child) {
    final active = slot == 0;
    return IgnorePointer(
      key: ValueKey(spread.key),
      ignoring: !active,
      child: ExcludeSemantics(
        excluding: !active,
        child: EpubSpreadSelection(active: active, child: child),
      ),
    );
  }

  List<Widget> _buildSpreads(ReaderPreferences preferences) {
    // Reuse the rich text widgets themselves. A page-count notification or a
    // slot change should not reconstruct spans, highlights or image providers.
    final previous = _rendered;
    _rendered = {};
    final children = <Widget>[];
    _firstSlot = 0;
    _lastSlot = 0;

    for (final slot in [-1, 0, 1]) {
      final spread = slot == 0 ? host._current : host._neighbor(slot);
      if (spread == null) continue;
      final child =
          previous[spread.key] ??
          host._spread(
            spread.layout.pages,
            spread.index,
            spread.columns,
            preferences,
            spine: spread.spine,
          );
      _rendered[spread.key] = child;
      _firstSlot = math.min(_firstSlot, slot);
      _lastSlot = math.max(_lastSlot, slot);
      children.add(_layer(spread, slot, child));
    }

    return children;
  }

  Widget build(double width, ReaderPreferences preferences) {
    _width = width;
    final interactions = ReaderInteractionScope.maybeOf(host.context);
    _guardedTurn = interactions?.guardedTurn;
    final highlights = interactions?.highlights;

    if (_preferences != preferences || !listEquals(_highlights, highlights)) {
      _rendered.clear();
      _preferences = preferences;
      _highlights = highlights;
    }

    final children = _buildSpreads(preferences);

    return Listener(
      onPointerDown: (event) {
        _pointers.add(event.pointer);
        _multiple = _pointers.length > 1;
        if (_multiple) _cancel();
      },
      onPointerUp: (event) => _pointers.remove(event.pointer),
      onPointerCancel: (event) {
        // An accepted horizontal drag can still receive onEnd after cancellation.
        _pointers.remove(event.pointer);
        _cancel();
      },
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          _PageDrag: GestureRecognizerFactoryWithHandlers<_PageDrag>(
            () => _PageDrag(host),
            (recognizer) => recognizer
              ..dragStartBehavior = DragStartBehavior.down
              ..onDown = _down
              ..onUpdate = _update
              ..onlyAcceptDragOnThreshold = true
              ..onCancel = _cancel
              ..onStart = (_) {
                interactions?.suppressTap();
              }
              ..onEnd = (details) => _release(details, recognizer.stroke),
          ),
        },
        child: Center(
          child: SizedBox(
            key: host._pageViewportKey,
            width: width,
            child: Flow(
              key: const ValueKey('epub-pager'),
              delegate: _SpreadFlow(_position, _firstSlot),
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}

/// Move the retained spreads in one paint pass. Pointer events and animation
/// ticks neither rebuild the page widgets nor lay out the text.
final class _SpreadFlow extends FlowDelegate {
  _SpreadFlow(this.position, this.firstSlot) : super(repaint: position);

  final Animation<double> position;
  final int firstSlot;

  @override
  BoxConstraints getConstraintsForChild(
    int index,
    BoxConstraints constraints,
  ) => BoxConstraints.tight(constraints.biggest);

  @override
  void paintChildren(FlowPaintingContext context) {
    final width = context.size.width;
    final left = (firstSlot - position.value) * width;

    for (var index = 0; index < context.childCount; index++) {
      context.paintChild(
        index,
        transform: Matrix4.translationValues(left + index * width, 0, 0),
      );
    }
  }

  @override
  bool shouldRepaint(_SpreadFlow oldDelegate) =>
      firstSlot != oldDelegate.firstSlot || position != oldDelegate.position;
}

final class _PageDrag extends HorizontalDragGestureRecognizer {
  _PageDrag(this.host);
  final _EpubViewportState host;
  _TouchStroke? stroke;

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerPanZoomStartEvent) {
      stroke = null;
    } else if (event is PointerDownEvent) {
      stroke = event.kind == PointerDeviceKind.touch
          ? _TouchStroke(event)
          : null;
    } else if (event is PointerMoveEvent || event is PointerUpEvent) {
      stroke?.track(event);
    }

    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind kind,
    double? deviceTouchSlop,
  ) {
    return stroke?.horizontal ??
        super.hasSufficientGlobalDistanceToAccept(kind, deviceTouchSlop);
  }

  @override
  bool isPointerAllowed(PointerEvent event) =>
      host._selectedText.isEmpty &&
      !host._overWideTable(event.position) &&
      (event.kind != PointerDeviceKind.mouse ||
          host._canStartMouseDrag(event.position)) &&
      super.isPointerAllowed(event);
}

/// Touch intent comes from the whole stroke. A sparse event stream may have no
/// velocity estimate, and the final sample can jitter back as the finger lifts.
final class _TouchStroke {
  _TouchStroke(this.start);

  final PointerDownEvent start;
  static const _startDistance = 5.0;
  static const _minimumSwipe = 24.0;
  static const _projection = Duration(milliseconds: 150);
  Duration _elapsed = Duration.zero;
  double _peak = 0;
  Axis? _axis;

  bool get horizontal => _axis == Axis.horizontal;

  void track(PointerEvent event) {
    final delta = event.position - start.position;
    _elapsed = event.timeStamp - start.timeStamp;
    final dx = delta.dx.abs();
    final dy = delta.dy.abs();

    if (_axis == null) {
      if (dx >= _startDistance && dx > dy) {
        _axis = Axis.horizontal;
      } else if (dy >= kTouchSlop) {
        _axis = Axis.vertical;
      }
    }

    if (_peak.sign != delta.dx.sign || dx > _peak.abs()) {
      _peak = delta.dx;
    }
  }

  bool commits(double distance, double width) {
    final travel = distance.abs();

    if (!horizontal || travel < _minimumSwipe) {
      return false;
    }

    // Let a deliberate pull back undo the drag, keeping small lift-off
    // movements from overriding the distance already covered.
    if (_peak.abs() - travel >= kTouchSlop) {
      return travel >= width / 2;
    }

    // Project the net movement using the stroke's average speed. Cap the
    // distance required for a slow drag on wide screens.
    final threshold = math.min(72.0, width * .18);

    final projected = _elapsed > Duration.zero
        ? travel * _projection.inMicroseconds / _elapsed.inMicroseconds
        : 0.0;

    return travel + projected >= threshold;
  }
}
