import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/shelf.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/providers/statistics_provider.dart';

ReadingActivity _read(String id, DateTime start, DateTime end, {String book = 'a', int pages = 0}) => ReadingActivity(
  id: id,
  bookId: book,
  bookTitle: book,
  startTime: start.toUtc(),
  endTime: end.toUtc(),
  createdAt: end.toUtc(),
  pages: pages,
  source: start == end ? 'manual' : 'reader',
);

StatisticsProvider _overview(DataStore store, DateTime now) {
  final stats = StatisticsProvider(now: () => now)..attach(store);
  addTearDown(stats.dispose);
  return stats;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('book dates use the earliest start and distinguish midnight page logs from interval ends', () async {
    final store = DataStore()..loadData();
    addTearDown(store.dispose);
    final first = DateTime(2026, 12, 21, 23, 55);
    final midnight = DateTime(2026, 12, 22);
    final last = DateTime(2026, 12, 23);

    await store.commitTracking(
      activities: [
        _read('overnight', first, DateTime(2026, 12, 22, 0, 10)),
        _read('nested', midnight, DateTime(2026, 12, 22, 0, 5)),
        _read('until-midnight', DateTime(2026, 12, 22, 23, 55), last, pages: 2),
        _read('page-log', last, last, pages: 3),
      ],
    );

    final stats = _overview(store, DateTime(2026, 12, 23, 12));
    expect(stats.totalReadingSeconds, 1200);
    expect(stats.readingTimeData.take(3).map((day) => day.seconds), [300, 900, 0]);
    expect(stats.readingTimeData.take(3).map((day) => day.pages), [0, 2, 3]);
    expect(stats.bookStats.single.firstRead, first);
    expect(stats.bookStats.single.lastRead, last);

    stats.setCustomDateRange(midnight, midnight);
    final row = stats.bookStats.single;
    expect(row.firstRead, midnight);
    expect(row.lastRead!.day, 22);
    expect(row.totals.pages, 2);
    expect(row.totals.seconds, 900);
  });

  test('February comparisons stop at the last valid day and honor later corrections', () async {
    final store = DataStore()..loadData();
    addTearDown(store.dispose);
    final leapDay = DateTime(2024, 2, 29);
    final march = DateTime(2024, 3);
    final invalid = _read('reversed', leapDay, DateTime(2024, 2, 29, 0, 10), pages: 9);

    await store.commitTracking(
      activities: [
        _read('previous-february', DateTime(2023, 2, 28, 23, 55), DateTime(2023, 3), pages: 5),
        _read('previous-march', DateTime(2023, 3), DateTime(2023, 3, 1, 0, 10), pages: 20),
        _read('february', DateTime(2024, 2, 29, 23, 55), march, pages: 3),
        _read('march', march, DateTime(2024, 3, 1, 0, 4), pages: 1),
        invalid,
        store.reversalFor(invalid, at: DateTime(2024, 3, 2)),
      ],
    );

    final stats = _overview(store, DateTime(2024, 2, 29, 23, 59))..setPeriod(StatsPeriod.year);
    expect(stats.previous!.range.end, DateTime(2023, 3));
    expect(stats.previous!.pages, 5);
    expect(stats.previous!.seconds, 300);

    final marchStats = _overview(store, DateTime(2024, 3, 31, 12))..setPeriod(StatsPeriod.month);
    expect(marchStats.previous!.range.start, DateTime(2024, 2));
    expect(marchStats.previous!.range.end, march);
    expect(marchStats.previous!.seconds, 300);
    expect(marchStats.previous!.pages, 3);
    expect(marchStats.pagesRead, 1);
    expect(marchStats.daysRead, 0);
    expect(marchStats.previous!.days, 1);
  });

  test('the current day excludes future records and credits only elapsed time', () async {
    final now = DateTime(2026, 12, 21, 12);
    final later = now.add(const Duration(hours: 1));
    final store = DataStore()
      ..loadData(
        books: [
          Book(id: 'legacy', title: 'Book', author: 'A', addedAt: now, completedAt: later),
        ],
      );
    addTearDown(store.dispose);

    await store.commitTracking(
      activities: [
        _read('crossing-now', DateTime(2026, 12, 21, 11, 58), DateTime(2026, 12, 21, 12, 10), pages: 3),
        _read('later', DateTime(2026, 12, 21, 13), DateTime(2026, 12, 21, 14), book: 'b', pages: 40),
        ReadingActivity(
          id: 'finished',
          bookId: 'b',
          bookTitle: 'B',
          startTime: later,
          endTime: later,
          createdAt: later,
          kind: 'completion',
        ),
      ],
    );

    final stats = _overview(store, now);
    expect(stats.totalReadingSeconds, 120);
    expect(stats.totalBooks, 0);
    expect(stats.readingTimeData.first.booksRead, isEmpty);
    expect(stats.pagesRead, 0);
    expect(stats.daysRead, 0);
    expect(stats.bookStats.single.id, 'a');
    expect(stats.bookStats.single.totals.seconds, 120);
    expect(stats.readingTimeData.first.seconds, 120);
    expect(stats.patterns.timeOfDay.reduce((a, b) => a + b), 120);
  });

  test('each book counts once per author and shelf, including the unspecified groups', () async {
    final now = DateTime(2026, 12, 21, 12);
    final store = DataStore()
      ..loadData(
        books: [
          Book(
            id: 'a',
            title: 'Collected writing',
            author: 'M. Writer',
            coAuthors: const ['E. Author', ' M. Writer ', ''],
            customMetadata: const {'genre': ' Essays '},
            fileFormat: BookFormat.epub,
            addedAt: now,
          ),
          Book(id: 'b', title: 'Anonymous', author: ' ', isPhysical: true, addedAt: now),
        ],
        shelves: [
          for (final name in ['Short reads', 'Classics']) Shelf(id: name, name: name, createdAt: now, updatedAt: now),
        ],
      );
    addTearDown(store.dispose);
    await store.addBookToShelf('a', 'Short reads');
    await store.addBookToShelf('a', 'Classics');

    await store.commitTracking(
      activities: [
        _read('first', DateTime(2026, 12, 21, 9), DateTime(2026, 12, 21, 9, 5), pages: 8),
        _read('second', DateTime(2026, 12, 21, 10), DateTime(2026, 12, 21, 10, 4), book: 'b', pages: 3),
      ],
    );

    final stats = _overview(store, now);
    final labels = {
      ReadingCategory.author: ['M. Writer', 'E. Author', 'Unspecified'],
      ReadingCategory.shelf: ['Short reads', 'Classics', 'No shelf'],
      ReadingCategory.genre: ['Essays', 'Unspecified'],
      ReadingCategory.format: ['EPUB', 'Physical'],
    };

    for (final category in ReadingCategory.values) {
      final names = labels[category]!;
      final pages = stats.readingGroups(category, BreakdownMetric.pages);
      expect(pages.total, 11);
      expect(pages.overlaps, names.length > 2);
      expect(pages.groups.map((group) => group.label), unorderedEquals(names));
      expect(stats.readingGroups(category, BreakdownMetric.books).total, 2);
      expect(stats.readingGroups(category, BreakdownMetric.time).total, 540);

      for (final group in pages.groups) {
        final row = stats.booksForGroup(group).single;
        expect(row.id, group.label == names.last ? 'b' : 'a');
        expect(group.value, row.totals.pages);
      }
    }
  });

  for (final (shortfall, seconds, days) in [(0, 300, 1), (1, 299, 0)]) {
    test('fractional sessions totaling five minutes less $shortfall microseconds credit $days reading days', () async {
      final store = DataStore()..loadData();
      addTearDown(store.dispose);
      final noon = DateTime(2026, 12, 21, 12);

      await store.commitTracking(
        activities: [
          _read(
            'first',
            noon.add(const Duration(milliseconds: 2)),
            noon.add(const Duration(minutes: 3, milliseconds: 1)),
          ),
          _read(
            'second',
            noon.add(const Duration(minutes: 8)),
            noon.add(Duration(minutes: 10, microseconds: 1000 - shortfall)),
          ),
        ],
      );

      final stats = _overview(store, noon.add(const Duration(hours: 1)));
      expect(stats.totalReadingSeconds, seconds);
      expect(stats.readingTimeData.first.seconds, seconds);
      expect(stats.daysRead, days);
      expect(stats.streak.currentStreak, days);
      final totals = stats.bookStats.single.totals;
      final goal = projectGoal(
        totals.goal.copyWith(targetValue: 5),
        totals.activities,
        totals.elapsedEnd,
        collectContributions: true,
      );
      expect(goal.value, seconds ~/ 60);
      expect(goal.secondsForDay(goal.activities, goal.range), seconds);
    });
  }

  test('a partial page stays visible across totals, book details and breakdowns', () async {
    final now = DateTime(2026, 12, 21, 12);
    final store = DataStore()
      ..loadData(
        books: [
          Book(id: 'a', title: 'Book', author: 'A', addedAt: now),
          Book(id: 'b', title: 'Other', author: 'B', coAuthors: const ['C'], addedAt: now),
        ],
      );
    addTearDown(store.dispose);
    await store.commitTracking(
      activities: [
        ReadingActivity(
          id: 'partial',
          bookId: 'a',
          bookTitle: 'Book',
          startTime: now.subtract(const Duration(minutes: 1)),
          endTime: now,
          createdAt: now,
          coverage: const [PageCoverage(key: 'chapter', start: 0, end: 0.4, pagesPerUnit: 1)],
        ),
        _read('no-pages', now.subtract(const Duration(minutes: 2)), now, book: 'b'),
      ],
    );
    final stats = _overview(store, now);
    expect(stats.pagesReadLabel, '<1');
    expect(stats.bookStats.singleWhere((book) => book.id == 'a').pagesLabel, '<1');
    final authors = stats.readingGroups(ReadingCategory.author, BreakdownMetric.pages);
    expect(authors.overlaps, isFalse);
    expect(authors.groups.single.label, 'A');
    expect(BreakdownMetric.pages.format(authors.total), '<1 page');
  });

  test('the lifetime chart and book use calendar days at the 60-day boundary', () async {
    final store = DataStore()..loadData();
    addTearDown(store.dispose);
    final first = DateTime(2026, 2, 1, 10);
    final second = DateTime(2026, 2, 2, 10);

    await store.commitTracking(
      activities: [
        _read('first', first, first.add(const Duration(minutes: 5))),
        _read('second', second, second.add(const Duration(minutes: 6)), book: 'b'),
      ],
    );

    final stats = _overview(store, DateTime(2026, 4, 2, 12))..setPeriod(StatsPeriod.allTime);
    expect(stats.periodDays, 61);
    expect(stats.bucketSize, StatisticsBucketSize.month);
    final earlier = await stats.allTimeBook(stats.bookStats.singleWhere((book) => book.id == 'a'));
    final later = await stats.allTimeBook(stats.bookStats.singleWhere((book) => book.id == 'b'));
    final monthly = stats.bookChart(earlier, allTime: true);
    expect(monthly.length, 3);
    expect(monthly.map((item) => item.date), stats.readingTimeData.map((item) => item.date));
    final direct = stats.bookStats.singleWhere((book) => book.id == 'b');
    expect(direct.totals.range.start, later.totals.range.start);
    final daily = stats.bookChart(later, allTime: true);
    expect(daily.length, 60);
    expect(daily.first.date, DateTime(2026, 2, 2));
    expect(daily.first.seconds, 360);
  });
}
