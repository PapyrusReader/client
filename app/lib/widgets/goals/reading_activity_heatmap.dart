import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/reading_activity_calendar.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/themes/design_tokens.dart';

class ReadingActivityHeatmap extends StatefulWidget {
  static const gap = 3.0;

  static ({double labelWidth, double cell, double stride}) gridSize(BuildContext context, double width, int columns) {
    final texts = Theme.of(context).textTheme;
    final labelWidth = MediaQuery.textScalerOf(context).scale(24);

    final labelPainter = TextPainter(
      text: TextSpan(text: 'M', style: texts.labelSmall),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();

    final minCell = math.max(11.0, labelPainter.height + 2 - gap);
    labelPainter.dispose();

    final cell = ((width - labelWidth) / columns - gap).clamp(minCell, math.max(20.0, minCell)).toDouble();

    return (labelWidth: labelWidth, cell: cell, stride: cell + gap);
  }

  const ReadingActivityHeatmap({
    super.key,
    this.activities = const [],
    this.calendar,
    this.availableYears,
    required this.year,
    required this.timezone,
    required this.now,
    required this.onYearChanged,
    required this.onDaySelected,
    this.selectedRange,
    this.onReady,
  });

  final List<ReadingActivity> activities;
  final Map<DateTime, ReadingActivityDay>? calendar;
  final List<int>? availableYears;
  final int year;
  final String timezone;
  final DateTime now;
  final ValueChanged<int> onYearChanged;
  final ValueChanged<DateTime> onDaySelected;
  final GoalRange? selectedRange;
  final VoidCallback? onReady;

  @override
  State<ReadingActivityHeatmap> createState() => _ReadingActivityHeatmapState();
}

class _ReadingActivityHeatmapState extends State<ReadingActivityHeatmap> with AutomaticKeepAliveClientMixin {
  final _scroll = ScrollController();

  // A range change usually affects just a few days. Keep the other focus,
  // tooltip and ink subtrees mounted without rebuilding them.
  final _cells = <DateTime, ({Record appearance, Widget cell})>{};
  bool _positionPending = true;
  double? _lastStride;

  // Keep the year grid and its horizontal position when scrolling down the timeline.
  @override
  bool get wantKeepAlive => true;

  @override
  void didUpdateWidget(ReadingActivityHeatmap oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.year != widget.year || oldWidget.timezone != widget.timezone) {
      _cells.clear();
    }

