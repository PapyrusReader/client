import 'package:flutter/material.dart';
import 'package:papyrus/providers/reading_patterns.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/statistics/reading_charts.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/widgets/statistics/stat_card.dart';

class ReadingPatternsCard extends StatefulWidget {
  const ReadingPatternsCard({super.key, required this.patterns, required this.isDesktop});
  final bool isDesktop;
  final ReadingPatterns patterns;

  @override
  State<ReadingPatternsCard> createState() => _ReadingPatternsCardState();
}

class _ReadingPatternsCardState extends State<ReadingPatternsCard> {
  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  bool _byTime = false;

  String _hour(int index) => (index * ReadingPatterns.hoursPerBand).toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final values = _byTime ? widget.patterns.timeOfDay : widget.patterns.weekdays;
    final hasData = values.any((seconds) => seconds != null && seconds > 0);

    return StatSectionCard(
      title: 'Reading patterns',
      titleTrailing: Tooltip(
        message: _byTime
            ? 'Total reading time in each ${ReadingPatterns.hoursPerBand}-hour block'
            : 'Average reading time per day',
        preferBelow: true,
        triggerMode: TooltipTriggerMode.manual,
        child: Builder(
          builder: (context) => IconButton(
            icon: const Icon(Icons.help_outline),
            iconSize: IconSizes.small,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            onPressed: () => context.findAncestorStateOfType<TooltipState>()?.ensureTooltipVisible(),
          ),
        ),
      ),
      action: Wrap(
        spacing: Spacing.xs,
        alignment: WrapAlignment.end,
        children: [
          for (final time in [false, true])
            ChoiceChip(
              label: Text(time ? 'Time of day' : 'Weekly'),
              selected: _byTime == time,
              showCheckmark: false,
              onSelected: (_) => setState(() => _byTime = time),
            ),
        ],
      ),
      child: !hasData
          ? EmptyState.compact(
              icon: Icons.schedule,
              title: _byTime ? 'No timed sessions in this range' : 'No reading patterns yet',
            )
          : ReadingBarChart(
              isDesktop: widget.isDesktop,
              rangeKey: values,
              bars: [
                for (final (index, seconds) in values.indexed) _bar(index, seconds),
              ],
            ),
    );
  }

  ReadingBar _bar(int index, int? seconds) {
    final label = _byTime ? '${_hour(index)}–${_hour(index + 1)}' : _days[index];
    final duration = seconds == null ? 'No data' : chartDuration(seconds);

    return ReadingBar(label: label, value: (seconds ?? 0) / 60, tooltip: '$label\n$duration');
  }
}
