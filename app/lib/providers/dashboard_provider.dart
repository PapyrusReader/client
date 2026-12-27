import 'package:flutter/foundation.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/daily_activity.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';

/// Provider for dashboard state management.
/// Uses DataStore as the single source of truth.
class DashboardProvider extends ChangeNotifier {
  DataStore? _dataStore;
  int _revision = 0;
  List<ReadingActivity>? _period;
  int? _lifetimeMinutes;

  // Loading state
  bool _isLoading = false;
  String? _error;

  // Activity period (for desktop toggle)
  ActivityPeriod _activityPeriod = ActivityPeriod.week;

  // Week/month offset for navigation (0 = current, -1 = previous, etc.)
  int _weekOffset = 0;
  int _monthOffset = 0;

  // Cached activity data (recalculated on demand)
  List<DailyActivity> _weeklyActivity = [];

  /// Attach to a DataStore instance.
  void attach(DataStore? dataStore) {
    if (_dataStore != dataStore) {
      _dataStore?.removeListener(_onDataStoreChanged);
      _period = null;
      _weeklyActivity = [];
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
    return _dataStore!.storedGoals
        .map((goal) => projectGoal(goal, entries, now).projected)
        .where((goal) => goal.isActive && !goal.isArchived && goal.endDate.isAfter(now))
        .toList();
  }

  List<DailyActivity> get weeklyActivity => _weeklyActivity;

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

  /// Total book count from DataStore.
  int get totalBooks => _dataStore?.bookCount ?? 0;

  /// Total shelf count from DataStore.
  int get totalShelves => _dataStore?.shelfCount ?? 0;

  /// Total tag count from DataStore.
  int get totalTopics => _dataStore?.tags.length ?? 0;

  /// Total reading minutes from all sessions.
  int get totalReadingMinutes {
    if (_dataStore == null) {
      return 0;
    }

    return _lifetimeMinutes ?? _dataStore!.activityTotals(DateTime.utc(1900), DateTime.now().toUtc()).seconds ~/ 60;
  }

  ActivityPeriod get activityPeriod => _activityPeriod;

  /// Time-based greeting message.
  String get greeting {
    final hour = DateTime.now().hour;

    if (hour < 12) {
      return 'Good morning';
    }

    if (hour < 17) {
      return 'Good afternoon';
    }

    return 'Good evening';
  }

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

  /// Total reading time formatted for quick stats.
  String get totalReadingLabel {
    final hours = totalReadingMinutes ~/ 60;

    if (hours == 0) {
      return '${totalReadingMinutes}m';
    }

    return '${hours}h';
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
    if (refresh) _lifetimeMinutes = null;
    if (store == null || !store.isLoaded) {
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
      _period = null;
      _weeklyActivity = _generateActivityFromSessions(start, count);
      return;
    }

    try {
      await _loadHistory(store, start, now, revision);
      if (revision != _revision) return;
      _weeklyActivity = _generateActivityFromSessions(start, count);
    } catch (_) {
      if (revision != _revision) return;
      _period = null;
      _weeklyActivity = [];
      _error = 'Unable to load reading history.';
    }
    notifyListeners();
  }

  Future<void> _loadHistory(DataStore store, DateTime start, DateTime now, int revision) async {
    final history = store.history!;
    final earliest = store.storedGoals
        .where((goal) => !goal.isArchived)
        .map((goal) => GoalCalendar.currentPeriod(goal, now).start)
        .fold(start, (first, date) => date.isBefore(first) ? date : first);
    final end = DateTime(now.year, now.month, now.day + 1);
    if (_lifetimeMinutes == null) {
      final daily = await history.dailyMicroseconds(GoalCalendar.systemTimezone, now);
      if (revision != _revision) return;
      _lifetimeMinutes = daily.values.fold<int>(0, (sum, v) => sum + v) ~/ Duration.microsecondsPerMinute;
    }
    final entries = await history.entries(range: GoalRange(earliest, end));
    if (revision == _revision) _period = entries;
  }

  List<DailyActivity> _generateActivityFromSessions(DateTime start, int count) {
    return List.generate(count, (i) {
      final day = DateTime(start.year, start.month, start.day + i);
      final end = DateTime(day.year, day.month, day.day + 1);
      final totals = _totals(day, end);

      return DailyActivity(
        date: day,
        readingMinutes: totals.seconds ~/ 60,
        pagesRead: totals.pages.floor(),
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
