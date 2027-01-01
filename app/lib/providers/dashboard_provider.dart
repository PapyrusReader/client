import 'package:flutter/foundation.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/providers/statistics_overview.dart';

typedef DashboardLibraryStats = ({int books, int shelves, int topics, String readingTime});

/// Provider for dashboard state management.
/// Uses DataStore as the single source of truth.
class DashboardProvider extends ChangeNotifier {
  DataStore? _dataStore;
  int _revision = 0;
  List<ReadingActivity>? _period;
  DashboardLibraryStats? _libraryStats;
  bool _needsLifetimeTotal = true;

  // Loading state
  bool _isLoading = false;
  String? _error;

  ActivityPeriod _activityPeriod = ActivityPeriod.week;

  // Week/month offset for navigation (0 = current, -1 = previous, etc.)
  int _weekOffset = 0;
  int _monthOffset = 0;

  // Cached activity data (recalculated on demand)
  List<StatisticsActivity> _weeklyActivity = [];

  /// Attach to a DataStore instance.
  void attach(DataStore? dataStore) {
    if (_dataStore != dataStore) {
      _dataStore?.removeListener(_onDataStoreChanged);
      _period = null;
      _weeklyActivity = [];
      _libraryStats = null;
      _dataStore = dataStore;
      _dataStore?.addListener(_onDataStoreChanged);
      _loadActivityData();
      notifyListeners();
    }
  }

  void _onDataStoreChanged() {
    _loadActivityData();
    notifyListeners();
  }

  @override
  void dispose() {
    _revision++;
    _dataStore?.removeListener(_onDataStoreChanged);
    _dataStore = null;
    super.dispose();
  }

  bool get isLoading => _isLoading;
  String? get error => _error;

  /// Get current book (most recently read with progress < 100%).
  Book? get currentBook {
    if (_dataStore == null) {
      return null;
    }

    final readingBooks =
        _dataStore!.books.where((book) => book.readingStatus == LibraryReadingStatus.inProgress).toList()
          ..sort((left, right) => (right.lastReadAt ?? DateTime(2000)).compareTo(left.lastReadAt ?? DateTime(2000)));

    return readingBooks.isNotEmpty ? readingBooks.first : null;
  }

  /// Get active reading goals from DataStore.
  List<ReadingGoal> get activeGoals {
    if (_dataStore == null) {
      return [];
    }

    final entries = _period;
    if (entries == null) return _dataStore!.activeGoals;
    final now = DateTime.now().toUtc();
    return _activeDefinitions(_dataStore!, now).map((goal) => projectGoal(goal, entries, now).projected).toList();
  }

  Iterable<ReadingGoal> _activeDefinitions(DataStore store, DateTime now) {
    return store.storedGoals.where(
      (goal) => goal.isActive && !goal.isArchived && GoalCalendar.currentPeriod(goal, now).end.isAfter(now),
    );
  }

  List<StatisticsActivity> get weeklyActivity => _weeklyActivity;

  int get periodSeconds => _weeklyActivity.fold(0, (total, day) => total + day.seconds);

  int get dailyAverageSeconds {
    final now = DateTime.now();
    final elapsed = _weeklyActivity.where((day) => !day.date.isAfter(now)).length;
    return elapsed == 0 ? 0 : (periodSeconds / elapsed).round();
  }

  /// Get recently added books (last 5).
  List<Book> get recentlyAdded {
    if (_dataStore == null) {
      return [];
    }

    final books = List<Book>.from(_dataStore!.books)..sort((left, right) => right.addedAt.compareTo(left.addedAt));
    return books.take(5).toList();
  }

  /// Today's reading minutes from reading sessions.
  int get todayReadingMinutes {
    if (_dataStore == null) {
      return 0;
    }

    final today = DateTime.now();
    final todayStart = DateTime(today.year, today.month, today.day);
    return _totals(todayStart, DateTime(today.year, today.month, today.day + 1)).seconds ~/ 60;
  }

  int get weekOffset => _weekOffset;
  int get monthOffset => _monthOffset;

  DashboardLibraryStats? get libraryStats => _libraryStats;

