import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/providers/goals_provider.dart';
import 'package:papyrus/providers/statistics_activity.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/goals/goal_controls.dart';
import 'package:papyrus/widgets/goals/goal_history_filters.dart';
import 'package:papyrus/widgets/goals/reading_activity_heatmap.dart';
import 'package:papyrus/widgets/goals/reading_activity_timeline.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/app_date_picker.dart';
import 'package:papyrus/widgets/shared/collection_scroll_view.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/widgets/statistics/activity_search_filter.dart';
import 'package:papyrus/widgets/statistics/statistics_date_range_button.dart';
import 'package:papyrus/widgets/statistics/statistics_loading.dart';
import 'package:provider/provider.dart';

class ActivitySelection {
  const ActivitySelection(this.dates, this.bookId);
  final DateTimeRange dates;
  final String? bookId;
}

class StatisticsActivityTab extends StatefulWidget {
  const StatisticsActivityTab({super.key, this.now, this.selection, this.today});
  final ActivitySelection? selection;
  final DateTime Function()? now;
  final DateTime? today;

  @override
  State<StatisticsActivityTab> createState() => _StatisticsActivityTabState();
}

class _StatisticsActivityTabState extends State<StatisticsActivityTab> with AutomaticKeepAliveClientMixin {
  late final _provider = GoalsProvider(now: widget.now, loadProgress: false, watchClock: false);
  String? _filterGoal;
  String? _bookId;
  String? _shelfId;
  String? _topicId;

  @override
  void initState() {
    super.initState();
    _provider.addListener(_requestLoad);
    _applySelection(widget.selection);
  }

  @override
  void didUpdateWidget(StatisticsActivityTab oldWidget) {
    super.didUpdateWidget(oldWidget);

    final selectionChanged = widget.selection != oldWidget.selection;

    if (selectionChanged) {
      // Invalidate pending results even when the new load must wait for the tab slide.
      _resetActivity();
    }

    if (selectionChanged || widget.today != oldWidget.today) {
      _requestLoad();
    }
  }

  void _applySelection(ActivitySelection? selection) {
    _activityKind = 'all';
    _filterGoal = null;
    _bookId = selection?.bookId;
    _shelfId = null;
    _topicId = null;
    _showFilters = selection != null;
    _filterDates = selection?.dates;
    _activityYear = selection?.dates.end.year;
  }

  DateTimeRange? _filterDates;
  int? _activityYear;
  String _activityKind = 'all';
  bool _showFilters = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tabs = DefaultTabController.maybeOf(context);
    if (_tabs != tabs) {
      _tabs?.removeListener(_activate);
      _tabs = tabs;
      _tabs?.addListener(_activate);
    }

    final store = context.watch<DataStore>();
    if (_store != null && !identical(_store, store)) {
      _resetActivity();
    }

