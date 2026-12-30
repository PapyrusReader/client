import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:papyrus/providers/statistics_overview.dart';
import 'package:papyrus/data/data_store.dart';

import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/providers/reading_patterns.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/models/genre_stats.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_streak.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';

export 'package:papyrus/providers/statistics_overview.dart'
    show StatisticsActivity, StatisticsBucketSize, PreviousPeriod;

/// Time period for statistics filtering.
enum StatsPeriod { week, month, year, allTime, custom }

/// Reading session statistics.
class SessionStats {
  final int totalSessions;
  final int totalMinutes;
  final int totalPages;
  final int totalSeconds;

  const SessionStats({
    required this.totalSessions,
    required this.totalMinutes,
    required this.totalPages,
    int? totalSeconds,
  }) : totalSeconds = totalSeconds ?? totalMinutes * 60;

  /// Average session duration in minutes.
  double get averageSessionDuration => totalSessions > 0 ? totalSeconds / 60 / totalSessions : 0;

  /// Reading velocity (pages per hour).
  double get pagesPerHour => totalMinutes > 0 ? (totalPages / totalMinutes) * 60 : 0;

  /// Formatted average session duration.
  String get averageSessionLabel {
    final seconds = (averageSessionDuration * 60).round();

    if (seconds > 0 && seconds < 60) {
      return '${seconds}s';
    }

    final avg = averageSessionDuration.round();

    if (avg < 60) {
      return '${avg}m';
    }

    final hours = avg ~/ 60;
    final minutes = avg % 60;

    if (minutes == 0) {
      return '${hours}h';
    }

    return '${hours}h ${minutes}m';
  }

  /// Formatted reading velocity.
  String get velocityLabel => '${pagesPerHour.toStringAsFixed(1)} pages/hr';
}

/// Provider for statistics page state management.
/// Uses DataStore as the single source of truth.
class StatisticsProvider extends ChangeNotifier {
  StatisticsProvider({DateTime Function()? now, this.deferLoading = false}) : _now = now ?? DateTime.now;

  final bool deferLoading;
  int _revision = 0;
  bool get hasResults => _periodTotals != null;
  int _completed = 0;
  ({DateTime start, DateTime end})? _range;

  final DateTime Function() _now;
  GoalProgress? _periodTotals;
  static const _emptyPatterns = ReadingPatterns([null, null, null, null, null, null, null], [0, 0, 0, 0, 0, 0]);
  ReadingPatterns _patterns = _emptyPatterns;
  ReadingPatterns get patterns => _patterns;
  PreviousPeriod? _previous;
  PreviousPeriod? get previous => _previous;
  DataStore? _dataStore;

  // Loading state
  bool _isLoading = false;
  String? _error;

  // Selected period
  StatsPeriod _selectedPeriod = StatsPeriod.week;

  // Custom date range
  DateTime? _customStartDate;
  DateTime? _customEndDate;

  // Chart data
  List<StatisticsActivity> _readingTimeData = [];

  ReadingStreak _streak = ReadingStreak.empty;

  /// Attach to a DataStore instance.
  void attach(DataStore dataStore) {
    if (!identical(_dataStore, dataStore)) {
      _dataStore?.removeListener(_onDataStoreChanged);
      _clearResults();
      _dataStore = dataStore;
      _dataStore!.addListener(_onDataStoreChanged);
      _onDataStoreChanged();
    }
  }

  // Only keep the three bounded presets. Custom and lifetime ranges can
  // include the whole ledger, so retain those only while displayed.
  final _presets = <StatsPeriod, OverviewResult>{};
  (DateTime, String)? _cacheDay;
  Map<LibraryReadingStatus, int>? _statuses;
  final _bookGroups = <ReadingCategory, ReadingDistribution>{};

  void _clearResults() {
    _cacheDay = null;
    _periodTotals = null;
    _bookStats = [];
    _readingTimeData = [];
    _patterns = _emptyPatterns;
    _previous = null;
    _completed = 0;
    _streak = ReadingStreak.empty;
  }

  void _onDataStoreChanged() {
    _firstRead = null;
    _statuses = null;
    _bookGroups.clear();
    _presets.clear();
    _cacheDay = null;
    _periodChanged();
  }