    if (oldWidget.year != widget.year ||
        oldWidget.timezone != widget.timezone ||
        oldWidget.selectedRange?.end != widget.selectedRange?.end) {
      _positionPending = true;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Color _color(ColorScheme colors, int level) => level == 0
      ? colors.surfaceContainerHighest
      : Color.lerp(colors.surface, colors.primary, <double>[0, .25, .45, .7, 1][level])!;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final colors = Theme.of(context).colorScheme;
    final texts = Theme.of(context).textTheme;
    final range = GoalCalendar.calendarPeriod(GoalPeriod.yearly, DateTime.utc(widget.year, 1, 2), widget.timezone);
    final first = range.start;

    final activity =
        widget.calendar ??
        readingActivityCalendar(
          widget.activities,
          range: range,
          timezone: widget.timezone,
          now: widget.now,
        );

    final firstLocal = GoalCalendar.local(first, widget.timezone);
    final gridStart = GoalCalendar.dayOffset(first, 1 - firstLocal.weekday, widget.timezone);
    final dayCount = DateTime.utc(widget.year + 1).difference(DateTime.utc(widget.year)).inDays;
    final columns = ((firstLocal.weekday - 1 + dayCount) / 7).ceil();
    final currentYear = GoalCalendar.local(widget.now, widget.timezone).year;

    final years =
        widget.availableYears ??
        (<int>{
          currentYear,
          widget.year,
          for (final a in widget.activities) GoalCalendar.local(a.startTime, widget.timezone).year,
        }.where((year) => year <= currentYear).toList()..sort((left, right) => right.compareTo(left)));

    return Container(
      key: const Key('reading-activity-heatmap'),
      padding: const EdgeInsets.all(Spacing.lg),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: Spacing.md,
              runSpacing: Spacing.sm,
              children: [
                Semantics(container: true, header: true, child: Text('Reading activity', style: texts.titleLarge)),
                SizedBox(
                  width: MediaQuery.textScalerOf(context).scale(80).clamp(112, 200).toDouble(),
                  child: Semantics(
                    container: true,
                    child: DropdownButtonFormField<int>(
                      key: ValueKey('activity-year-${widget.year}'),
                      initialValue: widget.year,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Year', isDense: true),
                      items: [for (final year in years) DropdownMenuItem(value: year, child: Text('$year'))],
                      onChanged: (year) {
                        if (year != null) {
                          widget.onYearChanged(year);
                        }
                      },
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: Spacing.lg),
            LayoutBuilder(
              builder: (context, constraints) {
                final (:labelWidth, :cell, :stride) = ReadingActivityHeatmap.gridSize(
                  context,
                  constraints.maxWidth,
                  columns,
                );
                const gap = ReadingActivityHeatmap.gap;

                if (_lastStride != stride) {
                  _lastStride = stride;
                  _positionPending = true;
                }

                if (_positionPending) {
                  _positionPending = false;

                  WidgetsBinding.instance.addPostFrameCallback((_) => _showWeek(firstLocal.weekday, stride));
                }

                final headingHeight = MediaQuery.textScalerOf(context).scale(20);
                final dayFormat = DateFormat.yMMMd();

                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: labelWidth,
                      child: Column(
                        children: [
                          SizedBox(height: headingHeight),
                          for (var day = 0; day < 7; day++)
                            SizedBox(
                              height: stride,
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: day.isEven
                                    ? Text(['M', '', 'W', '', 'F', '', 'S'][day], style: texts.labelSmall)
                                    : null,
                              ),
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Scrollbar(
                        controller: _scroll,
                        child: SingleChildScrollView(
                          controller: _scroll,
                          scrollDirection: Axis.horizontal,
                          child: SizedBox(
                            width: math.max(constraints.maxWidth - labelWidth, columns * stride),
                            child: Column(
                              children: [
                                SizedBox(
                                  height: headingHeight,
                                  child: Row(
                                    children: [
                                      for (var week = 0; week < columns; week++)
                                        SizedBox(
                                          width: stride,
                                          child: OverflowBox(
                                            alignment: AlignmentDirectional.centerStart,
                                            maxWidth: 64,
                                            child: _monthLabel(week, gridStart, texts),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                _HeatmapWeeks(
                                  height: stride * 7,
                                  onReady: widget.onReady,
                                  weeks: [
                                    for (var week = 0; week < columns; week++)
                                      Column(
                                        children: [
                                          for (var weekday = 0; weekday < 7; weekday++)
                                            Padding(
                                              padding: const EdgeInsets.only(right: gap, bottom: gap),
                                              child: _day(
                                                context,
                                                GoalCalendar.dayOffset(gridStart, week * 7 + weekday, widget.timezone),
                                                range,
                                                activity,
                                                dayFormat,
                                                cell,
                                              ),
                                            ),
                                        ],
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: Spacing.md),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: Spacing.sm,
              spacing: Spacing.md,
              children: [
                Tooltip(
                  message: 'Dates use ${widget.timezone.replaceAll('_', ' ')}',
                  excludeFromSemantics: true,
                  child: Text(
                    '${activity.length} active ${activity.length == 1 ? 'day' : 'days'}',
                    style: texts.bodySmall,
                  ),
                ),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  runSpacing: Spacing.xs,
                  children: [
                    Text('Less', style: texts.labelSmall),
                    const SizedBox(width: Spacing.sm),
                    for (var level = 0; level < 5; level++)
                      Padding(
                        padding: const EdgeInsets.only(right: 3),
                        child: Container(
                          width: 11,
                          height: 11,
                          decoration: BoxDecoration(
                            color: _color(colors, level),
                            borderRadius: BorderRadius.circular(2),
                            border: Border.all(color: colors.outlineVariant),
                          ),
                        ),
                      ),
                    const SizedBox(width: Spacing.xs),
                    Text('More', style: texts.labelSmall),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showWeek(int firstWeekday, double stride) {
    if (!mounted || !_scroll.hasClients) {
      return;
    }

    final end = widget.selectedRange?.end;
    final target = end == null ? widget.now : GoalCalendar.dayOffset(end, -1, widget.timezone);
    final local = GoalCalendar.local(target, widget.timezone);
    final visibleDay = widget.year == local.year
        ? DateTime.utc(local.year, local.month, local.day)
        : DateTime.utc(widget.year, 12, 31);
    final week = (visibleDay.difference(DateTime.utc(widget.year)).inDays + firstWeekday - 1) ~/ 7;
    final position = _scroll.position;
    final right = (week + 1) * stride;

    if (end != null && right - stride >= position.pixels && right <= position.pixels + position.viewportDimension) {
      return;
    }

    _scroll.jumpTo((right - position.viewportDimension).clamp(0, position.maxScrollExtent));
  }

  Widget? _monthLabel(int week, DateTime start, TextTheme texts) {
    final date = GoalCalendar.local(GoalCalendar.dayOffset(start, week * 7, widget.timezone), widget.timezone);

    if (date.year != widget.year || (date.day > 7 && week != 0)) {
      return null;
    }

    return Text(DateFormat.MMM().format(date), style: texts.labelSmall);
  }

  Widget _day(
    BuildContext context,
    DateTime day,
    GoalRange range,
    Map<DateTime, ReadingActivityDay> activity,
    DateFormat dayFormat,
    double size,
  ) {
    final colors = Theme.of(context).colorScheme;
    final inRange = range.contains(day);
    final selected = widget.selectedRange?.contains(day) ?? false;
    final future = day.isAfter(widget.now);
    final value = activity[day];
    final seconds = value?.seconds ?? 0;

    final duration = switch (seconds == 0) {
      true => switch (value?.hasActivity == true) {
        true => 'Reading logged',
        false => 'No reading',
      },
      false when seconds < 60 => '$seconds sec',
      false => '${seconds ~/ 60} min',
    };

    final label = '${dayFormat.format(GoalCalendar.local(day, widget.timezone))}: ${future ? 'Future date' : duration}';

    final appearance = (size, colors, label, value?.level, selected, future);
    final previous = _cells[day];

    if (previous != null && previous.appearance == appearance) {
      return previous.cell;
    }

    final cell = SizedBox(
      width: size,
      height: size,
      child: inRange
          ? Tooltip(
              message: label,
              excludeFromSemantics: true,
              child: Semantics(
                label: label,
                excludeSemantics: true,
                onTap: future ? null : () => widget.onDaySelected(day),
                button: !future,
                selected: selected,
                // Paint inside the scrollable, so offscreen cells cannot cover
                // the fixed weekday labels. Each cell also owns its focus/ripple.
                child: Material(
                  animationDuration: Duration.zero,
                  color: future ? colors.surface : _color(colors, value?.level ?? 0),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(2),
                    side: BorderSide(
                      color: selected ? colors.primary : colors.outlineVariant,
                      width: selected ? 2 : .5,
                    ),
                  ),
                  child: InkWell(
                    onTap: future ? null : () => widget.onDaySelected(day),
                    borderRadius: BorderRadius.circular(2),
                    child: selected && value != null
                        ? Container(
                            margin: const EdgeInsets.all(2),
                            decoration: BoxDecoration(border: Border.all(color: colors.surface)),
                          )
                        : const SizedBox.expand(),
                  ),
                ),
              ),
            )
          : null,
    );
    _cells[day] = (appearance: appearance, cell: cell);
    return cell;
  }
}

/// Mount the year's interactive cells in batches while reserving the final
/// grid size. A range change reuses the mounted cells immediately.
class _HeatmapWeeks extends StatefulWidget {
  const _HeatmapWeeks({required this.height, required this.weeks, required this.onReady});

  final double height;
  final List<Widget> weeks;
  final VoidCallback? onReady;

  @override
  State<_HeatmapWeeks> createState() => _HeatmapWeeksState();
}

class _HeatmapWeeksState extends State<_HeatmapWeeks> {
  static const _batch = 6;
  int _count = 0;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    _mountNextBatch();
  }

  @override
  void didUpdateWidget(_HeatmapWeeks oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_count >= oldWidget.weeks.length) {
      // An already visible year can gain one week when switching years.
      _count = widget.weeks.length;
      return;
    }

    _mountNextBatch();
  }

  void _mountNextBatch() {
    if (_scheduled || _count >= widget.weeks.length) return;
    _scheduled = true;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      setState(() => _count = math.min(_count + _batch, widget.weeks.length));

      if (_count == widget.weeks.length) {
        widget.onReady?.call();
      } else {
        _mountNextBatch();
      }
    });
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: widget.height,
    width: double.infinity,
    child: Row(children: widget.weeks.take(_count).toList()),
  );
}
