import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/daily_activity.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/providers/reading_patterns.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/models/genre_stats.dart';
import 'package:papyrus/models/reading_streak.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';

/// Time period for statistics filtering.
enum StatsPeriod { week, month, year, allTime, custom }

enum StatisticsBucketSize { day, month, year }

typedef PreviousPeriod = ({GoalRange range, int seconds, int pages, int completed, int days});

/// A chart interval with exact values and explicit calendar boundaries.
class StatisticsActivity extends DailyActivity {
  StatisticsActivity({
    required super.date,
    required this.endDate,
    required this.seconds,
    required this.pages,
    required this.bucketSize,
    required super.booksRead,
  }) : super(readingMinutes: seconds ~/ 60, pagesRead: pages.floor());

  final DateTime endDate;
  final int seconds;
  final double pages;
  final StatisticsBucketSize bucketSize;

  double get minutes => seconds / 60;

  String get intervalLabel => switch (bucketSize) {
    StatisticsBucketSize.day => DateFormat.yMMMd().format(date),
    StatisticsBucketSize.month => DateFormat.yMMM().format(date),
    StatisticsBucketSize.year => DateFormat.y().format(date),
  };

  String get axisLabel => switch (bucketSize) {
    StatisticsBucketSize.day => DateFormat.MMMd().format(date),
    StatisticsBucketSize.month => DateFormat('MMM yy').format(date),
    StatisticsBucketSize.year => DateFormat.y().format(date),
  };

