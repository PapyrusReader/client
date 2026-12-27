import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/widgets/statistics/book_statistics_sheet.dart';
import 'package:papyrus/providers/statistics_provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/goals/goal_controls.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/app_date_picker.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/widgets/statistics/reading_charts.dart';
import 'package:papyrus/widgets/statistics/stat_card.dart';
import 'package:papyrus/widgets/statistics/statistics_activity_tab.dart';
import 'package:papyrus/widgets/statistics/book_statistics_list.dart';
import 'package:papyrus/widgets/statistics/reading_breakdown.dart';
import 'package:papyrus/widgets/statistics/reading_patterns_card.dart';
import 'package:provider/provider.dart';

class StatisticsPage extends StatefulWidget {
  const StatisticsPage({super.key, this.now});

  final DateTime Function()? now;

  @override
  State<StatisticsPage> createState() => _StatisticsPageState();
}

class _StatisticsPageState extends State<StatisticsPage> {
  late final _provider = StatisticsProvider(now: widget.now);
  bool _showPages = false;
  StatsPeriod? _periodBeforeCustom;
  ActivitySelection? _selection;

  void _openActivity(BuildContext context, DateTime start, DateTime end, {String? bookId}) {
    final last = end.subtract(const Duration(microseconds: 1)).toLocal();
    final dates = DateTimeRange(start: DateUtils.dateOnly(start.toLocal()), end: DateUtils.dateOnly(last));
    setState(() => _selection = ActivitySelection(dates, bookId));
    DefaultTabController.of(context).animateTo(1);
  }

