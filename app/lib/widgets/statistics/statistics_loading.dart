import 'package:flutter/material.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// Keep the page mounted during refreshes so filters and scroll positions stay put.
class StatisticsLoading extends StatelessWidget {
  const StatisticsLoading({
    super.key,
    required this.loading,
    required this.child,
    this.activity = false,
    this.preparing = false,
    this.onRetry,
  });

  final bool activity;
  final bool preparing;
  final bool loading;
  final Widget? child;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final name = activity ? 'activity' : 'statistics';

    if (onRetry != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Unable to load $name.'),
            TextButton(onPressed: onRetry, child: const Text('Try again')),
          ],
        ),
      );
    }

    final padding = libraryPageHorizontalPadding(context);

    return Stack(
      fit: StackFit.expand,
      children: [
        if (child != null) Visibility(visible: !preparing, maintainState: true, child: child!),
        if (child == null || preparing)
          Semantics(label: 'Loading $name', child: _skeleton(context))
        else if (loading)
          Positioned(
            top: 0,
            left: padding,
            right: padding,
            child: AppLinearProgressIndicator(semanticsLabel: 'Updating $name'),
          ),
      ],
    );
  }

  Widget _skeleton(BuildContext context) {
    final skeleton = _StatisticsSkeleton(activity: activity);
    final position = DefaultTabController.maybeOf(context)?.animation;
    if (position == null) return skeleton;

    // TabBarView keeps Activity mounted even when it is entirely offscreen.
    final index = activity ? 1 : 0;
    return ListenableBuilder(
      listenable: position,
      child: skeleton,
      builder: (context, child) => TickerMode(enabled: (position.value - index).abs() < 1, child: child!),
    );
  }
}

class _StatisticsSkeleton extends StatefulWidget {
  const _StatisticsSkeleton({required this.activity});

  final bool activity;

  @override
  State<_StatisticsSkeleton> createState() => _StatisticsSkeletonState();
}

class _StatisticsSkeletonState extends State<_StatisticsSkeleton> with SingleTickerProviderStateMixin {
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

  late final _sweep = AnimationController(vsync: this, duration: const Duration(milliseconds: 1450));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    if (AppMotion.disabled(context)) {
      _sweep.stop();
    } else if (!_sweep.isAnimating) {
      _sweep.repeat();
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final animate = !AppMotion.disabled(context);
    final blocks = _blocks(context, animate ? 0.15 : 0.075);
    if (!animate) return blocks;

    return AnimatedBuilder(
      animation: _sweep,
      child: blocks,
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

  Widget _blocks(BuildContext context, double opacity) {
    final activity = widget.activity;
    final colors = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).width < Breakpoints.tablet;

    Widget placeholder(double height, {double? width}) => Container(
      height: height,
      width: width,
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: opacity),
        borderRadius: BorderRadius.circular(Spacing.sm),
      ),
    );

    return SingleChildScrollView(
      primary: false,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.all(libraryPageHorizontalPadding(context)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Spacing.lg,
        children: [
          if (!activity) ...[
            Align(alignment: AlignmentDirectional.centerStart, child: placeholder(40, width: 280)),
            Row(
              spacing: Spacing.md,
              children: [
                for (var i = 0; i < (compact ? 2 : 4); i++) Expanded(child: placeholder(52)),
              ],
            ),
          ],
          placeholder(240),
          if (activity)
            for (var i = 0; i < 4; i++) placeholder(64)
          else
            placeholder(200),
        ],
      ),
    );
  }
}
