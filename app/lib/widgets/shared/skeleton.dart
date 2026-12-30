import 'dart:async';

import 'package:flutter/material.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';

/// Keep the same skeleton mounted for at least 200 ms, even if data arrives earlier.
class SkeletonLoader extends StatefulWidget {
  const SkeletonLoader({super.key, required this.loading, required this.builder});

  final bool loading;
  final Widget Function(bool showSkeleton) builder;

  @override
  State<SkeletonLoader> createState() => _SkeletonLoaderState();
}

class _SkeletonLoaderState extends State<SkeletonLoader> {
  Timer? _minimum;

  @override
  void initState() {
    super.initState();

    if (widget.loading) {
      _startMinimum();
    }
  }

  @override
  void didUpdateWidget(SkeletonLoader oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.loading && !oldWidget.loading && _minimum == null) {
      _startMinimum();
    }
  }

  void _startMinimum() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;

      _minimum = Timer(const Duration(milliseconds: 200), () {
        setState(() => _minimum = null);
      });
    });
  }

  @override
  void dispose() {
    _minimum?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(widget.loading || _minimum != null);
}

class Skeleton extends StatelessWidget {
  const Skeleton({super.key, required this.semanticsLabel, required this.child});

  final String semanticsLabel;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    label: semanticsLabel,
    child: AppMotion.disabled(context) ? child : _Shimmer(child: child),
  );
}

class _Shimmer extends StatefulWidget {
  const _Shimmer({required this.child});

  final Widget child;

  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer> with SingleTickerProviderStateMixin {
  static const _wave = LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: [
      Colors.black45,
      Colors.black54,
      Colors.black87,
      Colors.black,
      Colors.black87,
      Colors.black54,
      Colors.black45,
    ],
  );

  late final _sweep = AnimationController(vsync: this, duration: const Duration(milliseconds: 1450))..repeat();

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _sweep,
      child: widget.child,
      builder: (context, child) {
        final progress = Directionality.of(context) == TextDirection.ltr ? _sweep.value : 1 - _sweep.value;

        return ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) {
            final width = (bounds.width * 0.36).clamp(120.0, 280.0);
            final left = bounds.left + (bounds.width + width) * progress - width;
            return _wave.createShader(Rect.fromLTWH(left, bounds.top, width, bounds.height));
          },
          child: child,
        );
      },
    );
  }
}

class SkeletonBlock extends StatelessWidget {
  const SkeletonBlock(this.height, {super.key, this.width, this.radius = Spacing.sm});

  final double height;
  final double? width;
  final double radius;

  static Color color(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: AppMotion.disabled(context) ? 0.075 : 0.15);

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      width: width,
      decoration: BoxDecoration(
        color: color(context),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}
