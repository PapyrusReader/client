import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/models/daily_activity.dart';
import 'package:papyrus/providers/statistics_provider.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/themes/app_motion.dart';

double _readingMinutes(DailyActivity activity) =>
    activity is StatisticsActivity ? activity.minutes : activity.readingMinutes.toDouble();

double _pagesRead(DailyActivity activity) =>
    activity is StatisticsActivity ? activity.pages : activity.pagesRead.toDouble();

String _activityLabel(DailyActivity activity) =>
    activity is StatisticsActivity ? activity.intervalLabel : activity.dayName;

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// Formats a minutes value for the Y-axis (e.g., "0", "30m", "1h", "1.5h").
String _formatMinutesLabel(double value) {
  if (value <= 0) {
    return '0';
  }

  if (value < 1) {
    return '${(value * 60).round()}s';
  }

  if (value < 60) {
    return value == value.roundToDouble() ? '${value.round()}m' : '${value.toStringAsFixed(1)}m';
  }

  final hours = value / 60;

  if (hours == hours.truncateToDouble()) {
    return '${hours.toInt()}h';
  }

  return '${hours.toStringAsFixed(1)}h';
}

/// Formats a pages value for the Y-axis.
String _formatPagesLabel(double value) {
  if (value <= 0) {
    return '0';
  }

  return '${value.round()}';
}

/// Computes a nice Y-axis interval and maxY that align cleanly.
({double interval, double maxY}) _niceYAxis(double maxValue, {bool minutes = false}) {
  if (maxValue <= 0) {
    return (interval: 1.0, maxY: 4.0);
  }

  final rawInterval = maxValue / 4;
  final niceSteps = [
    if (minutes) ...[1 / 60, 5 / 60, 10 / 60, 15 / 60, 30 / 60],
    1,
    2,
    5,
    10,
    15,
    20,
    25,
    30,
    50,
    60,
    100,
    120,
    150,
    200,
    250,
    300,
    500,
    1000,
  ];
  var interval = (rawInterval / 100).ceil() * 100.0;

  for (final step in niceSteps) {
    if (step >= rawInterval) {
      interval = step.toDouble();
      break;
    }
  }

  final maxY = math.max(3, (maxValue / interval).ceil()) * interval;
  return (interval: interval, maxY: maxY);
}

/// Builds a Y-axis title widget.
Widget _buildYAxisLabel(double value, TextTheme textTheme, ColorScheme colorScheme, String Function(double) formatter) {
  return Padding(
    padding: const EdgeInsets.only(right: 4),
    child: Text(
      formatter(value),
      style: textTheme.labelSmall?.copyWith(color: colorScheme.onSurfaceVariant),
    ),
  );
}

String _activityAxisLabel(DailyActivity activity, int index, int count) {
  if (activity is StatisticsActivity && activity.bucketSize != StatisticsBucketSize.day) {
    return activity.axisLabel;
  }

  if (count <= 7) {
    return activity.dayLabel;
  }

  if (index == 0 || index == count - 1 || activity.date.day == 1) {
    return '${_months[activity.date.month - 1]} ${activity.date.day}';
  }

  return '${activity.date.day}';
}

class ReadingBar {
  const ReadingBar({required this.label, required this.value, required this.tooltip, this.highlight = false});

  final String label;
  final double value;
  final String tooltip;
  final bool highlight;
}

int _bottomLabelStep(BuildContext context, double width, List<ReadingBar> bars) {
  final textScaler = MediaQuery.textScalerOf(context);
  final availableWidth = math.max(1.0, width - textScaler.scale(60));
  final style = Theme.of(context).textTheme.labelSmall?.copyWith(fontWeight: FontWeight.bold);
  var labelWidth = 0.0;

  for (var index = 0; index < bars.length; index++) {
    final painter = TextPainter(
      text: TextSpan(text: bars[index].label, style: style),
      textDirection: Directionality.of(context),
      textScaler: textScaler,
    )..layout();

    labelWidth = math.max(labelWidth, painter.width);
    painter.dispose();
  }

  final bucketWidth = availableWidth / math.max(1, bars.length);
  final step = math.max(1, ((labelWidth + 12) / bucketWidth).ceil());
  return step;
}

