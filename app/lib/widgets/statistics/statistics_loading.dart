import 'package:flutter/material.dart';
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
    this.onRetry,
  });

  final bool activity;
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

    if (child == null) {
      return Semantics(
        label: 'Loading $name',
        child: _StatisticsSkeleton(activity: activity),
      );
    }

    final padding = libraryPageHorizontalPadding(context);

    return Stack(
      fit: StackFit.expand,
      children: [
        child!,
        if (loading)
          Positioned(
            top: 0,
            left: padding,
            right: padding,
            child: AppLinearProgressIndicator(semanticsLabel: 'Updating $name'),
          ),
      ],
    );
  }
}

class _StatisticsSkeleton extends StatelessWidget {
  const _StatisticsSkeleton({required this.activity});

  final bool activity;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).width < Breakpoints.tablet;

    Widget placeholder(double height, {double? width}) => Container(
      height: height,
      width: width,
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: 0.075),
        borderRadius: BorderRadius.circular(Spacing.sm),
      ),
    );

    return SingleChildScrollView(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.all(compact ? Spacing.md : Spacing.lg),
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
