import 'package:intl/intl.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/models/daily_activity.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_streak.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/providers/reading_patterns.dart';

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

typedef OverviewInput = ({
  bool allTime,
  List<ReadingActivity> ledger,
  Map<String, DateTime> legacyCompletions,
  String timezone,
  DateTime now,
  DateTime start,
  DateTime end,
  DateTime chartEnd,
  StatisticsBucketSize size,
  GoalRange? previous,
  ReadingStreak? streak,
});

typedef OverviewResult = ({
  GoalProgress period,
  ReadingPatterns patterns,
  PreviousPeriod? previous,
  int completed,
  List<BookReadingTotals> books,
  ReadingStreak streak,
  List<StatisticsActivity> chart,
});

/// Only plain reading data crosses the isolate boundary. Book metadata stays in the library.
OverviewResult calculateOverview(OverviewInput input) {
  final entries = effectiveActivities(input.ledger);
  final tracked = {
    for (final entry in input.ledger)
      if (entry.kind == 'completion') entry.bookId,
  };
  final completions = [
    for (final entry in entries)
      if (entry.kind == 'completion') (entry.bookId, entry.endTime),
    for (final book in input.legacyCompletions.entries)
      if (!tracked.contains(book.key)) (book.key, book.value),
  ];

  Set<String> completed(DateTime start, DateTime end) => {
    for (final (id, date) in completions)
      if (!date.isBefore(start) && date.isBefore(end) && !date.isAfter(input.now)) id,
  };

  // Resolve corrections globally, then sort and project only entries that
  // can contribute time or an end-point credit inside this period.
  GoalProgress totals(DateTime start, DateTime end) => projectReadingTotals(
    [
      for (final entry in entries)
        if (!entry.endTime.isBefore(start) && (entry.startTime.isBefore(end) || entry.endTime.isBefore(end))) entry,
    ],
    start,
    end,
    timezone: input.timezone,
    now: input.now,
  );

  PreviousPeriod? previous;
  final comparison = input.previous;

  if (comparison != null) {
    final prior = totals(comparison.start, comparison.end);
    previous = (
      range: comparison,
      seconds: prior.seconds,
      pages: prior.pages.floor(),
      completed: completed(comparison.start, comparison.end).length,
      days: prior.days,
    );
  }

  final period = totals(input.start, input.end);
  final bookIds = completed(input.start, input.end);

  return (
    period: period,
    patterns: ReadingPatterns.fromPeriod(period),
    previous: previous,
    completed: bookIds.length,
    books: readingByBook(period, bookIds, allTime: input.allTime),
    streak:
        input.streak ??
        readingStreak(totals(DateTime.utc(1900), input.now.toUtc()).qualifiedDays, input.now, input.timezone),
    chart: readingChart(period, input.start, input.chartEnd, input.size, completed: completed),
  );
}

ReadingStreak readingStreak(Iterable<DateTime> daysRead, DateTime now, String timezone) {
  final qualified = daysRead.toList();
  qualified.sort();
  var best = 0;
  var run = 0;
  DateTime? previous;

  for (final day in qualified) {
    run = previous != null && GoalCalendar.nextDay(previous, timezone) == day ? run + 1 : 1;

    if (run > best) {
      best = run;
    }

    previous = day;
  }

  final days = qualified.toSet();
  var cursor = GoalCalendar.midnight(now, timezone);

  if (!days.contains(cursor)) {
    cursor = GoalCalendar.dayOffset(cursor, -1, timezone);
  }

  var current = 0;

  while (days.contains(cursor)) {
    current++;
    cursor = GoalCalendar.dayOffset(cursor, -1, timezone);
  }

  final local = GoalCalendar.local(now, timezone);

  return ReadingStreak(
    currentStreak: current,
    bestStreak: best,
    daysThisMonth: qualified.where((date) {
      final day = GoalCalendar.local(date, timezone);
      return day.year == local.year && day.month == local.month;
    }).length,
    totalDaysInMonth: DateTime(local.year, local.month + 1, 0).day,
  );
}

/// Each bucket needs only the matching entries from the already resolved period.
List<StatisticsActivity> readingChart(
  GoalProgress period,
  DateTime start,
  DateTime endDate,
  StatisticsBucketSize size, {
  Set<String> Function(DateTime, DateTime)? completed,
}) {
  final periodEnd = period.range.end.toLocal();
  final activities = <StatisticsActivity>[];
  var cursor = start;

  while (cursor.isBefore(endDate)) {
    final boundary = switch (size) {
      StatisticsBucketSize.day => DateTime(cursor.year, cursor.month, cursor.day + 1),
      StatisticsBucketSize.month => DateTime(cursor.year, cursor.month + 1),
      StatisticsBucketSize.year => DateTime(cursor.year + 1),
    };

    final end = boundary.isAfter(endDate) ? endDate : boundary;
    final dataEnd = end.isAfter(periodEnd) ? periodEnd : end;
    GoalProgress? totals;

    if (cursor.isBefore(dataEnd)) {
      final entries = period.activities.where(
        (entry) => entry.startTime.isBefore(dataEnd) && !entry.endTime.isBefore(cursor),
      );
      totals = projectGoal(period.goal, entries, period.elapsedEnd, period: GoalRange(cursor, dataEnd));
    }

    activities.add(
      StatisticsActivity(
        date: cursor,
        endDate: end,
        seconds: totals?.seconds ?? 0,
        pages: totals?.pages ?? 0,
        bucketSize: size,
        booksRead: completed == null ? const [] : completed(cursor, dataEnd).toList(),
      ),
    );

    cursor = end;
  }

  return activities;
}
