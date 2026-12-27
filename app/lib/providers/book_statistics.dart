import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';

String statisticsTime(int seconds) => seconds < 60 ? '${seconds}s' : formatDuration(seconds ~/ 60);

String statisticsPages(num pages) => pages > 0 && pages < 1 ? '<1' : pages.floor().toString();

class BookStatistics {
  BookStatistics(this.id, this.book, this.totals, {required this.isRemoved, List<ReadingActivity>? sessions})
    : sessions = sessions ?? _sessions(totals);

  final String id;
  final Book? book;
  final bool isRemoved;
  String get authors => (book?.allAuthors ?? '').trim();
  final GoalProgress totals;
  final List<ReadingActivity> sessions;

  String get title => book?.title ?? totals.activities.firstOrNull?.bookTitle ?? 'Removed book';
  String get timeLabel => totals.seconds == 0 ? '—' : statisticsTime(totals.seconds);
  String get pagesLabel => totals.pages == 0 ? '—' : statisticsPages(totals.pages);

  String get readingSpeedLabel {
    if (totals.pages <= 0 || totals.seconds <= 0) {
      return '—';
    }

    final pagesPerHour = totals.pages * Duration.secondsPerHour / totals.seconds;
    return '${pagesPerHour.toStringAsFixed(1)} pages/hr';
  }

  late final _dates = _readingDates();
  DateTime? get firstRead => _dates.first;
  DateTime? get lastRead => _dates.last;

  ({DateTime? first, DateTime? last}) _readingDates() {
    DateTime? first;
    DateTime? last;

    for (final entry in totals.activities) {
      if (entry.kind != 'reading') continue;

      final start = entry.startTime.isBefore(totals.range.start) ? totals.range.start : entry.startTime;
      final end = entry.endTime.isAfter(totals.elapsedEnd) ? totals.elapsedEnd : entry.endTime;
      // Intervals end exclusively. A pages-only log belongs to its exact timestamp.
      final point = end.isAfter(start) ? end.subtract(const Duration(microseconds: 1)) : end;

      if (first == null || start.isBefore(first)) first = start;
      if (last == null || point.isAfter(last)) last = point;
    }

    return (first: first?.toLocal(), last: last?.toLocal());
  }
}

List<ReadingActivity> _sessions(GoalProgress totals) =>
    groupReadingActivities(totals.activities.where((entry) => entry.kind == 'reading'));

typedef BookReadingTotals = ({String id, GoalProgress totals, List<ReadingActivity> sessions});

GoalProgress lifetimeBookTotals(String id, List<ReadingActivity> entries, DateTime now, String timezone) {
  final today = now.toLocal();
  final start = entries.fold(
    today,
    (first, entry) => entry.startTime.isBefore(first) ? entry.startTime.toLocal() : first,
  );
  return projectReadingTotals(
    entries,
    DateTime(start.year, start.month, start.day),
    DateTime(today.year, today.month, today.day + 1),
    timezone: timezone,
    bookId: id,
    now: now,
  );
}

/// Partition credited records once so each projection only scans its own book.
/// Completion-only titles can predate the reading ledger.
List<BookReadingTotals> readingByBook(GoalProgress period, Set<String> completed, {required bool allTime}) {
  final groups = <String, List<ReadingActivity>>{for (final id in completed) id: []};

  for (final entry in period.activities) {
    groups.putIfAbsent(entry.bookId, () => []).add(entry);
  }

  return groups.entries.map((group) {
    final totals = allTime
        ? lifetimeBookTotals(group.key, group.value, period.elapsedEnd, period.goal.timezone)
        : projectGoal(period.goal, group.value, period.elapsedEnd, period: period.range);
    return (id: group.key, totals: totals, sessions: _sessions(totals));
  }).toList();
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
      pages => '${statisticsPages(value)} ${value > 0 && count <= 1 ? 'page' : 'pages'}',
    };
  }
}

class ReadingGroup {
  ReadingGroup(this.label);
  final String label;
  final List<String> bookIds = [];
  double value = 0;
}

enum ReadingCategory {
  genre('Genre'),
  author('Author'),
  format('Format'),
  shelf('Shelf');

  const ReadingCategory(this.label);
  final String label;

  Iterable<String> labels(Book book, DataStore store) {
    switch (this) {
      case genre:
        return [book.genre ?? 'Unspecified'];
      case author:
        final authors = {book.author.trim(), ...book.coAuthors.map((name) => name.trim())}..remove('');
        return authors.isEmpty ? ['Unspecified'] : authors;
      case format:
        return [book.formatLabel];
      case shelf:
        final shelves = store
            .getShelfIdsForBook(book.id)
            .map((id) => store.getShelf(id)?.name)
            .whereType<String>()
            .toSet();
        return shelves.isEmpty ? ['No shelf'] : shelves;
    }
  }
}

typedef ReadingDistribution = ({List<ReadingGroup> groups, double total, bool overlaps});

/// Counts reflect the library. Time and pages also include retained reading history.
ReadingDistribution groupBooks(
  DataStore store,
  List<BookStatistics> period,
  ReadingCategory category,
  BreakdownMetric metric,
) {
  final groups = <String, ReadingGroup>{};
  var total = 0.0;
  var overlaps = false;

  void add(Book book, double value) {
    if (value <= 0) return;
    final labels = category.labels(book, store);
    total += value;
    overlaps |= labels.length > 1;

    for (final label in labels) {
      final group = groups.putIfAbsent(label, () => ReadingGroup(label));
      group.bookIds.add(book.id);
      group.value += value;
    }
  }

  if (metric == BreakdownMetric.books) {
    for (final book in store.storedBooks) {
      add(book, 1);
    }
  } else {
    for (final row in period) {
      // A removed book has no current shelf membership.
      if (category == ReadingCategory.shelf && row.isRemoved) continue;
      final book = row.book;

      if (book != null) {
        add(book, metric.value(row));
      }
    }
  }

  final sorted = groups.values.toList()..sort((left, right) => right.value.compareTo(left.value));
  return (groups: sorted, total: total, overlaps: overlaps);
}