/// Builds a bottom axis label for chart data points.
Widget _buildBottomLabel(
  double value,
  List<ReadingBar> bars,
  TextTheme textTheme,
  ColorScheme colorScheme, {
  required int labelStep,
  required String tickPrefix,
}) {
  final index = value.toInt();

  if (index < 0 || index >= bars.length || value != index.toDouble()) {
    return const SizedBox.shrink();
  }

  final count = bars.length;
  final showLabel = (count - 1 - index) % labelStep == 0;
  final bar = bars[index];

  return Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        key: ValueKey('$tickPrefix-axis-tick-$index'),
        width: 1,
        height: 4,
        color: colorScheme.outline,
      ),
      if (showLabel) ...[
        const SizedBox(height: 4),
        Text(
          bar.label,
          style: textTheme.labelSmall?.copyWith(
            color: bar.highlight ? colorScheme.primary : colorScheme.onSurfaceVariant,
            fontWeight: bar.highlight ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ],
    ],
  );
}

enum ReadingActivityMetric { time, pages }

/// Shared plotting and axes keep Time and Pages visually consistent.
class ReadingActivityBarChart extends StatelessWidget {
  final List<DailyActivity> activities;
  final ReadingActivityMetric metric;
  final bool isDesktop;
  final ValueChanged<int>? onSelected;

  const ReadingActivityBarChart({
    super.key,
    required this.activities,
    this.metric = ReadingActivityMetric.time,
    this.isDesktop = false,
    this.onSelected,
  });

  double _value(DailyActivity activity) =>
      metric == ReadingActivityMetric.time ? _readingMinutes(activity) : _pagesRead(activity);

  String _valueLabel(DailyActivity activity) {
    if (metric == ReadingActivityMetric.time) {
      return activity is StatisticsActivity ? chartDuration(activity.seconds) : activity.readingTimeLabel;
    }

    final pages = _pagesRead(activity);
    final count = pages == pages.roundToDouble() ? '${pages.round()}' : pages.toStringAsFixed(1);
    return '$count ${pages == 1 ? 'page' : 'pages'}';
  }

  @override
  Widget build(BuildContext context) {
    if (activities.isEmpty) {
      return _buildEmptyState(context);
    }

    return ReadingBarChart(
      bars: [
        for (final (index, activity) in activities.indexed)
          ReadingBar(
            label: _activityAxisLabel(activity, index, activities.length),
            value: _value(activity),
            tooltip: '${_activityLabel(activity)}\n${_valueLabel(activity)}',
            highlight: activity.isToday,
          ),
      ],
      rangeKey: (activities.first.date, activities.last.date, activities.length),
      metric: metric,
      isDesktop: isDesktop,
      onSelected: onSelected,
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return SizedBox(
      height: isDesktop ? 200 : 160,
      child: const EmptyState.compact(icon: Icons.bar_chart_outlined, title: 'No reading data for this period'),
    );
  }
}

String chartDuration(int seconds) {
  final remainder = seconds % 60;

  if (seconds >= 60 && seconds < 3600 && remainder > 0) {
    return '${seconds ~/ 60}m ${remainder}s';
  }

  return statisticsTime(seconds);
}

class ReadingBarChart extends StatelessWidget {
  const ReadingBarChart({
    super.key,
    required this.bars,
    required this.rangeKey,
    required this.isDesktop,
    this.metric = ReadingActivityMetric.time,
    this.tickPrefix = 'activity',
    this.onSelected,
  });