  void _periodChanged() {
    _range = null;

    if (deferLoading || _dataStore?.history != null) {
      unawaited(_loadPeriod());
      return;
    }

    // A synchronous result also supersedes any pending history request.
    _revision++;
    _isLoading = false;
    _error = null;

    if (_dataStore != null) {
      _apply(calculateOverview(_input()));
    }

    notifyListeners();
  }

  @override
  void dispose() {
    _revision++;
    _dataStore?.removeListener(_onDataStoreChanged);
    super.dispose();
  }

  bool get isLoading => _isLoading;
  String? get error => _error;

  StatsPeriod get selectedPeriod => _selectedPeriod;
  DateTime? get customStartDate => _customStartDate;
  DateTime? get customEndDate => _customEndDate;

  /// Total books completed in the selected period.
  int get totalBooks => _completed;

  /// Goals completed in the selected period.
  Future<int> get goalsCompleted async {
    if (_dataStore == null) {
      return 0;
    }

    final range = _getDateRangeForPeriod();
    final now = _now().toUtc();
    final periods = <String, ReadingGoal>{};

    for (final record in _dataStore!.goalPeriods) {
      periods['${record.goalId}:${record.definition.startDate.microsecondsSinceEpoch}'] = record.definition;
    }

    for (final goal in _dataStore!.goalDefinitions) {
      for (final period in GoalCalendar.pastPeriods(goal, now)) {
        periods['${goal.id}:${period.start.microsecondsSinceEpoch}'] = goal.copyWith(
          startDate: period.start,
          endDate: period.end,
          isRecurring: false,
        );
      }
    }

    final relevant = periods.values.where(
      (goal) => !goal.endDate.isBefore(range.start) && goal.endDate.isBefore(range.end),
    );
    if (relevant.isEmpty) return 0;
    final start = relevant.map((goal) => goal.startDate).reduce((a, b) => a.isBefore(b) ? a : b);
    final store = _dataStore!;
    final entries = await store.history?.entries(range: GoalRange(start, range.end)) ?? store.readingActivities;
    return relevant.where((goal) => projectGoal(goal, entries, now).reached).length;
  }

  int get totalReadingSeconds => _periodTotals?.seconds ?? 0;
  int get totalReadingMinutes => totalReadingSeconds ~/ 60;
  String get pagesReadLabel => statisticsPages(_periodTotals?.pages ?? 0);
  int get pagesRead => (_periodTotals?.pages ?? 0).floor();
  bool get hasEstimatedPages => _periodTotals?.estimated ?? false;

  /// Uses the same five-minute qualification as reading-day goals and streaks.
  int get daysRead => _periodTotals?.days ?? 0;

  List<BookStatistics> _bookStats = [];
  List<BookStatistics> get bookStats => _bookStats;
  int get booksRead => _bookStats.length;

  Map<LibraryReadingStatus, int> get libraryStatuses => _statuses ??= _countStatuses();

  Map<LibraryReadingStatus, int> _countStatuses() {
    final counts = {for (final status in LibraryReadingStatus.values) status: 0};

    for (final book in _dataStore!.storedBooks) {
      counts[book.readingStatus] = counts[book.readingStatus]! + 1;
    }

    return counts;
  }

  int get periodDays {
    final range = _getDateRangeForPeriod();
    return _calendarDays(range.start, range.end);
  }

  int _calendarDays(DateTime start, DateTime end) {
    DateTime date(DateTime value) => DateTime.utc(value.year, value.month, value.day);
    return date(end).difference(date(start)).inDays.clamp(1, 1000000);
  }

  String get activityIntervalLabel => switch (bucketSize) {
    StatisticsBucketSize.day => 'Daily totals',
    StatisticsBucketSize.month => 'Monthly totals',
    StatisticsBucketSize.year => 'Yearly totals',
  };

  StatisticsBucketSize get bucketSize {
    if (_selectedPeriod == StatsPeriod.year) {
      return StatisticsBucketSize.month;
    }

    return _bucketFor(periodDays);
  }

  StatisticsBucketSize _bucketFor(int days) {
    if (days <= 60) {
      return StatisticsBucketSize.day;
    }

    return days <= 366 * 5 ? StatisticsBucketSize.month : StatisticsBucketSize.year;
  }

