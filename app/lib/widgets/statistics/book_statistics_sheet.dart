import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/providers/statistics_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:papyrus/widgets/statistics/reading_charts.dart';
import 'package:papyrus/widgets/statistics/stat_detail_row.dart';

class BookStatisticsSheet extends StatefulWidget {
  const BookStatisticsSheet({super.key, required this.book, required this.statistics});
  final BookStatistics book;
  final StatisticsProvider statistics;

  @override
  State<BookStatisticsSheet> createState() => _BookStatisticsSheetState();
}

class _BookStatisticsSheetState extends State<BookStatisticsSheet> {
  late bool _allTime = widget.statistics.selectedPeriod == StatsPeriod.allTime;
  BookStatistics? _lifetime;
  bool _loading = false;

  Future<void> _showLifetime() async {
    setState(() => _allTime = true);
    if (_loading || _lifetime != null) return;

    _loading = true;
    try {
      _lifetime = await widget.statistics.allTimeBook(widget.book);
    } catch (_) {
      if (mounted && _allTime) {
        _allTime = false;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Unable to load book history.')));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool _pages = false;

  @override
  Widget build(BuildContext context) {
    final row = _allTime ? _lifetime ?? widget.book : widget.book;
    final totals = row.totals;
    final sessions = row.sessions.length;
    final showPeriods = widget.statistics.selectedPeriod != StatsPeriod.allTime;
    final date = DateFormat.yMMMd();
    String day(DateTime? value) => value == null ? '—' : date.format(value);
    final end = totals.range.end.subtract(const Duration(microseconds: 1)).toLocal();

    final reading = {
      'Reading time': row.timeLabel,
      'Pages read': row.pagesLabel,
      'Sessions': '$sessions',
      'Average session': sessions == 0 ? '—' : statisticsTime((totals.seconds / sessions).round()),
    };

    final history = {
      'First read': day(row.firstRead),
      'Last read': day(row.lastRead),
      'Days read': '${totals.days}',
      'Reading speed': row.readingSpeedLabel,
    };

    return AppBottomSheet(
      title: row.title,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showPeriods || totals.activities.isNotEmpty) ...[
            _periodControls(context, row, showPeriods),
            if (_loading && _allTime) const AppLinearProgressIndicator(semanticsLabel: 'Loading book history'),
            const SizedBox(height: Spacing.sm),
          ],
          Text(
            '${day(totals.range.start.toLocal())} – ${day(end)}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: Spacing.md),
          _details(context, reading, history),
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
                activities: widget.statistics.bookChart(row, allTime: _allTime && !_loading),
                metric: _pages ? ReadingActivityMetric.pages : ReadingActivityMetric.time,
              )
            else
              Text(_pages ? 'No pages recorded in this range' : 'No reading time in this range'),
          ],
        ],
      ),
    );
  }

  Widget _periodControls(BuildContext context, BookStatistics row, bool showPeriods) {
    final label = Theme.of(context).textTheme.labelLarge!;
    final fontSize = MediaQuery.textScalerOf(context).scale(label.fontSize!);
    void viewActivity() => Navigator.pop(context, row);

    return LayoutBuilder(
      builder: (context, constraints) => Row(
        mainAxisAlignment: MainAxisAlignment.end,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showPeriods)
            Expanded(
              child: Wrap(
                spacing: Spacing.sm,
                runSpacing: Spacing.xs,
                children: [
                  ChoiceChip(
                    labelPadding: const EdgeInsets.symmetric(horizontal: Spacing.xs),
                    label: const Text('Selected period'),
                    selected: !_allTime,
                    onSelected: (_) => setState(() => _allTime = false),
                  ),
                  ChoiceChip(
                    labelPadding: const EdgeInsets.symmetric(horizontal: Spacing.xs),
                    label: const Text('All time'),
                    selected: _allTime,
                    onSelected: (_) => _showLifetime(),
                  ),
                ],
              ),
            ),
          if ((!_loading || !_allTime) && row.totals.activities.isNotEmpty) ...[
            if (showPeriods && constraints.maxWidth < 24 * fontSize)
              IconButton(
                tooltip: 'View activity',
                color: Theme.of(context).colorScheme.primary,
                onPressed: viewActivity,
                icon: const Icon(Icons.history),
              )
            else ...[
              if (showPeriods) const SizedBox(width: Spacing.sm),
              TextButton(
                onPressed: viewActivity,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: Spacing.xs),
                  textStyle: label,
                ),
                child: const Text('View activity'),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _details(BuildContext context, Map<String, String> reading, Map<String, String> history) {
    final theme = Theme.of(context);
    final fontSize = MediaQuery.textScalerOf(context).scale(theme.textTheme.titleSmall!.fontSize!);

    return LayoutBuilder(
      builder: (context, constraints) {
        final halfWidth = (constraints.maxWidth - Spacing.xl) / 2;
        final columnWidth = halfWidth >= 18 * fontSize ? halfWidth : constraints.maxWidth;

        return Wrap(
          spacing: Spacing.xl,
          children: [
            for (final group in [reading, history])
              SizedBox(
                width: columnWidth,
                child: Column(
                  children: [
                    for (final entry in group.entries)
                      StatDetailRow(
                        label: Text(entry.key),
                        value: Text(entry.value, textAlign: TextAlign.end, style: theme.textTheme.titleSmall),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}