    _store = store;
    _activate();
  }

  void _resetActivity() {
    _revision++;
    _results = null;
    _calendarReady = false;
    _failed = false;
    _pending = true;
    _loading = true;
    _paging = false;
    _applySelection(widget.selection);
  }

  TabController? _tabs;
  bool _pending = true;

  // TabBarView creates the destination during the slide. Wait until it has
  // settled before attaching goal history or building the calendar.
  void _activate() {
    final tabs = _tabs;
    if (!_pending || (tabs != null && (tabs.indexIsChanging || tabs.index != 1))) return;

    _pending = false;
    if (_attached != _store) {
      _attached = _store;
      _provider.attach(_store!);
    } else {
      _reload();
    }
  }

  void _requestLoad() {
    // A profile switch unloads the same store even when this tab is offstage.
    if (_store?.isLoaded == false) {
      setState(_resetActivity);
      return;
    }

    _pending = true;
    _activate();
  }

  DataStore? _attached;
  DataStore? _store;
  int _revision = 0;
  bool _loading = true;
  bool _calendarReady = false;
  bool _paging = false;
  bool _failed = false;
  ({ReadingActivityHeatmap heatmap, ActivitySummary data, Widget timeline})? _results;

  @override
  void dispose() {
    _tabs?.removeListener(_activate);
    _provider.removeListener(_requestLoad);
    _provider.dispose();
    super.dispose();
  }

  void _filter(VoidCallback change) {
    change();
    _reload();
  }

  void _pageLoadingChanged(bool loading) {
    // The timeline can refresh or leave the viewport during layout.
    scheduleMicrotask(() {
      if (mounted && _paging != loading) setState(() => _paging = loading);
    });
  }

  Future<void> _reload() async {
    final revision = ++_revision;
    setState(() {
      _loading = true;
      _failed = false;

      if (!_provider.store.isLoaded) {
        _results = null;
      }
    });

    if (!_provider.store.isLoaded) return;

    await WidgetsBinding.instance.endOfFrame;

    if (!mounted || revision != _revision) return;

    try {
      final result = await _calculate();

      if (!mounted || revision != _revision) return;

      setState(() {
        _loading = false;
        _results = result;
      });
    } catch (error, stack) {
      if (!mounted || revision != _revision) return;

      debugPrint('Loading activity failed: $error\n$stack');
      setState(() {
        _failed = true;
        _loading = false;
        _calendarReady = false;
        _results = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    if (_attached == _store && !_provider.store.isLoaded && _provider.error != null) {
      return const EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Waiting for your library',
        subtitle: 'Your activity will appear when the connection is restored.',
      );
    }

    final results = _results;
    return GoalControls(
      child: StatisticsLoading(
        activity: true,
        preparing: !_calendarReady,
        loading: _loading || _paging,
        onRetry: _failed ? _reload : null,
        child: results == null
            ? null
            : CollectionScrollView(
                child: ListView(
                  key: widget.selection == null
                      ? const PageStorageKey('statistics-activity-scroll')
                      : ObjectKey(widget.selection),
                  padding: EdgeInsets.all(libraryPageHorizontalPadding(context)),
                  children: [
                    results.heatmap,
                    const SizedBox(height: Spacing.lg),
                    _filters(context, _provider.historyGoal(_filterGoal)),
                    const SizedBox(height: Spacing.lg),
                    if (_activityKind != 'corrected') _totals(context, results.data),
                    IgnorePointer(ignoring: _loading, child: results.timeline),
                    if (_provider.error != null)
                      Text(_provider.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],
                ),
              ),
      ),
    );
  }

  Future<({ReadingActivityHeatmap heatmap, ActivitySummary data, Widget timeline})> _calculate() async {
    final selected = _provider.historyGoal(_filterGoal);
    final timezone = selected?.timezone ?? GoalCalendar.systemTimezone;
    final now = _provider.now;
    final year = _activityYear ?? GoalCalendar.local(now, timezone).year;
    final yearRange = GoalCalendar.calendarPeriod(GoalPeriod.yearly, DateTime.utc(year, 1, 2), timezone);

    // Overview uses local calendar dates even if the device time zone lookup was unavailable.
    final dates = _filterDates;
    final selectedRange = goalDateRange(dates, timezone);
    final range = selected == null && dates != null
        ? GoalRange(DateUtils.dateOnly(dates.start), DateUtils.addDaysToDate(dates.end, 1))
        : selectedRange ?? yearRange;
    final store = _provider.store;
    final shelf = _shelfId == null ? null : store.getBooksInShelf(_shelfId!).map((book) => book.id).toSet();
    final topic = _topicId == null ? null : store.getBooksWithTag(_topicId!).map((book) => book.id).toSet();

    final ActivityQuery query = (
      selected: selected,
      shelf: shelf,
      topic: topic,
      bookId: _bookId,
      kind: _activityKind,
      timezone: timezone,
      now: now,
      range: range,
      yearRange: yearRange,
      year: year,
    );
    final key = ValueKey((selected?.id, _activityKind, _bookId, _shelfId, _topicId, range.start, range.end));
    final history = store.history;
    final ActivitySummary result;
    final Widget timeline;
    final bookId = query.bookId;

    // A drill-down may outlive its library. Keep its scope even when the new
    // library has neither the book nor any remaining activity for it.
    if (bookId != null && store.bookForHistory(bookId) == null && !store.hasHistory(bookId)) {
      result = calculateActivity((ledger: const [], query: query)).summary;
      timeline = _empty;
    } else if (history != null) {
      final (summary, firstPage) = await (history.summary(query), history.page(query, 0)).wait;
      result = summary;
      timeline = firstPage.rows.isEmpty
          ? _empty
          : ReadingActivityTimeline(
              key: key,
              provider: _provider,
              timezone: timezone,
              range: range,
              showSessionTable: true,
              paged: (history: history, query: query, first: firstPage),
              onPageLoadingChanged: _pageLoadingChanged,
            );
    } else {
      final input = (ledger: store.readingActivities, query: query);
      final local = input.ledger.length < 200
          ? calculateActivity(input)
          : await compute(calculateActivity, input, debugLabel: 'statistics-activity');
      result = local.summary;
      timeline = local.groups.isEmpty
          ? _empty
          : ReadingActivityTimeline(
              showSessionTable: true,
              key: key,
              groups: local.groups,
              provider: _provider,
              timezone: timezone,
              correctedIds: local.corrected,
              range: range,
            );
    }

    return (
      data: result,
      heatmap: ReadingActivityHeatmap(
        onReady: () => setState(() => _calendarReady = true),
        calendar: result.calendar,
        availableYears: result.years,
        year: year,
        timezone: timezone,
        now: now,
        selectedRange: selectedRange,
        onYearChanged: (value) => _filter(() {
          _activityYear = value;
          _filterDates = null;
        }),
        onDaySelected: (day) => _filter(() {
          final local = GoalCalendar.local(day, timezone);
          final civil = DateTime(local.year, local.month, local.day);
          _filterDates = DateTimeRange(start: civil, end: civil);
        }),
      ),
      timeline: timeline,
    );
  }

  static const _empty = Padding(
    padding: EdgeInsets.only(top: Spacing.lg),
    child: EmptyState.compact(
      icon: Icons.history_outlined,
      title: 'No reading activity',
      subtitle: 'Reading and manual logs will appear here.',
      alignment: Alignment.topCenter,
    ),
  );

  Widget _totals(BuildContext context, ActivitySummary totals) => Container(
    padding: const EdgeInsets.only(top: Spacing.sm, bottom: Spacing.md),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AppRadius.xl),
    ),
    child: Wrap(
      spacing: Spacing.xl,
      runSpacing: Spacing.md,
      children: [
        _activityTotal(
          context,
          '${totals.finishedBooks}',
          totals.finishedBooks == 1 ? 'book completed' : 'books completed',
        ),
        _activityTotal(
          context,
          '${totals.pages}',
          'pages read',
        ),
        _activityTotal(
          context,
          totals.seconds < 60 ? '${totals.seconds} sec' : formatDuration(totals.seconds ~/ 60),
          'reading time',
        ),
      ],
    ),
  );

  Future<void> _pickDates() async {
    final today = DateUtils.dateOnly(widget.today ?? _provider.now.toLocal());
    final selected = _filterDates;
    final dates = await showAppDateRangePicker(
      context: context,
      firstDate: DateTime(1900),
      lastDate: today,
      initialDateRange: selected != null && !selected.end.isAfter(today) ? selected : null,
    );

    if (dates != null && mounted) {
      _filter(() {
        _filterDates = dates;
        _activityYear = dates.end.year;
      });
    }
  }

  Widget _filters(BuildContext context, ReadingGoal? selected) {
    final store = _provider.store;
    final shelves = {for (final shelf in store.shelves) shelf.id: shelf.name};
    final topics = {for (final tag in store.tags) tag.id: tag.name};
    final filters = <Widget>[
      SizedBox(
        width: (MediaQuery.sizeOf(context).width - Spacing.xl * 2).clamp(120, 220).toDouble(),
        child: DropdownButtonFormField<String>(
          key: ValueKey(_activityKind),
          initialValue: _activityKind,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Activity'),
          items: [
            for (final value in {
              'all': 'All activity',
              'reader': 'Reader',
              'manual': 'Manual',
              'completed': 'Completed books',
              'corrected': 'Corrected entries',
            }.entries)
              DropdownMenuItem(value: value.key, child: Text(value.value)),
          ],
          onChanged: (value) => _filter(() => _activityKind = value!),
        ),
      ),
      ActivitySearchFilter(
        width: 280,
        label: 'Goal',
        resetLabel: 'Whole library',
        selectedId: selected?.id,
        selectedLabel: selected?.displayTitle,
        options: _goalOptions,
        onChanged: (id) => _filter(() => _filterGoal = id),
      ),
      ActivitySearchFilter(
        width: 180,
        label: 'Book',
        resetLabel: 'Any',
        selectedId: _bookId,
        selectedLabel: _bookLabel(store),
        options: _bookOptions,
        onChanged: (id) => _filter(() => _bookId = id),
      ),
      if (shelves.isNotEmpty || _shelfId != null)
        _membership('Shelf', shelves, _shelfId, (value) => _filter(() => _shelfId = value)),
      if (topics.isNotEmpty || _topicId != null)
        _membership('Topic', topics, _topicId, (value) => _filter(() => _topicId = value)),
      Align(
        alignment: AlignmentDirectional.centerStart,
        widthFactor: 1,
        child: StatisticsDateRangeButton(
          dates: _filterDates,
          onPressed: _pickDates,
          onClear: () => _filter(() => _filterDates = null),
        ),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < Breakpoints.tablet;
        final active = [
          selected != null,
          _activityKind != 'all',
          _filterDates != null,
          _bookId != null,
          _shelfId != null,
          _topicId != null,
        ].where((value) => value).length;

        return Wrap(
          spacing: Spacing.sm,
          runSpacing: Spacing.md,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (compact)
              Semantics(
                expanded: _showFilters,
                child: OutlinedButton.icon(
                  onPressed: () => setState(() => _showFilters = !_showFilters),
                  icon: const Icon(Icons.filter_list),
                  label: Text(active == 0 ? 'Filters' : 'Filters ($active)'),
                ),
              ),
            if (!compact)
              ...filters
            else if (_showFilters)
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: Spacing.md, children: filters),
          ],
        );
      },
    );
  }

  String? _bookLabel(DataStore store) {
    final id = _bookId;

    if (id == null) {
      return null;
    }

    return store.bookForHistory(id)?.title ??
        store.readingActivities.where((entry) => entry.bookId == id).firstOrNull?.bookTitle ??
        'Removed book';
  }

  Iterable<ActivityFilterOption> _bookOptions(String query) sync* {
    final store = _provider.store;
    final selectedId = _bookId;

    if (selectedId != null && store.bookForHistory(selectedId) == null) {
      final title = _bookLabel(store)!;

      if (title.toLowerCase().contains(query)) {
        yield (id: selectedId, title: title, detail: '');
      }
    }

    for (final book in store.historyBooks) {
      if (query.isEmpty ||
          book.title.toLowerCase().contains(query) ||
          book.allAuthors.toLowerCase().contains(query) ||
          (book.isbn ?? '').toLowerCase().contains(query) ||
          (book.isbn13 ?? '').toLowerCase().contains(query)) {
        yield (id: book.id, title: book.title, detail: book.allAuthors);
      }
    }
  }

  Iterable<ActivityFilterOption> _goalOptions(String query) sync* {
    for (final goal in _provider.activityGoals) {
      final title = goal.displayTitle;
      final detail = goal.description;

      if (query.isEmpty || title.toLowerCase().contains(query) || detail.toLowerCase().contains(query)) {
        yield (id: goal.id, title: title, detail: title == detail ? '' : detail);
      }
    }
  }

  Widget _membership(String label, Map<String, String> options, String? id, ValueChanged<String?> onChanged) {
    return SizedBox(
      width: 180,
      child: DropdownButtonFormField<String>(
        key: ValueKey((label, id)),
        initialValue: id ?? '',
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          const DropdownMenuItem(value: '', child: Text('Any')),
          if (id != null && !options.containsKey(id)) DropdownMenuItem(value: id, child: const Text('Removed')),
          for (final entry in options.entries)
            DropdownMenuItem(
              value: entry.key,
              child: Text(entry.value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (value) => onChanged(value == '' ? null : value),
      ),
    );
  }

  Widget _activityTotal(BuildContext context, String value, String label) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(value, style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: Spacing.xs),
      Text(label, style: Theme.of(context).textTheme.bodySmall),
    ],
  );
}
