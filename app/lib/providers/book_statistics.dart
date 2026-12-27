import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';

String statisticsTime(int seconds) => seconds < 60 ? '${seconds}s' : formatDuration(seconds ~/ 60);

class BookStatistics {
  BookStatistics(this.id, this.book, this.totals)
    : sessions = groupReadingActivities(totals.activities.where((entry) => entry.kind == 'reading'));

  final String id;
  final Book? book;
  final GoalProgress totals;
  final List<ReadingActivity> sessions;

  String get title => book?.title ?? totals.activities.first.bookTitle;
  String get genre => book?.genre ?? 'Unspecified';
  String get timeLabel => totals.seconds == 0 ? '—' : statisticsTime(totals.seconds);
  String get pagesLabel => totals.pages == 0 ? '—' : '${totals.estimated ? '≈' : ''}${totals.pages.floor()}';

  DateTime? get firstRead {
    if (sessions.isEmpty) {
      return null;
    }

    final first = sessions.last.startTime;
    return (first.isBefore(totals.range.start) ? totals.range.start : first).toLocal();
  }

  DateTime? get lastRead {
    if (sessions.isEmpty) {
      return null;
    }

    final end = sessions.map((session) => session.endTime).reduce((left, right) => left.isAfter(right) ? left : right);
    final limit = totals.range.end.subtract(const Duration(microseconds: 1));
    return (end.isAfter(limit) ? limit : end).toLocal();
  }
}

/// Partition credited records once so each projection only scans its own book.
/// Completion-only titles can predate the reading ledger.
List<BookStatistics> readingByBook(DataStore store, GoalProgress period, Set<String> completed) {
  final groups = <String, List<ReadingActivity>>{for (final id in completed) id: []};

  for (final entry in period.activities) {
    groups.putIfAbsent(entry.bookId, () => []).add(entry);
  }

  return [
    for (final group in groups.entries)
      BookStatistics(
        group.key,
        store.getBook(group.key),
        projectGoal(period.goal, group.value, period.range.end, period: period.range),
      ),
  ];
}

enum BreakdownMetric {
  books('Books'),
  time('Time'),
  pages('Pages');

  const BreakdownMetric(this.label);
  final String label;

  double value(BookStatistics row) => switch (this) {
    books => 1,
    time => row.totals.seconds.toDouble(),
    pages => row.totals.pages,
  };

  String format(double value) => this == time ? statisticsTime(value.round()) : '${value.floor()}';
}

class ReadingGroup {
  ReadingGroup(this.label);
  final String label;
  final List<BookStatistics> books = [];

  double value(BreakdownMetric metric) => books.fold(0.0, (total, book) => total + metric.value(book));
}

List<ReadingGroup> groupBooks(List<BookStatistics> books, String Function(BookStatistics) category) {
  final groups = <String, ReadingGroup>{};

  for (final row in books) {
    final label = category(row);
    groups.putIfAbsent(label, () => ReadingGroup(label)).books.add(row);
  }

  return groups.values.toList();
}