  @override
  String get readingTimeLabel => seconds > 0 && seconds < 60 ? '${seconds}s' : super.readingTimeLabel;
}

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
  StatisticsProvider({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  GoalProgress? _periodTotals;
  ReadingPatterns? _patterns;
  ReadingPatterns get patterns => _patterns ??= ReadingPatterns.fromPeriod(_periodTotals!);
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
  List<StatisticsActivity> _pagesReadData = [];

  ReadingStreak _streak = ReadingStreak.empty;

  /// Attach to a DataStore instance.
  void attach(DataStore dataStore) {
    if (_dataStore != dataStore) {
      _dataStore?.removeListener(_onDataStoreChanged);
      _dataStore = dataStore;
      _dataStore!.addListener(_onDataStoreChanged);
      _updateDataForPeriod();
      notifyListeners();
    }
  }

  void _onDataStoreChanged() {
    _updateDataForPeriod();
    notifyListeners();
  }

  @override
  void dispose() {
    _dataStore?.removeListener(_onDataStoreChanged);
    super.dispose();
  }

  bool get isLoading => _isLoading;
  String? get error => _error;

  StatsPeriod get selectedPeriod => _selectedPeriod;
  DateTime? get customStartDate => _customStartDate;
  DateTime? get customEndDate => _customEndDate;

  /// Total books completed in the selected period.
  int get totalBooks {
    if (_dataStore == null) {
      return 0;
    }

    final range = _getDateRangeForPeriod();
    return _completedBooks(range.start, range.end).length;
  }

  Set<String> _completedBooks(DateTime start, DateTime end) {
    final store = _dataStore;

    if (store == null) {
      return {};
    }

    final trackedBooks = store.readingActivities
        .where((activity) => activity.kind == 'completion')
        .map((activity) => activity.bookId)
        .toSet();

    return {
      for (final activity in store.effectiveReadingActivities)
        if (activity.kind == 'completion' && !activity.endTime.isBefore(start) && activity.endTime.isBefore(end))
          activity.bookId,
      // Pre-ledger completion dates remain history without contributing to new goals.
      for (final book in store.books)
        if (!trackedBooks.contains(book.id) &&
            book.completedAt != null &&
            store.isAfterStatisticsReset(book.completedAt!) &&
            !book.completedAt!.isBefore(start) &&
            book.completedAt!.isBefore(end))
          book.id,
    };
  }

  /// Goals completed in the selected period.
  int get goalsCompleted {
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

    return periods.values
        .where(
          (goal) =>
              !goal.endDate.isBefore(range.start) &&
              goal.endDate.isBefore(range.end) &&
              projectGoal(goal, _dataStore!.readingActivities, now).reached,
        )
        .length;
  }

  int get totalReadingSeconds => _periodTotals?.seconds ?? 0;
  int get totalReadingMinutes => totalReadingSeconds ~/ 60;
  int get pagesRead => (_periodTotals?.pages ?? 0).floor();
  bool get hasEstimatedPages => _periodTotals?.estimated ?? false;

  /// Uses the same five-minute qualification as reading-day goals and streaks.
  int get daysRead => _periodTotals?.days ?? 0;

  List<BookStatistics> _bookStats = [];
  List<BookStatistics> get bookStats => _bookStats;
  int get booksRead => _bookStats.length;

  Map<LibraryReadingStatus, int> get libraryStatuses {
    final counts = {for (final status in LibraryReadingStatus.values) status: 0};

    for (final book in _dataStore!.storedBooks) {
      counts[book.readingStatus] = counts[book.readingStatus]! + 1;
    }

    return counts;
  }

  int get periodDays {
    final range = _getDateRangeForPeriod();
    return DateTime.utc(
      range.end.year,
      range.end.month,
      range.end.day,
    ).difference(DateTime.utc(range.start.year, range.start.month, range.start.day)).inDays.clamp(1, 1000000);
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

    if (periodDays <= 60) {
      return StatisticsBucketSize.day;
    }

    return periodDays <= 366 * 5 ? StatisticsBucketSize.month : StatisticsBucketSize.year;
  }

  SessionStats get sessionStats => SessionStats(
    totalSessions: bookStats.fold(0, (total, row) => total + row.sessions.length),
    totalMinutes: totalReadingMinutes,
    totalPages: pagesRead,
    totalSeconds: totalReadingSeconds,
  );

  List<StatisticsActivity> get readingTimeData => _readingTimeData;
  List<StatisticsActivity> get pagesReadData => _pagesReadData;
  ReadingDistribution readingGroups(ReadingCategory category, BreakdownMetric metric) => _dataStore == null
      ? (groups: const [], total: 0.0, overlaps: false)
      : groupBooks(_dataStore!, bookStats, category, metric);

  /// Only build rows for inactive books when their group is opened.
  List<BookStatistics> booksForGroup(ReadingGroup group) {
    final period = _periodTotals!;
    final byId = {for (final row in bookStats) row.id: row};
    late final empty = projectGoal(period.goal, const [], period.range.end, period: period.range);

    return [
      for (final id in group.bookIds) byId[id] ?? BookStatistics(id, _dataStore!.getBook(id), empty),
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

  /// Loads statistics data. With DataStore, this is mainly for loading state UX.
  Future<void> loadStatistics() async {
    _isLoading = true;
    _error = null;
    notifyListeners();

    try {
      _updateDataForPeriod();
      _isLoading = false;
      notifyListeners();
    } catch (error) {
      _error = 'Failed to load statistics: $error';
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Sets the selected time period and reloads data.
  void setPeriod(StatsPeriod period) {
    if (_selectedPeriod != period) {
      _selectedPeriod = period;

      if (period != StatsPeriod.custom) {
        _customStartDate = null;
        _customEndDate = null;
      }

      _updateDataForPeriod();
      notifyListeners();
    }
  }

  /// Sets a custom date range.
  void setCustomDateRange(DateTime startDate, DateTime endDate) {
    _selectedPeriod = StatsPeriod.custom;
    _customStartDate = startDate;
    _customEndDate = endDate;
    _updateDataForPeriod();
    notifyListeners();
  }

  /// Refreshes statistics data.
  Future<void> refresh() async {
    await loadStatistics();
  }

  ({DateTime start, DateTime end}) _getDateRangeForPeriod([StatsPeriod? period]) {
    final now = _now();

    switch (period ?? _selectedPeriod) {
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

        final dates = <DateTime>[
          for (final activity in _dataStore?.effectiveReadingActivities ?? <ReadingActivity>[])
            activity.startTime.toLocal(),
          for (final book in _dataStore?.books ?? [])
            if (book.completedAt != null &&
                _dataStore!.isAfterStatisticsReset(book.completedAt!) &&
                !trackedBooks.contains(book.id))
              book.completedAt!.toLocal(),
        ].where((date) => !date.isAfter(now)).toList()..sort();
        final first = dates.isEmpty ? now : dates.first;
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

  void _updateComparison(DateTime start, DateTime end) {
    final range = _comparisonRange(start, end);
    final store = _dataStore;

    if (range == null || store == null) {
      _previous = null;
      return;
    }

    final totals = store.activityTotals(range.start, range.end);
    _previous = (
      range: range,
      seconds: totals.seconds,
      pages: totals.pages.floor(),
      completed: _completedBooks(range.start, range.end).length,
      days: totals.days,
    );
  }

  BookStatistics allTimeBook(BookStatistics row) {
    final range = _getDateRangeForPeriod(StatsPeriod.allTime);
    final totals = _dataStore!.activityTotals(range.start, range.end, bookId: row.id);
    return BookStatistics(row.id, row.book, totals);
  }

  List<StatisticsActivity> bookChart(BookStatistics row, {required bool allTime}) {
    final range = row.totals.range;
    final days = range.end.difference(range.start).inDays;
    final size = switch (days) {
      <= 60 => StatisticsBucketSize.day,
      <= 366 * 5 => StatisticsBucketSize.month,
      _ => StatisticsBucketSize.year,
    };

    return _generateActivityData(book: row, lifetimeSize: allTime ? size : null);
  }

  void _updateDataForPeriod() {
    final range = _getDateRangeForPeriod();
    _periodTotals = _dataStore?.activityTotals(range.start, range.end);
    _patterns = null;
    _updateComparison(range.start, range.end);
    _bookStats = _periodTotals == null
        ? []
        : readingByBook(_dataStore!, _periodTotals!, _completedBooks(range.start, range.end));

    final now = _now();
    final qualified = _dataStore?.activityTotals(DateTime.utc(1900), now.toUtc()).qualifiedDays.toList() ?? [];
    qualified.sort();
    var best = 0;
    var run = 0;
    DateTime? previous;

    for (final day in qualified) {
      run = previous != null && GoalCalendar.nextDay(previous, GoalCalendar.systemTimezone) == day ? run + 1 : 1;

      if (run > best) {
        best = run;
      }

      previous = day;
    }

    final days = qualified.toSet();
    var cursor = GoalCalendar.midnight(now, GoalCalendar.systemTimezone);

    if (!days.contains(cursor)) {
      cursor = GoalCalendar.dayOffset(cursor, -1, GoalCalendar.systemTimezone);
    }

    var current = 0;

    while (days.contains(cursor)) {
      current++;
      cursor = GoalCalendar.dayOffset(cursor, -1, GoalCalendar.systemTimezone);
    }

    final local = GoalCalendar.local(now, GoalCalendar.systemTimezone);

    _streak = ReadingStreak(
      currentStreak: current,
      bestStreak: best,
      daysThisMonth: qualified.where((date) {
        final day = GoalCalendar.local(date, GoalCalendar.systemTimezone);
        return day.year == local.year && day.month == local.month;
      }).length,
      totalDaysInMonth: DateTime(local.year, local.month + 1, 0).day,
    );

    _readingTimeData = _generateActivityData();
    _pagesReadData = _readingTimeData;
  }

  List<StatisticsActivity> _generateActivityData({BookStatistics? book, StatisticsBucketSize? lifetimeSize}) {
    final store = _dataStore;

    if (store == null) {
      return [];
    }

    final range = lifetimeSize == null
        ? _getChartDateRange()
        : (start: book!.totals.range.start.toLocal(), end: book.totals.range.end.toLocal());
    final elapsedEnd = book?.totals.range.end.toLocal() ?? _getDateRangeForPeriod().end;
    final size = lifetimeSize ?? bucketSize;
    final activities = <StatisticsActivity>[];
    var cursor = range.start;

    while (cursor.isBefore(range.end)) {
      final boundary = switch (size) {
        StatisticsBucketSize.day => DateTime(cursor.year, cursor.month, cursor.day + 1),
        StatisticsBucketSize.month => DateTime(cursor.year, cursor.month + 1),
        StatisticsBucketSize.year => DateTime(cursor.year + 1),
      };

      final end = boundary.isAfter(range.end) ? range.end : boundary;
      final dataEnd = end.isAfter(elapsedEnd) ? elapsedEnd : end;
      GoalProgress? totals;

      if (cursor.isBefore(dataEnd)) {
        totals = book == null
            ? store.activityTotals(cursor, dataEnd)
            : projectGoal(book.totals.goal, book.totals.activities, dataEnd, period: GoalRange(cursor, dataEnd));
      }

      activities.add(
        StatisticsActivity(
          date: cursor,
          endDate: end,
          seconds: totals?.seconds ?? 0,
          pages: totals?.pages ?? 0,
          bucketSize: size,
          booksRead: book == null && cursor.isBefore(dataEnd) ? _completedBooks(cursor, dataEnd).toList() : const [],
        ),
      );

      cursor = end;
    }

    return activities;
  }

  String _formatShortDate(DateTime date) {
    return '${date.day}/${date.month}/${date.year}';
  }
}
