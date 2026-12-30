import 'package:flutter/material.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_date_picker.dart';
import 'package:papyrus/widgets/statistics/statistics_date_range_button.dart';

GoalRange? goalDateRange(DateTimeRange? dates, String timezone) => dates == null
    ? null
    : GoalRange(
        GoalCalendar.dayOffset(GoalCalendar.deadline(dates.start, timezone), -1, timezone),
        GoalCalendar.deadline(dates.end, timezone),
      );

class GoalTypeFilter extends StatelessWidget {
  const GoalTypeFilter({super.key, required this.selected, required this.onChanged});

  final GoalType? selected;
  final ValueChanged<GoalType?> onChanged;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: (MediaQuery.sizeOf(context).width - Spacing.xl * 2).clamp(120, 220).toDouble(),
    child: DropdownButtonFormField<GoalType>(
      initialValue: selected,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Goal type'),
      items: [
        const DropdownMenuItem(child: Text('All types')),
        for (final type in GoalType.values) DropdownMenuItem(value: type, child: Text(type.label)),
      ],
      onChanged: onChanged,
    ),
  );
}

class GoalDateFilter extends StatelessWidget {
  const GoalDateFilter({super.key, required this.dates, required this.onChanged});

  final DateTimeRange? dates;
  final ValueChanged<DateTimeRange?> onChanged;

  @override
  Widget build(BuildContext context) => StatisticsDateRangeButton(
    dates: dates,
    onClear: () => onChanged(null),
    onPressed: () async {
      final picked = await showAppDateRangePicker(
        context: context,
        firstDate: DateTime(1900),
        lastDate: DateTime.now(),
        initialDateRange: dates,
      );

      if (picked != null && context.mounted) {
        onChanged(picked);
      }
    },
  );
}
