import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:papyrus/themes/app_motion.dart';

/// Smooth web trackpad input for one vertical collection. Pass the same
/// controller to the child when the page manages its scroll position.
class CollectionScrollView extends StatefulWidget {
  const CollectionScrollView({super.key, this.controller, required this.child});

  final CollectionScrollController? controller;
  final Widget child;

  @override
  State<CollectionScrollView> createState() => _CollectionScrollViewState();
}

class _CollectionScrollViewState extends State<CollectionScrollView> {
  static final _platforms = TargetPlatform.values.toSet();
  CollectionScrollController? _ownedController;

  @override
  void dispose() {
    _ownedController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb) {
      return widget.child;
    }

    final controller = widget.controller ?? (_ownedController ??= CollectionScrollController());
    final reduceMotion = AppMotion.disabled(context);

    return Listener(
      // Flutter resolves the winning scrollable after dispatching the signal.
      onPointerSignal: (event) =>
          controller._smoothTrackpad = !reduceMotion && event.kind == PointerDeviceKind.trackpad,
      child: PrimaryScrollController(
        controller: controller,
        automaticallyInheritForPlatforms: _platforms,
        child: widget.child,
      ),
    );
  }
}

class CollectionScrollController extends ScrollController {
  CollectionScrollController({super.keepScrollOffset});

  bool _smoothTrackpad = false;

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) {
    if (!kIsWeb) {
      return super.createScrollPosition(physics, context, oldPosition);
    }

    return _CollectionScrollPosition(
      this,
      physics: physics,
      context: context,
      oldPosition: oldPosition,
      keepScrollOffset: keepScrollOffset,
    );
  }
}

class _CollectionScrollPosition extends ScrollPositionWithSingleContext {
  _CollectionScrollPosition(
    this.controller, {
    required super.physics,
    required super.context,
    required super.keepScrollOffset,
    super.oldPosition,
  });

  final CollectionScrollController controller;

  @override
  void pointerScroll(double delta) {
    if (!controller._smoothTrackpad || delta == 0) {
      super.pointerScroll(delta);
      return;
    }

    updateUserScrollDirection(delta < 0 ? ScrollDirection.forward : ScrollDirection.reverse);

    if (activity case final _TrackpadScroll scroll) {
      scroll.add(delta);
    } else {
      beginActivity(_TrackpadScroll(this)..add(delta));
    }
  }
}

/// Browsers may batch several touchpad samples before a frame. Average two
/// consecutive targets so a burst is spread across frames, with no extra fling.
class _TrackpadScroll extends ScrollActivity {
  _TrackpadScroll(_CollectionScrollPosition position)
    : _target = position.pixels,
      _previousTarget = position.pixels,
      super(position) {
    _ticker = position.context.vsync.createTicker(_tick)..start();
  }

  late final Ticker _ticker;
  double _target;
  double _previousTarget;
  Duration _lastTick = Duration.zero;

  @override
  double velocity = 0;

  @override
  bool get isScrolling => true;

  @override
  // Trackpad scrolling has no pressed pointer. Keep rows and actions interactive.
  bool get shouldIgnorePointer => false;

  _CollectionScrollPosition get _position => delegate as _CollectionScrollPosition;

  void add(double delta) {
    _target = (_target + delta).clamp(_position.minScrollExtent, _position.maxScrollExtent);
  }

  @override
  void applyNewDimensions() {
    _target = _target.clamp(_position.minScrollExtent, _position.maxScrollExtent);
    _previousTarget = _previousTarget.clamp(_position.minScrollExtent, _position.maxScrollExtent);
  }

  void _tick(Duration elapsed) {
    final position = _position;
    final next = (_previousTarget + _target) / 2;
    final distance = next - position.pixels;

    if (distance == 0 && _previousTarget == _target) {
      position.goIdle();
      return;
    }

    final micros = (elapsed - _lastTick).inMicroseconds;

    if (micros > 0) {
      velocity = distance * Duration.microsecondsPerSecond / micros;
    }

    _lastTick = elapsed;
    _previousTarget = _target;
    position.setPixels(next.clamp(position.minScrollExtent, position.maxScrollExtent));
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }
}
