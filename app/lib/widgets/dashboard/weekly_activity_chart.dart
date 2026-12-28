import 'package:flutter/material.dart';
import 'package:papyrus/providers/dashboard_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/dashboard/dashboard_heading.dart';
import 'package:papyrus/widgets/library/collection_line_height.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/widgets/statistics/reading_charts.dart';

class WeeklyActivityChart extends StatelessWidget {
  const WeeklyActivityChart({super.key, required this.provider});

  final DashboardProvider provider;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DashboardHeaderRow(
          title: 'Reading time',
          center: _navigation(context),
          action: SegmentedButton<ActivityPeriod>(
            segments: const [
              ButtonSegment(value: ActivityPeriod.week, label: Text('Week')),
              ButtonSegment(value: ActivityPeriod.month, label: Text('Month')),
            ],
            showSelectedIcon: false,
            selected: {provider.activityPeriod},
            onSelectionChanged: (selected) => provider.setActivityPeriod(selected.first),
          ),
        ),
        const SizedBox(height: Spacing.sm),
        if (provider.error != null)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text('Unable to load reading history.'),
              TextButton(onPressed: provider.refresh, child: const Text('Retry')),
            ],
          )
        else
          _activity(context),
      ],
    );
  }

  Widget _navigation(BuildContext context) {
    final period = provider.activityPeriod.name;
    final labelStyle = Theme.of(context).textTheme.titleSmall;

    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: 'Previous $period',
          onPressed: provider.goToPreviousPeriod,
          icon: const Icon(Icons.chevron_left),
        ),
        Flexible(
          child: Container(
            width: MediaQuery.textScalerOf(context).scale(120),
            // Cross-month dates and longer month names can wrap at large text sizes.
            constraints: BoxConstraints(minHeight: 2 * collectionLineHeight(context, labelStyle)),
            alignment: Alignment.center,
            child: Text(
              provider.periodLabel,
              style: labelStyle,
              textAlign: TextAlign.center,
            ),
          ),
        ),
        IconButton(
          tooltip: 'Next $period',
          onPressed: provider.canGoToNextPeriod ? provider.goToNextPeriod : null,
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    );
  }

  Widget _activity(BuildContext context) {
    final theme = Theme.of(context);
    final total = provider.periodSeconds;
    final average = provider.dailyAverageSeconds;
    final style = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);

    return LayoutBuilder(
      builder: (context, constraints) {
        // Reserve the same footer height for long totals, empty periods and loading.
        const day = Duration.secondsPerDay;
        String summary(int seconds, int daily, String separator) =>
            '${chartDuration(seconds)} total$separator${chartDuration(daily)} per day';

        TextSpan sample(String separator) => TextSpan(text: summary(31 * day - 1, day - 1, separator), style: style);
        final measure = TextPainter(
          text: sample(', '),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();

        final stacked = measure.width > constraints.maxWidth;
        if (stacked) {
          measure
            ..text = sample('\n')
            ..layout(maxWidth: constraints.maxWidth);
        }

        final footerHeight = measure.height + Spacing.md;
        measure.dispose();
        const chartHeight = 160.0;

        if (total == 0) {
          return SizedBox(
            height: chartHeight + footerHeight,
            child: provider.weeklyActivity.isEmpty
                ? const Center(child: AppCircularProgressIndicator())
                : const EmptyState.compact(icon: Icons.schedule_outlined, title: 'No reading time recorded'),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: chartHeight, child: _plot(context)),
            SizedBox(
              height: footerHeight,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Text(summary(total, average, stacked ? '\n' : ', '), style: style, textAlign: TextAlign.center),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _plot(BuildContext context) {
    final month = provider.activityPeriod == ActivityPeriod.month;
    final labelInset = month ? MediaQuery.textScalerOf(context).scale(20) : 0.0;

    return Padding(
      padding: EdgeInsets.only(right: labelInset),
      child: ReadingActivityBarChart(activities: provider.weeklyActivity),
    );
  }
}