  DashboardLibraryStats _stats(DataStore store, int? seconds) => (
    books: store.bookCount,
    shelves: store.shelfCount,
    topics: store.tags.length,
    readingTime: seconds == null ? '—' : statisticsTime(seconds),
  );

  ActivityPeriod get activityPeriod => _activityPeriod;

  /// Whether there's a book currently being read.
  bool get hasCurrentBook => currentBook != null;

  /// Whether there are active reading goals.
  bool get hasActiveGoals => activeGoals.isNotEmpty;

  /// Today's reading time formatted.
  String get todayReadingLabel {
    final minutes = todayReadingMinutes;

    if (minutes == 0) {
      return '0 minutes';
    }

    if (minutes == 1) {
      return '1 minute';
    }

    if (minutes < 60) {
      return '$minutes minutes';
    }

    final hours = minutes ~/ 60;
    final mins = minutes % 60;

    if (mins == 0) {
      return hours == 1 ? '1 hour' : '$hours hours';
    }

    return '${hours}h ${mins}m';
  }

  /// Loads all dashboard data. With DataStore, this is mainly for loading state UX.
  Future<void> loadDashboardData() async {
    _isLoading = true;
    _error = null;
    notifyListeners();

    try {
      await _dataStore?.waitUntilLoaded();
      await _loadActivityData();
    } catch (error) {
      _error = 'Failed to load dashboard data: $error';
    } finally {
      _isLoading = false;
      if (_dataStore != null) notifyListeners();
    }
  }

  /// Sets the activity period (week/month).
  void setActivityPeriod(ActivityPeriod period) {
    if (_activityPeriod != period) {
      _activityPeriod = period;
      // Reset offset when switching periods
      _weekOffset = 0;
      _monthOffset = 0;
      _loadActivityData(refresh: false);
      notifyListeners();
    }
  }

  /// Navigate to previous week/month.
  void goToPreviousPeriod() {
    if (_activityPeriod == ActivityPeriod.week) {
      _weekOffset--;
    } else {
      _monthOffset--;
    }

    _loadActivityData(refresh: false);
    notifyListeners();
  }

  /// Navigate to next week/month.
  void goToNextPeriod() {
    if (_activityPeriod == ActivityPeriod.week) {
      if (_weekOffset < 0) {
        _weekOffset++;
      }
    } else {
      if (_monthOffset < 0) {
        _monthOffset++;
      }
    }

    _loadActivityData(refresh: false);
    notifyListeners();
  }

  /// Whether we can navigate to the next period (can't go past current).
  bool get canGoToNextPeriod {
    if (_activityPeriod == ActivityPeriod.week) {
      return _weekOffset < 0;
    }

    return _monthOffset < 0;
  }

  /// Get the period label (e.g., "This week", "Jan 15-21", "December 2024").
  String get periodLabel {
    if (_activityPeriod == ActivityPeriod.week) {
      if (_weekOffset == 0) {
        return 'This week';
      }

      if (_weekOffset == -1) {
        return 'Last week';
      }

      return _getWeekRangeLabel(_weekOffset);
    } else {
      if (_monthOffset == 0) {
        return 'This month';
      }

      if (_monthOffset == -1) {
        return 'Last month';
      }

      return _getMonthLabel(_monthOffset);
    }
  }

  /// Refreshes dashboard data.
  Future<void> refresh() async {
    await loadDashboardData();
  }

  GoalProgress _totals(DateTime start, DateTime end) {
    final period = _period;
    if (period == null) return _dataStore!.activityTotals(start, end);
    return projectReadingTotals(
      period.where((entry) => entry.startTime.isBefore(end) && !entry.endTime.isBefore(start)).toList(),
      start,
      end,
      timezone: GoalCalendar.systemTimezone,
    );
  }