  SessionStats get sessionStats => SessionStats(
    totalSessions: bookStats.fold(0, (total, row) => total + row.sessions.length),
    totalMinutes: totalReadingMinutes,
    totalPages: pagesRead,
    totalSeconds: totalReadingSeconds,
  );

  List<StatisticsActivity> get readingTimeData => _readingTimeData;
  List<StatisticsActivity> get pagesReadData => _readingTimeData;
  ReadingDistribution readingGroups(ReadingCategory category, BreakdownMetric metric) {
    final store = _dataStore;
    if (store == null) return (groups: const [], total: 0.0, overlaps: false);

    if (metric == BreakdownMetric.books) {
      return _bookGroups.putIfAbsent(category, () => groupBooks(store, bookStats, category, metric));
    }

    return groupBooks(store, bookStats, category, metric);
  }

  /// Only build rows for inactive books when their group is opened.
  List<BookStatistics> booksForGroup(ReadingGroup group) {
    final period = _periodTotals!;
    final byId = {for (final row in bookStats) row.id: row};
    late final empty = projectGoal(period.goal, const [], period.range.end, period: period.range);

    return [
      for (final id in group.bookIds) byId[id] ?? BookStatistics(id, _dataStore!.getBook(id), empty, isRemoved: false),
    ];
  }

  List<GenreStats> get genreDistribution {
    final data = readingGroups(ReadingCategory.genre, BreakdownMetric.books);
    return [
      for (final group in data.groups)
        GenreStats(genre: group.label, bookCount: group.bookIds.length, percentage: group.value / data.total),
    ];
  }

  ReadingStreak get streak => _streak;

  String get totalReadingLabel => statisticsTime(totalReadingSeconds);

  /// Includes every calendar day in the selected period, including today.
  String get averageReadingLabel {
    final seconds = (totalReadingSeconds / periodDays).round();

    if (seconds > 0 && seconds < 60) {
      return '${seconds}s';
    }

    final minutes = (seconds / 60).round();
    return minutes < 60 ? '${minutes}m' : '${(minutes / 60).toStringAsFixed(1)}h';
  }

  int get averageDailyMinutes => (totalReadingSeconds / 60 / periodDays).round();

  /// Period label for display.
  String get periodLabel {
    switch (_selectedPeriod) {
      case StatsPeriod.week:
        return 'This week';
      case StatsPeriod.month:
        return 'This month';
      case StatsPeriod.year:
        return 'This year';
      case StatsPeriod.allTime:
        return 'All time';
      case StatsPeriod.custom:
        if (_customStartDate != null && _customEndDate != null) {
          return '${_formatShortDate(_customStartDate!)} - ${_formatShortDate(_customEndDate!)}';
        }
        return 'Custom range';
    }
  }

  /// Short period label for dropdown.
  String get periodShortLabel {
    switch (_selectedPeriod) {
      case StatsPeriod.week:
        return 'Week';
      case StatsPeriod.month:
        return 'Month';
      case StatsPeriod.year:
        return 'Year';
      case StatsPeriod.allTime:
        return 'All';
      case StatsPeriod.custom:
        return 'Custom';
    }
  }

  /// Whether custom date range is active.
  bool get hasCustomRange =>
      _selectedPeriod == StatsPeriod.custom && _customStartDate != null && _customEndDate != null;

  Future<void> loadStatistics() {
    _cacheDay = null;
    return _loadPeriod();
  }

  Future<void> _loadPeriod() async {
    final revision = ++_revision;
    _range = null;
    final store = _dataStore;
    _error = null;
    _isLoading = true;

    if (store == null || !store.isLoaded) {
      _clearResults();
      _isLoading = store?.libraryLoadError == null;
      if (!_isLoading) {
        _error = 'Unable to load your library.';
      }

      notifyListeners();
      return;
    }

    notifyListeners();

    try {
      // Let the selected control and progress indicator paint first.
      await SchedulerBinding.instance.endOfFrame;

      if (revision != _revision) return;

      final now = _now();
      final day = (DateTime(now.year, now.month, now.day), GoalCalendar.systemTimezone);
      if (_cacheDay != day) _presets.clear();

      final result = _presets[_selectedPeriod] ?? await _calculatePeriod(_cacheDay == day ? _streak : null);

      if (revision != _revision) return;

      _cacheDay = day;
      if (_selectedPeriod != StatsPeriod.custom && _selectedPeriod != StatsPeriod.allTime) {
        _presets[_selectedPeriod] = result;
      }
      _apply(result);
    } catch (error, stack) {
      if (revision != _revision) return;

      debugPrint('Loading statistics failed: $error\n$stack');
      _clearResults();
      _error = 'Unable to load statistics.';
    }

    _isLoading = false;
    notifyListeners();
  }

