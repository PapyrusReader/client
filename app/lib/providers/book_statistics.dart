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

  String get title => book?.title ?? totals.activities.firstOrNull?.bookTitle ?? 'Removed book';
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

  late final DateTime? lastRead = _lastRead();

  DateTime? _lastRead() {
    if (sessions.isEmpty) {
      return null;
    }

    final end = sessions.map((session) => session.endTime).reduce((left, right) => left.isAfter(right) ? left : right);
    final last = end.isAfter(totals.range.end) ? totals.range.end : end;
    return (last.isAfter(firstRead!) ? last.subtract(const Duration(microseconds: 1)) : last).toLocal();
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

  String format(num value) {
    final count = value.floor();
    return switch (this) {
      books => '$count ${count == 1 ? 'book' : 'books'}',
      time => statisticsTime(value.round()),
      pages => '$count ${count == 1 ? 'page' : 'pages'}',
    };
  }
}

class ReadingGroup {
  ReadingGroup(this.label);
  final String label;
  final List<BookStatistics> books = [];

  double value(BreakdownMetric metric) => books.fold(0.0, (total, book) => total + metric.value(book));
}

enum ReadingCategory {
  genre('Genre'),
  author('Author'),
  format('Format'),
  shelf('Shelf');

  const ReadingCategory(this.label);
  final String label;

  Iterable<String> labels(BookStatistics row, DataStore store) {
    final book = row.book;

    switch (this) {
      case genre:
        return [row.genre];
      case author:
        final authors = {book?.author.trim() ?? '', ...?book?.coAuthors.map((name) => name.trim())}..remove('');
        return authors.isEmpty ? ['Unspecified'] : authors;
      case format:
        return [book?.formatLabel ?? 'Unknown'];
      case shelf:
        final shelves = store
            .getShelfIdsForBook(row.id)
            .map((id) => store.getShelf(id)?.name)
            .whereType<String>()
            .toSet();
        return shelves.isEmpty ? ['No shelf'] : shelves;
    }
  }
}

List<ReadingGroup> groupBooks(List<BookStatistics> books, ReadingCategory category, DataStore store) {
  final groups = <String, ReadingGroup>{};

  for (final row in books) {
    for (final label in category.labels(row, store)) {
      groups.putIfAbsent(label, () => ReadingGroup(label)).books.add(row);
    }
  }

  return groups.values.toList();
}