  final List<ReadingBar> bars;
  final Object rangeKey;
  final bool isDesktop;
  final ReadingActivityMetric metric;
  final String tickPrefix;
  final ValueChanged<int>? onSelected;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final chartHeight = isDesktop ? 200.0 : 160.0;
    final maxValue = bars.map((bar) => bar.value).reduce(math.max);
    final yAxis = _niceYAxis(maxValue, minutes: metric == ReadingActivityMetric.time);

    return SizedBox(
      height: chartHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availableWidth = constraints.maxWidth - MediaQuery.textScalerOf(context).scale(60);
          final barWidth = (availableWidth / bars.length * 0.6).clamp(4.0, isDesktop ? 20.0 : 16.0);
          final labelStep = _bottomLabelStep(context, constraints.maxWidth, bars);

          final duration = AppMotion.duration(context, AnimationDurations.standard);

          // A new range has different buckets. Interpolating by index can put a new bar above the old scale.
          final chart = BarChart(
            key: ValueKey(rangeKey),
            BarChartData(
              alignment: BarChartAlignment.spaceAround,
              minY: 0,
              maxY: yAxis.maxY,
              barTouchData: BarTouchData(
                enabled: true,
                touchCallback: (event, response) {
                  final index = response?.spot?.touchedBarGroupIndex;

                  if (event is FlTapUpEvent && index != null && bars[index].value > 0) {
                    onSelected?.call(index);
                  }
                },
                touchTooltipData: BarTouchTooltipData(
                  getTooltipColor: (group) => colorScheme.inverseSurface,
                  tooltipBorderRadius: BorderRadius.circular(AppRadius.md),
                  getTooltipItem: (group, groupIndex, rod, rodIndex) {
                    return BarTooltipItem(
                      bars[groupIndex].tooltip,
                      textTheme.bodySmall!.copyWith(color: colorScheme.onInverseSurface),
                    );
                  },
                ),
              ),
              titlesData: FlTitlesData(
                show: true,
                rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    interval: 1,
                    getTitlesWidget: (value, meta) => _buildBottomLabel(
                      value,
                      bars,
                      textTheme,
                      colorScheme,
                      labelStep: labelStep,
                      tickPrefix: tickPrefix,
                    ),
                    reservedSize: MediaQuery.textScalerOf(context).scale(28),
                  ),
                ),
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: MediaQuery.textScalerOf(context).scale(40),
                    interval: yAxis.interval,
                    getTitlesWidget: (value, meta) => _buildYAxisLabel(
                      value,
                      textTheme,
                      colorScheme,
                      metric == ReadingActivityMetric.time ? _formatMinutesLabel : _formatPagesLabel,
                    ),
                  ),
                ),
              ),
              gridData: FlGridData(
                show: true,
                drawVerticalLine: false,
                horizontalInterval: yAxis.interval,
                getDrawingHorizontalLine: (value) =>
                    FlLine(color: colorScheme.outline.withValues(alpha: 0.7), strokeWidth: 1),
              ),
              borderData: FlBorderData(
                show: true,
                border: Border(
                  top: BorderSide(color: colorScheme.outline.withValues(alpha: 0.7)),
                  bottom: BorderSide(color: colorScheme.outline),
                ),
              ),
              barGroups: bars.indexed.map((entry) {
                final (index, bar) = entry;

                return BarChartGroupData(
                  x: index,
                  barRods: [
                    BarChartRodData(
                      toY: bar.value,
                      color: bar.highlight ? colorScheme.primary : colorScheme.primary.withValues(alpha: 0.6),
                      width: barWidth,
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                    ),
                  ],
                );
              }).toList(),
            ),
            duration: duration,
          );

          return AnimatedSwitcher(
            key: ValueKey((AppMotion.disabled(context), metric)),
            duration: duration,
            // Let the switcher distinguish repeated visits to a range while its previous chart is fading out.
            transitionBuilder: (child, animation) => FadeTransition(opacity: animation, child: child),
            child: chart,
          );
        },
      ),
    );
  }
}
