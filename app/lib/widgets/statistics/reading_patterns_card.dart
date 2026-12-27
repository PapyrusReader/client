import 'package:flutter/material.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/providers/reading_patterns.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/widgets/statistics/stat_card.dart';

class ReadingPatternsCard extends StatefulWidget {
  const ReadingPatternsCard({super.key, required this.patterns});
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
    final max = values.whereType<int>().fold(0, (peak, value) => value > peak ? value : peak);

    return StatSectionCard(
      title: 'Reading patterns',
      subtitle: _byTime
          ? 'Total time from the reader and timer'
          : 'Average time per weekday, including days without reading',
      action: Wrap(
        spacing: Spacing.xs,
        alignment: WrapAlignment.end,
        children: [
          for (final time in [false, true])
            ChoiceChip(
              label: Text(time ? 'Time of day' : 'Weekday'),
              selected: _byTime == time,
              showCheckmark: false,
              onSelected: (_) => setState(() => _byTime = time),
            ),
        ],
      ),
      child: max == 0
          ? EmptyState.compact(
              icon: Icons.schedule,
              title: _byTime ? 'No timed sessions in this range' : 'No reading patterns yet',
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < MediaQuery.textScalerOf(context).scale(480);
                final bars = [
                  for (final (index, seconds) in values.indexed)
                    _bar(
                      context,
                      _byTime ? '${_hour(index)}–${_hour(index + 1)}' : _days[index],
                      seconds,
                      max,
                      compact,
                    ),
                ];

                return compact
                    ? Column(spacing: Spacing.sm, children: bars)
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [for (final bar in bars) Expanded(child: bar)],
                      );
              },
            ),
    );
  }

  Widget _bar(BuildContext context, String label, int? seconds, int max, bool compact) {
    final colors = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.labelMedium;
    final value = Text(seconds == null ? '—' : statisticsTime(seconds), style: style, textAlign: TextAlign.end);
    final share = (seconds ?? 0) / max;

    if (compact) {
      return Row(
        children: [
          SizedBox(
            width: MediaQuery.textScalerOf(context).scale(56),
            child: Text(label, style: style),
          ),
          Expanded(flex: 2, child: AppLinearProgressIndicator(value: share, minHeight: 5)),
          const SizedBox(width: Spacing.sm),
          Expanded(
            child: Align(alignment: AlignmentDirectional.centerEnd, child: value),
          ),
        ],
      );
    }

    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        value,
        const SizedBox(height: Spacing.sm),
        Container(
          width: 24,
          height: 88 * share,
          decoration: BoxDecoration(
            color: seconds == max ? colors.primary : colors.primary.withValues(alpha: .64),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(AppRadius.sm)),
          ),
        ),
        const SizedBox(height: Spacing.sm),
        Text(label, style: style),
      ],
    );
  }
}