  Future<void> _openBook(BuildContext context, BookStatistics book) async {
    final row = await showModalBottomSheet<BookStatistics>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 640),
      sheetAnimationStyle: AppMotion.animationStyle(context),
      builder: (_) => BookStatisticsSheet(book: book, statistics: _provider),
    );

    if (context.mounted && row != null) {
      _openActivity(context, row.totals.range.start, row.totals.range.end, bookId: row.id);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _provider.attach(context.watch<DataStore>());
  }

  @override
  void dispose() {
    _provider.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final centered = context.select<PreferencesProvider, bool>((preferences) => preferences.pageAlignment == 'center');
    final padding = libraryPageHorizontalPadding(context);
    final hasSidebar = MediaQuery.sizeOf(context).width >= Breakpoints.desktopSmall;

    return DefaultTabController(
      length: 2,
      animationDuration: AppMotion.duration(context, kTabScrollDuration),
      child: Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final maxWidth = 1120 + 2 * padding;
              final inset = centered && constraints.maxWidth > maxWidth ? (constraints.maxWidth - maxWidth) / 2 : 0.0;
              const tabs = TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                indicatorSize: TabBarIndicatorSize.label,
                tabs: [
                  Tab(text: 'Overview'),
                  Tab(text: 'Activity'),
                ],
              );

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (hasSidebar)
                    SizedBox(
                      height: ComponentSizes.appBarHeight + BorderWidths.thin,
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: inset + padding),
                        child: const Align(alignment: Alignment.bottomCenter, child: tabs),
                      ),
                    )
                  else
                    Padding(padding: EdgeInsets.fromLTRB(padding, padding, padding, 0), child: tabs),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: inset),
                      child: TabBarView(
                        children: [
                          _statisticsOverview(padding),
                          StatisticsActivityTab(now: widget.now, selection: _selection),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _statisticsOverview(double padding) => ListenableBuilder(
    listenable: _provider,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= Breakpoints.desktopSmall;

        return RefreshIndicator(
          onRefresh: _provider.refresh,
          child: SingleChildScrollView(
            key: const PageStorageKey('statistics-overview-scroll'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.all(padding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _periodControls(context),
                const SizedBox(height: Spacing.lg),
                if (_provider.isLoading) const AppLinearProgressIndicator(),
                if (_provider.error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: Spacing.md),
                    child: Text(
                      _provider.error!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ),
                _overview(context),
                const SizedBox(height: Spacing.xl),
                _cards(wide),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget _periodControls(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxWidth < Breakpoints.tablet;
      final controls = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final period in StatsPeriod.values.where((period) => period != StatsPeriod.custom))
            Semantics(
              selected: _provider.selectedPeriod == period,
              child: TextButton(
                key: ValueKey('statistics-period-${period.name}'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  padding: EdgeInsets.symmetric(horizontal: compact ? Spacing.sm : Spacing.md),
                  textStyle: Theme.of(context).textTheme.labelLarge,
                  foregroundColor: _provider.selectedPeriod == period
                      ? Theme.of(context).colorScheme.onPrimaryContainer
                      : Theme.of(context).colorScheme.primary,
                  backgroundColor: _provider.selectedPeriod == period
                      ? Theme.of(context).colorScheme.primaryContainer
                      : Colors.transparent,
                ),
                onPressed: () => _provider.setPeriod(period),
                child: Text(_periodLabel(period)),
              ),
            ),
        ],
      );

      final presets = SingleChildScrollView(scrollDirection: Axis.horizontal, child: controls);
      return Row(
        children: [
          Expanded(child: presets),
          const SizedBox(width: Spacing.sm),
          if (_provider.hasCustomRange)
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth - kMinInteractiveDimension - Spacing.sm),
              child: _selectedRange(context, compact: compact),
            )
          else if (compact)
            IconButton.outlined(
              onPressed: _pickDates,
              tooltip: 'Custom range',
              icon: const Icon(Icons.date_range_outlined),
            )
          else
            GoalControls(
              child: OutlinedButton.icon(
                onPressed: _pickDates,
                icon: const Icon(Icons.date_range_outlined),
                label: const Text('Custom range'),
              ),
            ),
        ],
      );
    },
  );

  Widget _selectedRange(BuildContext context, {required bool compact}) {
    final label = formatDateRangeLabel(_provider.customStartDate!, _provider.customEndDate!);
    final theme = Theme.of(context);
    final vertical = compact ? 0.0 : Spacing.buttonPaddingVertical;

    return Stack(
      children: [
        Semantics(
          selected: true,
          child: GoalControls(
            child: OutlinedButton.icon(
              onPressed: _pickDates,
              style: OutlinedButton.styleFrom(
                minimumSize: compact ? const Size(0, kMinInteractiveDimension) : null,
                textStyle: compact ? theme.textTheme.labelLarge : null,
                padding: EdgeInsetsDirectional.fromSTEB(
                  compact ? Spacing.md : Spacing.buttonPaddingHorizontal,
                  vertical,
                  kMinInteractiveDimension,
                  vertical,
                ),
              ),
              icon: const Icon(Icons.date_range_outlined),
              label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
        ),
        PositionedDirectional(
          top: 0,
          bottom: 0,
          end: 0,
          width: kMinInteractiveDimension,
          child: IconButton(
            tooltip: 'Clear dates',
            onPressed: () => _provider.setPeriod(_periodBeforeCustom ?? StatsPeriod.week),
            icon: const Icon(Icons.close),
            iconSize: IconSizes.small,
            color: theme.colorScheme.primary,
          ),
        ),
      ],
    );
  }

  Widget _overview(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final previous = _provider.previous;

    return LayoutBuilder(
      builder: (context, constraints) {
        final minimumWidth = MediaQuery.textScalerOf(context).scale(140);
        final columns = (constraints.maxWidth / minimumWidth).floor().clamp(1, 4);
        final width = (constraints.maxWidth - Spacing.md * (columns - 1)) / columns;

        return Wrap(
          spacing: Spacing.md,
          runSpacing: Spacing.lg,
          children: [
            for (final metric in [
              (_provider.totalReadingLabel, 'Reading time', _provider.totalReadingSeconds, previous?.seconds),
              (
                '${_provider.hasEstimatedPages ? '≈' : ''}${_provider.pagesRead}',
                'Pages read',
                _provider.pagesRead,
                previous?.pages,
              ),
              ('${_provider.totalBooks}', 'Books completed', _provider.totalBooks, previous?.completed),
              ('${_provider.daysRead}', 'Days read', _provider.daysRead, previous?.days),
            ])
              SizedBox(
                width: width,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      metric.$1,
                      style: textTheme.headlineMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                    const SizedBox(height: Spacing.xs),
                    if (metric.$2 == 'Days read')
                      Tooltip(
                        message: 'Days with at least 5 minutes of reading',
                        child: Text(
                          metric.$2,
                          style: textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                        ),
                      )
                    else
                      Text(metric.$2, style: textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
                    if (previous != null) _comparison(context, metric.$3 - metric.$4!, metric.$2 == 'Reading time'),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _comparison(BuildContext context, int change, bool time) {
    final range = _provider.previous!.range;
    final date = DateFormat.yMMMd();
    final end = range.end.subtract(const Duration(microseconds: 1));
    final period = switch (_provider.selectedPeriod) {
      StatsPeriod.week => 'last week',
      StatsPeriod.month => 'last month',
      StatsPeriod.year => 'last year',
      _ => 'prior period',
    };
    final sign = change < 0 ? '−' : '+';
    final value = time ? statisticsTime(change.abs()) : '${change.abs()}';
    final label = change == 0 ? 'Same as $period' : '$sign$value vs $period';

    return Tooltip(
      message: 'Compared with ${date.format(range.start)} – ${date.format(end)}',
      child: Text(
        label,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.primary),
      ),
    );
  }

  Widget _cards(bool wide) => LayoutBuilder(
    builder: (context, constraints) {
      final stacked = constraints.maxWidth < 800 || MediaQuery.textScalerOf(context).scale(16) > 24;
      final activity = _activity(context, wide);
      final sessions = _sessions(context);
      final books = BookStatisticsList(books: _provider.bookStats, onSelected: (book) => _openBook(context, book));
      final patterns = ReadingPatternsCard(patterns: _provider.patterns, isDesktop: wide);
      final statuses = LibraryStatusCard(statistics: _provider);
      final genres = ReadingBreakdown(statistics: _provider, onSelected: (book) => _openBook(context, book));

      Widget column(List<Widget> children) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: Spacing.lg,
        children: children,
      );

      if (stacked) {
        return column([activity, sessions, books, statuses, genres, patterns]);
      }

      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 5, child: column([activity, books, patterns])),
          const SizedBox(width: Spacing.lg),
          Expanded(flex: 3, child: column([sessions, statuses, genres])),
        ],
      );
    },
  );

  String get _chartRange {
    final activities = _provider.readingTimeData;

    if (activities.isEmpty) {
      return _provider.periodLabel;
    }

    final dates =
        '${DateFormat.yMMMd().format(activities.first.date)} – '
        '${DateFormat.yMMMd().format(activities.last.endDate.subtract(const Duration(microseconds: 1)))}';
    if (activities.length == 1 && _provider.bucketSize == StatisticsBucketSize.day) {
      return DateFormat.yMMMd().format(activities.first.date);
    }

    return dates;
  }

  Widget _activity(BuildContext context, bool wide) {
    final activities = _provider.readingTimeData;
    final hasData = activities.any((activity) => _showPages ? activity.pages > 0 : activity.seconds > 0);

    return StatSectionCard(
      title: 'Reading activity',
      subtitle: _chartRange,
      action: Wrap(
        spacing: Spacing.xs,
        alignment: WrapAlignment.end,
        children: [
          ChoiceChip(
            label: const Text('Time'),
            padding: const EdgeInsets.symmetric(horizontal: Spacing.xs),
            labelPadding: const EdgeInsets.symmetric(horizontal: Spacing.xs),
            showCheckmark: false,
            selected: !_showPages,
            onSelected: (_) => setState(() => _showPages = false),
          ),
          ChoiceChip(
            label: const Text('Pages'),
            padding: const EdgeInsets.symmetric(horizontal: Spacing.xs),
            labelPadding: const EdgeInsets.symmetric(horizontal: Spacing.xs),
            showCheckmark: false,
            selected: _showPages,
            onSelected: (_) => setState(() => _showPages = true),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!hasData)
            EmptyState.compact(
              icon: Icons.auto_stories_outlined,
              title: _showPages ? 'No pages recorded in this range' : 'No reading time in this range',
            )
          else
            ReadingActivityBarChart(
              activities: activities,
              onSelected: (index) {
                final bucket = activities[index];
                final now = widget.now?.call() ?? DateTime.now();
                final tomorrow = DateTime(now.year, now.month, now.day + 1);
                _openActivity(context, bucket.date, bucket.endDate.isAfter(tomorrow) ? tomorrow : bucket.endDate);
              },
              metric: _showPages ? ReadingActivityMetric.pages : ReadingActivityMetric.time,
              isDesktop: wide,
            ),
        ],
      ),
    );
  }

  Widget _sessions(BuildContext context) {
    final sessions = _provider.sessionStats;
    final streak = _provider.streak;
    String days(int count) => '$count ${count == 1 ? 'day' : 'days'}';

    return StatSectionCard(
      title: 'Reading habits',
      headerBottomPadding: Spacing.md - Spacing.xs,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _detail(context, 'Sessions', '${sessions.totalSessions}'),
          _detail(context, 'Average session', sessions.totalSessions == 0 ? '—' : sessions.averageSessionLabel),
          _detail(context, 'Books read', '${_provider.booksRead}'),
          Tooltip(
            message: 'Reading time per elapsed calendar day in the selected period, including days without reading',
            child: _detail(context, 'Daily average', _provider.averageReadingLabel),
          ),
          _detail(context, 'Current streak', days(streak.currentStreak)),
          Tooltip(
            message: 'Longest reading streak of all time',
            child: _detail(context, 'Best streak', days(streak.bestStreak)),
          ),
        ],
      ),
    );
  }

  Widget _detail(BuildContext context, String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final textTheme = Theme.of(context).textTheme;
        final labelWidget = Text(
          label,
          style: textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        );
        final valueWidget = Text(
          value,
          style: textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );

        if (constraints.maxWidth < MediaQuery.textScalerOf(context).scale(240)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              labelWidget,
              const SizedBox(height: Spacing.xs),
              valueWidget,
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: labelWidget),
            const SizedBox(width: Spacing.md),
            Expanded(
              child: Align(alignment: AlignmentDirectional.centerEnd, child: valueWidget),
            ),
          ],
        );
      },
    ),
  );

  String _periodLabel(StatsPeriod period) => switch (period) {
    StatsPeriod.week => 'Week',
    StatsPeriod.month => 'Month',
    StatsPeriod.year => 'Year',
    StatsPeriod.allTime => 'All time',
    StatsPeriod.custom => 'Custom range',
  };

  Future<void> _pickDates() async {
    final now = DateTime.now();

    final picked = await showAppDateRangePicker(
      context: context,
      useRootNavigator: false,
      initialDateRange: DateTimeRange(
        start: _provider.customStartDate ?? now.subtract(const Duration(days: 30)),
        end: _provider.customEndDate ?? now,
      ),
      firstDate: DateTime(2000),
      lastDate: now,
      helpText: 'Select date range',
      confirmText: 'Apply',
      saveText: 'Apply',
    );

    if (picked != null && mounted) {
      if (!_provider.hasCustomRange) {
        _periodBeforeCustom = _provider.selectedPeriod;
      }

      _provider.setCustomDateRange(picked.start, picked.end);
    }
  }
}