  Future<void> _loadActivityData({bool refresh = true}) async {
    final revision = ++_revision;
    final store = _dataStore;
    _error = null;

    if (refresh) {
      // Keep the last complete set visible while this library refreshes.
      _needsLifetimeTotal = true;
    } else {
      // Do not show the previous chart under the newly selected dates.
      _weeklyActivity = [];
    }

    if (store == null || !store.isLoaded) {
      _libraryStats = null;
      _period = null;
      _weeklyActivity = [];
      return;
    }

    final now = DateTime.now();

    final start = _activityPeriod == ActivityPeriod.week
        ? DateTime(now.year, now.month, now.day - now.weekday + 1 + _weekOffset * 7)
        : DateTime(now.year, now.month + _monthOffset);

    final count = _activityPeriod == ActivityPeriod.week ? 7 : DateTime(start.year, start.month + 1, 0).day;

    if (store.history == null) {
      _libraryStats = _stats(store, store.activityTotals(DateTime.utc(1900), now.toUtc()).seconds);
      _period = null;
      _weeklyActivity = _generateActivityFromSessions(start, count);
      return;
    }

    try {
      final viewed = GoalRange(start, DateTime(start.year, start.month, start.day + count));
      await _loadHistory(store, viewed, now, revision);

      if (revision != _revision) {
        return;
      }

      _weeklyActivity = _generateActivityFromSessions(start, count);
    } catch (_) {
      if (revision != _revision) {
        return;
      }

      _period = null;
      _weeklyActivity = [];
      _libraryStats ??= _stats(store, null);
      _error = 'Unable to load reading history.';
    }

    notifyListeners();
  }

  Future<void> _loadHistory(DataStore store, GoalRange viewed, DateTime now, int revision) async {
    final history = store.history!;
    final today = DateTime(now.year, now.month, now.day);
    final earliest = _activeDefinitions(store, now)
        .map((goal) => GoalCalendar.currentPeriod(goal, now).start)
        .fold(today, (first, date) => date.isBefore(first) ? date : first);
    final end = DateTime(now.year, now.month, now.day + 1);

    if (_needsLifetimeTotal) {
      await _loadLifetimeTotal(store, now, revision);
    }
    if (revision != _revision) return;

    // Keep today's totals and current goals available without loading the gap to a past chart.
    final split = viewed.end.isBefore(earliest);
    final start = split || earliest.isBefore(viewed.start) ? earliest : viewed.start;
    var entries = await history.entries(range: GoalRange(start, end));

    if (split && revision == _revision) {
      final chart = await history.entries(range: viewed);
      entries = {for (final entry in entries.followedBy(chart)) entry.id: entry}.values.toList();
    }

    if (revision == _revision) {
      _period = entries;
    }
  }

  Future<void> _loadLifetimeTotal(DataStore store, DateTime now, int revision) async {
    final daily = await store.history!.dailyMicroseconds(GoalCalendar.systemTimezone, now);
    if (revision != _revision) return;

    final seconds = daily.values.fold<int>(0, (sum, value) => sum + value) ~/ Duration.microsecondsPerSecond;
    _needsLifetimeTotal = false;
    _libraryStats = _stats(store, seconds);
    notifyListeners();
  }

  List<StatisticsActivity> _generateActivityFromSessions(DateTime start, int count) {
    return List.generate(count, (i) {
      final day = DateTime(start.year, start.month, start.day + i);
      final end = DateTime(day.year, day.month, day.day + 1);
      final totals = _totals(day, end);

      return StatisticsActivity(
        date: day,
        endDate: end,
        bucketSize: StatisticsBucketSize.day,
        seconds: totals.seconds,
        pages: totals.pages,
        booksRead: totals.activities
            .where((activity) => activity.kind == 'completion')
            .map((activity) => activity.bookId)
            .toSet()
            .toList(),
      );
    });
  }

  String _getWeekRangeLabel(int offset) {
    final now = DateTime.now();
    final weekStart = now.subtract(Duration(days: now.weekday - 1 + (-offset * 7)));
    final weekEnd = weekStart.add(const Duration(days: 6));
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

    if (weekStart.month == weekEnd.month) {
      return '${months[weekStart.month - 1]} ${weekStart.day}-${weekEnd.day}';
    }

    return '${months[weekStart.month - 1]} ${weekStart.day} - ${months[weekEnd.month - 1]} ${weekEnd.day}';
  }

  String _getMonthLabel(int offset) {
    final now = DateTime.now();
    var month = now.month + offset;
    var year = now.year;

    while (month <= 0) {
      month += 12;
      year--;
    }

    while (month > 12) {
      month -= 12;
      year++;
    }

    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];

    return '${months[month - 1]} $year';
  }
}

/// Activity period for chart display.
enum ActivityPeriod { week, month }
