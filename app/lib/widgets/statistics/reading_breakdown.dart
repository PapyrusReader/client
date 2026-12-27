import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/providers/statistics_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/widgets/statistics/book_statistics_list.dart';
import 'package:papyrus/widgets/statistics/stat_card.dart';
import 'package:provider/provider.dart';

String _bookCount(int count) => '$count ${count == 1 ? 'book' : 'books'}';

class LibraryStatusCard extends StatelessWidget {
  const LibraryStatusCard({super.key, required this.statistics});
  final StatisticsProvider statistics;

  @override
  Widget build(BuildContext context) {
    final counts = statistics.libraryStatuses;
    final total = counts.values.fold(0, (sum, count) => sum + count);

    return StatSectionCard(
      title: 'Books by status',
      subtitle: 'Your library today (${_bookCount(total)})',
      child: Column(
        children: [
          for (final entry in counts.entries)
            _Bar(
              label: entry.key.label,
              amount: _bookCount(entry.value),
              share: total == 0 ? 0 : entry.value / total,
              onTap: entry.value == 0
                  ? null
                  : () {
                      // Detach any saved view before applying the status filter.
                      final library = context.read<LibraryProvider>();

                      if (library.activeViewName != null) {
                        library.resetQuickFilters();
                      }

                      library
                        ..clearFilters()
                        ..clearSearch()
                        ..setStatusFilters({entry.key});
                      context.push('/library/books');
                    },
            ),
        ],
      ),
    );
  }
}

class ReadingBreakdown extends StatefulWidget {
  const ReadingBreakdown({super.key, required this.statistics, this.onSelected});
  final StatisticsProvider statistics;
  final ValueChanged<BookStatistics>? onSelected;

  @override
  State<ReadingBreakdown> createState() => _ReadingBreakdownState();
}

class _ReadingBreakdownState extends State<ReadingBreakdown> {
  BreakdownMetric _metric = BreakdownMetric.books;
  bool _expanded = false;
  ReadingCategory _category = ReadingCategory.genre;

  Future<void> _showBooks(ReadingGroup group) async {
    final row = await showReadingBooks(context, _label(group), group.books);

    if (mounted && row != null) {
      widget.onSelected?.call(row);
    }
  }

  bool _withoutGenre(ReadingGroup group) =>
      _category == ReadingCategory.genre && group.books.every((row) => row.book?.genre == null);

  String _label(ReadingGroup group) => _withoutGenre(group) ? 'No genre' : group.label;

  @override
  Widget build(BuildContext context) {
    final groups = widget.statistics.readingGroups(_category);
    final missingGenres = groups.length == 1 && _withoutGenre(groups.single);

    return StatSectionCard(
      title: 'Reading by ${_category.label.toLowerCase()}',
      action: PopupMenuButton<ReadingCategory>(
        tooltip: 'Group reading by',
        initialValue: _category,
        icon: const Icon(Icons.tune),
        onSelected: (category) => setState(() {
          _category = category;
          _expanded = false;
        }),
        itemBuilder: (_) => [
          for (final category in ReadingCategory.values) PopupMenuItem(value: category, child: Text(category.label)),
        ],
      ),
      child: missingGenres
          ? TextButton.icon(
              onPressed: () => _showBooks(groups.single),
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.chevron_right),
              label: Text('${_bookCount(groups.single.books.length)} without a genre'),
            )
          : _distribution(context, groups),
    );
  }

  Widget _distribution(BuildContext context, List<ReadingGroup> groups) {
    final totals = {for (final group in groups) group: group.value(_metric)};
    final total = widget.statistics.bookStats.fold(0.0, (sum, row) => sum + _metric.value(row));
    groups.sort((left, right) => totals[right]!.compareTo(totals[left]!));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: Spacing.xs,
          children: [
            for (final metric in BreakdownMetric.values)
              ChoiceChip(
                label: Text(metric.label),
                showCheckmark: false,
                selected: metric == _metric,
                onSelected: (_) => setState(() => _metric = metric),
              ),
          ],
        ),
        if (groups.fold(0, (sum, group) => sum + group.books.length) > widget.statistics.booksRead)
          Text('Books can appear in more than one group.', style: Theme.of(context).textTheme.bodySmall),
        if (total == 0)
          const EmptyState.compact(icon: Icons.category_outlined, title: 'No data in this range')
        else
          for (final group in groups.take(_expanded ? groups.length : 5))
            _Bar(
              label: _label(group),
              amount: _metric == BreakdownMetric.books
                  ? _bookCount(group.books.length)
                  : _metric.format(totals[group]!),
              share: totals[group]! / total,
              onTap: () => _showBooks(group),
            ),
        if (groups.length > 5 && total > 0)
          TextButton(
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(_expanded ? 'Show less' : 'Show all (${groups.length})'),
          ),
      ],
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.label, required this.amount, required this.share, required this.onTap});

  final String label;
  final String amount;
  final double share;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final theme = Theme.of(context).textTheme;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(label, style: theme.bodyMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                ),
                const SizedBox(width: Spacing.sm),
                Expanded(
                  child: Text(amount, textAlign: TextAlign.end, style: theme.titleSmall),
                ),
                SizedBox(
                  width: MediaQuery.textScalerOf(context).scale(56),
                  child: Text('${(share * 100).round()}%', textAlign: TextAlign.end, style: theme.bodySmall),
                ),
              ],
            ),
            const SizedBox(height: Spacing.xs),
            AppLinearProgressIndicator(
              value: share.clamp(0, 1),
              minHeight: 4,
              color: colors.primary,
              backgroundColor: colors.surfaceContainerHighest,
            ),
          ],
        ),
      ),
    );
  }
}
