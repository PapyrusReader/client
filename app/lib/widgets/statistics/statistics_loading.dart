import 'package:flutter/material.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/widgets/shared/skeleton.dart';
import 'package:papyrus/widgets/statistics/statistics_skeleton.dart';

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
  Widget build(BuildContext context) => SkeletonLoader(
    loading: onRetry == null && (child == null || preparing),
    builder: (showSkeleton) => _content(context, showSkeleton),
  );

  Widget _content(BuildContext context, bool showSkeleton) {
    final name = activity ? 'activity' : 'statistics';

    if (onRetry != null && !showSkeleton) {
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
        if (child != null) Visibility(visible: !showSkeleton, maintainState: true, child: child!),
        if (showSkeleton)
          _skeleton(context, name)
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

  Widget _skeleton(BuildContext context, String name) {
    final skeleton = Skeleton(
      semanticsLabel: 'Loading $name',
      child: StatisticsSkeleton(activity: activity),
    );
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
