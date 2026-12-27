import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/providers/statistics_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:papyrus/widgets/statistics/reading_charts.dart';

class BookStatisticsSheet extends StatefulWidget {
  const BookStatisticsSheet({super.key, required this.book, required this.statistics});
  final BookStatistics book;
  final StatisticsProvider statistics;

  @override
  State<BookStatisticsSheet> createState() => _BookStatisticsSheetState();
}

class _BookStatisticsSheetState extends State<BookStatisticsSheet> {
  late bool _allTime = widget.statistics.selectedPeriod == StatsPeriod.allTime;
  late final _lifetime = widget.statistics.allTimeBook(widget.book);
  bool _pages = false;

  @override
  Widget build(BuildContext context) {
    final row = _allTime ? _lifetime : widget.book;
    final totals = row.totals;
    final sessions = row.sessions.length;
    final progress = row.book?.displayProgress;
    final date = DateFormat.yMMMd();
    String day(DateTime? value) => value == null ? '—' : date.format(value);
    final end = totals.range.end.subtract(const Duration(microseconds: 1)).toLocal();

    final details = {
      'Reading time': row.timeLabel,
      'Pages read': row.pagesLabel,
      'Sessions': '$sessions',
      'Average session': sessions == 0 ? '—' : statisticsTime((totals.seconds / sessions).round()),
      'First read': day(row.firstRead),
      'Last read': day(row.lastRead),
      'Days read': '${totals.days}',
      if (progress != null) 'Current progress': '${(progress * 100).round()}%',
    };

    return AppBottomSheet(
      title: row.title,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.statistics.selectedPeriod != StatsPeriod.allTime)
            Wrap(
              spacing: Spacing.sm,
              children: [
                ChoiceChip(
                  label: const Text('Selected period'),
                  selected: !_allTime,
                  onSelected: (_) => setState(() => _allTime = false),
                ),
                ChoiceChip(
                  label: const Text('All time'),
                  selected: _allTime,
                  onSelected: (_) => setState(() => _allTime = true),
                ),
              ],
            ),
          const SizedBox(height: Spacing.sm),
          Text('${day(totals.range.start.toLocal())} – ${day(end)}', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: Spacing.md),
          for (final entry in details.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
              child: Row(
                children: [
                  Expanded(child: Text(entry.key)),
                  Expanded(
                    child: Text(entry.value, textAlign: TextAlign.end, style: Theme.of(context).textTheme.titleSmall),
                  ),
                ],
              ),
            ),
          if (totals.pages > 0 || totals.seconds > 0) ...[
            const SizedBox(height: Spacing.sm),
            Wrap(
              spacing: Spacing.sm,
              children: [
                for (final pages in [false, true])
                  ChoiceChip(
                    label: Text(pages ? 'Pages' : 'Time'),
                    selected: pages == _pages,
                    onSelected: (_) => setState(() => _pages = pages),
                  ),
              ],
            ),
            const SizedBox(height: Spacing.md),
            if (_pages ? totals.pages > 0 : totals.seconds > 0)
              ReadingActivityBarChart(
                activities: widget.statistics.bookChart(row, allTime: _allTime),
                metric: _pages ? ReadingActivityMetric.pages : ReadingActivityMetric.time,
              )
            else
              Text(_pages ? 'No pages recorded in this range' : 'No reading time in this range'),
          ],
          const SizedBox(height: Spacing.md),
          if (totals.activities.isNotEmpty)
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(context, row),
              icon: const Icon(Icons.history),
              label: const Text('View activity'),
            ),
        ],
      ),
    );
  }
}