  DateTime? _firstRead;

  Future<OverviewResult> _calculatePeriod(ReadingStreak? streak) async {
    final history = _dataStore!.history;
    final revision = _revision;
    List<ReadingActivity>? ledger;
    if (history != null) {
      final now = _now();
      final timezone = GoalCalendar.systemTimezone;
      if (_selectedPeriod == StatsPeriod.allTime) {
        final first = await history.firstRead();
        if (revision != _revision) throw StateError('Range changed');
        _firstRead = first?.toLocal();
        _range = null;
      }
      final range = _getDateRangeForPeriod();
      final previous = _comparisonRange(range.start, range.end);
      if (streak == null) {
        final daily = await history.dailyMicroseconds(timezone, now);
        streak = readingStreak(
          daily.keys.where((day) => daily[day]! >= 5 * Duration.microsecondsPerMinute),
          now,
          timezone,
        );
      }
      if (revision != _revision) throw StateError('Range changed');
      ledger = await history.entries(range: GoalRange(previous?.start ?? range.start, range.end));
      if (revision != _revision) throw StateError('Range changed');
    }
    final input = _input(streak: streak, ledger: ledger);
    return input.ledger.length < 200
        ? calculateOverview(input)
        : compute(calculateOverview, input, debugLabel: 'statistics-overview');
  }

  /// Sets the selected time period and reloads data.
  void setPeriod(StatsPeriod period) {
    if (_selectedPeriod != period) {
      _selectedPeriod = period;

      if (period != StatsPeriod.custom) {
        _customStartDate = null;
        _customEndDate = null;
      }

      _periodChanged();
    }
  }

  /// Sets a custom date range.
  void setCustomDateRange(DateTime startDate, DateTime endDate) {
    _selectedPeriod = StatsPeriod.custom;
    _customStartDate = startDate;
    _customEndDate = endDate;
    _periodChanged();
  }

  /// Refreshes statistics data.
  Future<void> refresh() async {
    await loadStatistics();
  }

  ({DateTime start, DateTime end}) _getDateRangeForPeriod([StatsPeriod? period]) =>
      period == null ? _range ??= _periodRange(_selectedPeriod) : _periodRange(period);

  ({DateTime start, DateTime end}) _periodRange(StatsPeriod period) {
    final now = _now();

    switch (period) {
      case StatsPeriod.week:
        final weekStart = DateTime(now.year, now.month, now.day - now.weekday + 1);
        return (
          start: DateTime(weekStart.year, weekStart.month, weekStart.day),
          end: DateTime(now.year, now.month, now.day + 1),
        );
      case StatsPeriod.month:
        return (start: DateTime(now.year, now.month, 1), end: DateTime(now.year, now.month, now.day + 1));
      case StatsPeriod.year:
        return (start: DateTime(now.year, 1, 1), end: DateTime(now.year, now.month, now.day + 1));
      case StatsPeriod.allTime:
        final trackedBooks = {
          for (final activity in _dataStore?.readingActivities ?? <ReadingActivity>[])
            if (activity.kind == 'completion') activity.bookId,
        };

        final first = <DateTime>[
          ?_firstRead,
          for (final activity in _dataStore?.effectiveReadingActivities ?? <ReadingActivity>[])
            activity.startTime.toLocal(),
          for (final book in _dataStore?.historyBooks ?? <Book>[])
            if (book.completedAt != null &&
                _dataStore!.isAfterStatisticsReset(book.completedAt!) &&
                !trackedBooks.contains(book.id))
              book.completedAt!.toLocal(),
        ].fold(now, (earliest, date) => date.isBefore(earliest) ? date : earliest);
        return (start: DateTime(first.year, first.month, first.day), end: DateTime(now.year, now.month, now.day + 1));
      case StatsPeriod.custom:
        if (_customStartDate != null && _customEndDate != null) {
          return (
            start: DateTime(_customStartDate!.year, _customStartDate!.month, _customStartDate!.day),
            end: DateTime(_customEndDate!.year, _customEndDate!.month, _customEndDate!.day + 1),
          );
        }
        return (start: DateTime(now.year, now.month, now.day - 7), end: DateTime(now.year, now.month, now.day + 1));
    }
  }

