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
  (EpubPageLayout, int) get key =>
      (layout, layout.pages[index * columns].offset);

  _PreparedSpread at(int index) =>
      _PreparedSpread(spine, index, layout, chapter, columns);
}

final class _Turn {
  _Turn(this.direction, this.animate);

  final int direction;
  final bool animate;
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
  bool _multiple = false;
  ValueChanged<int>? _guardedTurn;

  bool get idle => _phase == _TurnPhase.idle;

  // An in-flight counting cursor may still be measuring its current page
  // when read-ahead is cancelled. Pause it when the paginator next yields.
  Future<void> yieldLayout(EpubPageLayout cursor) async {
    await cursor.yieldWork();

    while (_phase == _TurnPhase.dragging || _phase == _TurnPhase.settling) {
      await (_layoutBarrier ??= Completer<void>()).future;
    }
  }

  void _resumeLayout() {
    _layoutBarrier?.complete();
    _layoutBarrier = null;
  }

  void reset() {
    _revision++;
    _phase = _TurnPhase.idle;
    _resumeLayout();
    _position.value = 0;
    _resetPending();
    _pointers.clear();
    _rendered.clear();
    _highlights = null;
  }

  void dispose() {
    reset();
    _position.dispose();
  }

  Future<bool> turn(int direction, {required bool animate}) {
    final request = _Turn(direction, animate);
    _pending.add(request);
    if (idle) _advance();
    return request.result.future;
  }

  void _advance() {
    if (_pending.isEmpty) {
      _phase = _TurnPhase.idle;
      _resumeLayout();
      host._schedulePrefetch();
      return;
    }

    host._pausePrefetch();
    unawaited(_settle(_pending.first));
  }

  Future<void> _settle(_Turn? request) async {
    final revision = ++_revision;
    bool cancelled() => revision != _revision;
    final direction = request?.direction ?? 0;
    _phase = _TurnPhase.waiting;

    try {
      _PreparedSpread? target;
      if (direction != 0) {
        target = host._neighbor(direction);
        if (target == null) {
          _resumeLayout();
          target = await host._prepareAdjacent(direction, cancelled);
          if (cancelled()) return;
        }
        if (target != null &&
            request!.animate &&
            !_rendered.containsKey(target.key)) {
          await host._mountDestination();
          if (cancelled()) return;
        }
      }

      _phase = _TurnPhase.settling;
      final end = target == null ? 0.0 : direction.toDouble();
      final remaining = (end - _position.value).abs();

      if ((request?.animate ?? true) && host._animateTurns && remaining > 0) {
        await _position
            .animateTo(
              end,
              duration: Duration(
                milliseconds: (120 + 120 * remaining).round().clamp(120, 240),
              ),
              curve: Curves.easeOutCubic,
            )
            .orCancel;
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

  void _down(DragDownDetails details) {
    _revision++;
    _position.stop();
    host._pausePrefetch();
    _phase = _TurnPhase.dragging;
    _origin = _position.value;
    _distance = 0;
    _lastDelta = 0;
  }

  void _update(DragUpdateDetails details) {
    if (_multiple || _phase != _TurnPhase.dragging) return;
    final delta = -details.primaryDelta!;
    if (delta != 0) _lastDelta = delta;
    _distance += delta;
    if (!host._animateTurns || _guardedTurn != null) {
      return;
    }

    final value = (_origin + _distance / _width).clamp(-1.0, 1.0);
    final direction = value.sign.toInt();
    final target = direction == 0 ? null : host._neighbor(direction);
    _position.value = target != null && _rendered.containsKey(target.key)
        ? value
        : 0;
  }

  void _release(DragEndDetails details) {
    if (_phase != _TurnPhase.dragging) return;
    if (_multiple) return _cancel();
    final velocity = details.primaryVelocity ?? 0;
    final fling = velocity.abs() >= 500 && velocity * _lastDelta < 0;
    final threshold = host._animateTurns ? _width / 2 : 70;
    final direction = _distance.sign.toInt();
    final valid =
        _distance.abs() >= threshold || (fling && _distance * _lastDelta > 0);
    final interrupted = _pending.firstOrNull;

    if (interrupted != null) {
      if (direction == interrupted.direction && valid) {
        _swipe(direction);
      } else if (direction == -interrupted.direction &&
          (valid || fling || (_origin != 0 && _position.value.abs() < .5))) {
        _resetPending();
      }

      if (_pending.isNotEmpty) {
        _advance();
        return;
      }
    } else if (valid &&
        direction != 0 &&
        !(fling && _distance * _lastDelta < 0)) {
      _swipe(direction);
      _advance();
      return;
    }

    unawaited(_settle(null));
  }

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

  void _swipe(int direction) {
    final guardedTurn = _guardedTurn;
    if (guardedTurn != null) {
      guardedTurn(direction);
      return;
    }

    unawaited(
      turn(direction, animate: host._animateTurns).then<void>(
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
    return SlideTransition(
      key: ValueKey(spread.key),
      position: _position.drive(
        Tween(begin: Offset(slot.toDouble(), 0), end: Offset(slot - 1.0, 0)),
      ),
      child: IgnorePointer(
        ignoring: !active,
        child: ExcludeSemantics(
          excluding: !active,
          child: EpubSpreadSelection(
            active: active,
            child: RepaintBoundary(child: child),
          ),
        ),
      ),
    );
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

    // Reuse the rich text widgets themselves. A page-count notification or a
    // slot change should not reconstruct spans, highlights or image providers.
    final previous = _rendered;
    _rendered = {};
    final children = <Widget>[];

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
      children.add(_layer(spread, slot, child));
    }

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
              ..onEnd = _release
              ..onCancel = _cancel,
          ),
        },
        child: Center(
          child: SizedBox(
            key: host._pageViewportKey,
            width: width,
            child: ClipRect(
              key: const ValueKey('epub-pager'),
              child: Stack(
                fit: StackFit.expand,
                clipBehavior: Clip.none,
                children: children,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _PageDrag extends HorizontalDragGestureRecognizer {
  _PageDrag(this.host);
  final _EpubViewportState host;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      host._selectedText.isEmpty &&
      (event.kind != PointerDeviceKind.mouse ||
          host._canStartMouseDrag(event.position)) &&
      super.isPointerAllowed(event);
}