  ({DateTime start, DateTime end}) _getChartDateRange() {
    final range = _getDateRangeForPeriod();
    final start = range.start;
    final end = switch (_selectedPeriod) {
      StatsPeriod.week => DateTime(start.year, start.month, start.day + 7),
      StatsPeriod.month => DateTime(start.year, start.month + 1),
      StatsPeriod.year => DateTime(start.year + 1),
      StatsPeriod.allTime || StatsPeriod.custom => range.end,
    };

    return (start: start, end: end);
  }

  GoalRange? _comparisonRange(DateTime start, DateTime end) {
    final last = DateTime(end.year, end.month, end.day - 1);

    switch (selectedPeriod) {
      case StatsPeriod.allTime:
        return null;
      case StatsPeriod.month:
        final days = DateTime(start.year, start.month, 0).day;
        return GoalRange(
          DateTime(start.year, start.month - 1),
          DateTime(start.year, start.month - 1, last.day.clamp(1, days) + 1),
        );
      case StatsPeriod.year:
        final days = DateTime(last.year - 1, last.month + 1, 0).day;
        return GoalRange(DateTime(start.year - 1), DateTime(last.year - 1, last.month, last.day.clamp(1, days) + 1));
      case StatsPeriod.week:
        return GoalRange(DateTime(start.year, start.month, start.day - 7), DateTime(end.year, end.month, end.day - 7));
      case StatsPeriod.custom:
        return GoalRange(DateTime(start.year, start.month, start.day - periodDays), start);
    }
  }

  Future<BookStatistics> allTimeBook(BookStatistics row) async {
    final store = _dataStore!;
    final history = store.history;
    final entries = history == null
        ? store.effectiveReadingActivities.where((entry) => entry.bookId == row.id).toList()
        : await history.entries(bookId: row.id);
    if (_dataStore != store || store.history != history) throw StateError('The library changed.');
    final totals = lifetimeBookTotals(row.id, entries, _now(), GoalCalendar.systemTimezone);
    return BookStatistics(row.id, row.book, totals, isRemoved: row.isRemoved);
  }

  List<StatisticsActivity> bookChart(BookStatistics row, {required bool allTime}) {
    final range = row.totals.range;
    final chart = _getChartDateRange();
    return readingChart(
      row.totals,
      allTime ? range.start.toLocal() : chart.start,
      allTime ? range.end.toLocal() : chart.end,
      allTime ? _bucketFor(_calendarDays(range.start.toLocal(), range.end.toLocal())) : bucketSize,
    );
  }

  OverviewInput _input({ReadingStreak? streak, List<ReadingActivity>? ledger}) {
    final store = _dataStore!;
    final range = _getDateRangeForPeriod();
    final tracked = {
      for (final entry in store.readingActivities)
        if (entry.kind == 'completion') entry.bookId,
    };
    return (
      allTime: _selectedPeriod == StatsPeriod.allTime,
      ledger: ledger ?? store.readingActivities,
      streak: streak,
      legacyCompletions: {
        for (final book in store.historyBooks)
          if (!tracked.contains(book.id) && book.completedAt != null && store.isAfterStatisticsReset(book.completedAt!))
            book.id: book.completedAt!,
      },
      timezone: GoalCalendar.systemTimezone,
      now: _now(),
      start: range.start,
      end: range.end,
      chartEnd: _getChartDateRange().end,
      size: bucketSize,
      previous: _comparisonRange(range.start, range.end),
    );
  }

  void _apply(OverviewResult result) {
    final store = _dataStore!;
    _periodTotals = result.period;
    _patterns = result.patterns;
    _previous = result.previous;
    _completed = result.completed;
    _bookStats = [
      for (final row in result.books)
        BookStatistics(
          row.id,
          store.bookForHistory(row.id),
          row.totals,
          isRemoved: store.getBook(row.id) == null,
          sessions: row.sessions,
        ),
    ];
    _streak = result.streak;
    _readingTimeData = result.chart;
  }

  String _formatShortDate(DateTime date) {
    return '${date.day}/${date.month}/${date.year}';
  }
}
