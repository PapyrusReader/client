import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/powersync/activity_history.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/powersync/library_database.dart';
import 'package:papyrus/powersync/papyrus_schema.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/providers/goals_provider.dart';
import 'package:papyrus/providers/statistics_activity.dart';
import 'package:powersync/powersync.dart';

import 'powersync_service_test.dart' show OfflineConnector;

final now = DateTime.utc(2026, 12, 25);
final time = DateTime.utc(2026, 12, 21, 10);

Future<LibraryDatabase> _openLibrary() async {
  final dir = await Directory.systemTemp.createTemp('papyrus-activity');
  addTearDown(() => dir.delete(recursive: true));
  final db = PowerSyncDatabase(path: '${dir.path}/activity.db', schema: papyrusAccountSchema);
  await db.initialize();
  addTearDown(db.close);
  return LibraryDatabase(db, () async {}, profileId: 'owner');
}

ActivityQuery _berlinQuery(String kind) {
  final year = GoalCalendar.calendarPeriod(GoalPeriod.yearly, now, 'Europe/Berlin');
  return (
    year: 2026,
    yearRange: year,
    range: year,
    timezone: 'Europe/Berlin',
    now: now,
    kind: kind,
    bookId: null,
    selected: null,
    shelf: null,
    topic: null,
  );
}

ReadingActivity entry(String id, DateTime end, {String? book, String? undo}) => ReadingActivity(
  id: id,
  bookId: book ?? id,
  bookTitle: id,
  startTime: end.subtract(const Duration(minutes: 2)),
  endTime: end,
  createdAt: end,
  source: 'reader',
  kind: undo == null ? 'reading' : 'reversal',
  correctionOf: undo,
  pages: 1,
);

Future<DataStore> _offlineStore(List<ReadingActivity> ledger) async {
  final dir = await Directory.systemTemp.createTemp('papyrus-activity-local');
  addTearDown(() => dir.delete(recursive: true));
  final service = PapyrusPowerSyncService(
    connectorFactory: OfflineConnector.new,
    connectAuthenticated: false,
    pathResolver: (mode, profile, user) async => '${dir.path}/local.db',
  );
  addTearDown(service.close);
  await service.activateGuest();
  final book = Book(id: 'a', title: 'Alpha', author: 'Author', addedAt: now);
  await service.upsert(book);
  await service.trackingRepository.commitTracking(activities: ledger);
  await service.watchLibraryIndex().firstWhere((s) => s.activities.any((a) => a.id == 'done'));
  final store = DataStore(bookRepository: service);
  addTearDown(store.dispose);
  await store.waitUntilLoaded();
  return store;
}

List<ReadingActivity> _offlineLedger() => [
  for (var i = 0; i < 3; i++)
    ReadingActivity(
      id: 'id$i',
      bookId: 'a',
      bookTitle: 'Alpha',
      createdAt: time,
      startTime: time,
      endTime: time.add(Duration(minutes: i + 1)),
      source: 'reader',
      shelfIds: const ['saved'],
      coverage: const [PageCoverage(key: 'p', start: 0, end: 1, pagesPerUnit: 3)],
    ),
  ReadingActivity(
    id: 'done',
    bookId: 'a',
    bookTitle: 'Alpha',
    createdAt: time,
    startTime: time,
    endTime: time,
    kind: 'completion',
  ),
];

ActivityQuery filter(String kind, {Set<String>? ids, ReadingGoal? goal}) {
  final year = GoalCalendar.calendarPeriod(GoalPeriod.yearly, now, 'UTC');
  final range = GoalRange(DateTime.utc(2026, 12, 21), DateTime.utc(2026, 12, 22));
  return (
    year: 2026,
    yearRange: year,
    range: range,
    timezone: 'UTC',
    now: now,
    kind: kind,
    bookId: 'a',
    selected: goal,
    shelf: ids,
    topic: {'a'},
  );
}

void main() {
  test('pre-1970 manual activity stays on the same day after caching and correction', () async {
    final library = await _openLibrary();
    final day = DateTime.utc(1969, 12, 31);
    final end = day.add(const Duration(hours: 12));
    final range = GoalRange(day, DateTime.utc(1970));
    final query = (
      year: 1969,
      yearRange: range,
      range: range,
      timezone: 'UTC',
      now: now,
      kind: 'all',
      bookId: null,
      selected: null,
      shelf: null,
      topic: null,
    );
    await library.commitTracking(
      activities: [
        ReadingActivity(
          id: 'early',
          bookId: 'a',
          bookTitle: 'Book',
          startTime: end.subtract(const Duration(minutes: 10)),
          endTime: end,
          createdAt: now,
          pages: 3,
        ),
      ],
    );
    final history = (await library.snapshot(indexed: true)).history! as LocalActivityHistory;
    expect((await history.page(query, 0)).rows.single.day, day);
    await history.refresh('UTC');
    expect((await history.summary(query)).seconds, 600);
    await library.commitTracking(
      activities: [entry('undo', now, book: 'a', undo: 'early')],
    );
    await history.refresh('UTC');
    expect((await history.page(query, 0)).rows, isEmpty);
  });

  test('an interrupted index upgrade opens the original library and resumes with live writes', () async {
    final library = await _openLibrary();
    await library.enableTracking();
    await library.commitTracking(activities: [entry('old', time)]);
    final first = await library.snapshot(indexed: true);
    expect(first.readBookIds, {'old'});
    final db = library.database;
    expect((await db.get('SELECT cursor FROM activity_calendar'))['cursor'], 0);
    await library.commitTracking(activities: [entry('new', now)]);
    final reopened = LibraryDatabase(db, () async {}, profileId: 'owner');
    final snapshot = await reopened.snapshot(indexed: true);
    final history = snapshot.history! as LocalActivityHistory;
    expect(snapshot.readBookIds, {'old', 'new'});
    await history.refresh('UTC');
    expect((await history.entries()).map((e) => e.id), unorderedEquals(['old', 'new']));
    expect((await db.get('SELECT cursor FROM activity_calendar'))['cursor'], isNull);
    expect((await reopened.snapshot(indexed: true)).readBookIds, snapshot.readBookIds);
    expect(await db.getAll('SELECT * FROM ps_crud'), hasLength(2));
  });

  test('reader drafts survive restart and seal exactly once without downtime', () async {
    final library = await _openLibrary();
    await library.enableTracking(compactActivity: true);
    final db = library.database;
    final start = DateTime.utc(2026, 3, 29, 0, 58);
    ReadingActivity sample(int i) {
      final at = start.add(Duration(seconds: i * 10));
      final stop = at.add(const Duration(seconds: 10));
      return ReadingActivity(
        id: 'part-$i',
        bookId: 'a',
        bookTitle: 'A',
        startTime: at,
        endTime: stop,
        createdAt: stop,
        sessionId: 's',
        source: 'reader',
        coverage: [
          PageCoverage(key: 'page-${i ~/ 6}', start: 0, end: 1, pagesPerUnit: 1),
        ],
      );
    }

    final history = (await library.snapshot(indexed: true)).history! as LocalActivityHistory;
    final query = _berlinQuery('all');
    for (var i = 0; i < 30; i++) {
      await library.commitTracking(activities: [sample(i)], readerSessionId: 's');
      if (i == 10) {
        expect(await db.getAll('SELECT * FROM ps_crud'), isEmpty);
        expect((await history.entries()).single.seconds, 110);
      }
    }

    final sealed = (await history.entries()).single;
    expect(sealed.id, 'part-0');
    expect(sealed.coverage.length, 5);
    expect(sealed.seconds, 300);
    expect(sealed.coverage.first.creditOffsets.last, 240000000);
    expect(await db.getAll('SELECT * FROM tracking_staging'), isEmpty);
    final range = GoalRange(start.add(const Duration(seconds: 45)), start.add(const Duration(seconds: 105)));
    final clipped = projectReadingTotals([sealed], range.start, range.end, timezone: 'UTC');
    expect(clipped.pages, 2);
    expect(clipped.seconds, 60);
    await history.refresh(query.timezone);
    final summary = await history.summary(query);
    expect(summary.pages, 5);
    expect(summary.seconds, 300);
    expect((await history.page(query, 0)).rows.single.multiple, isFalse);

    await library.commitTracking(activities: [sample(30)], readerSessionId: 's');
    expect((await history.summary(query)).pages, 6);
    final recovered = LibraryDatabase(db, () async {}, profileId: 'owner');
    await recovered.recoverReaderIntervals();
    await recovered.enableTracking(compactActivity: true);
    await recovered.finishReaderIntervals();
    expect((await history.entries()).map((e) => e.seconds), unorderedEquals([300, 10]));
    expect(await db.getAll('SELECT * FROM ps_crud'), hasLength(2));
    await history.refresh(query.timezone);
    expect((await history.summary(query)).seconds, 310);

    await recovered.commitTracking(
      activities: [entry('undo', now, book: 'a', undo: sealed.id)],
    );
    await history.refresh(query.timezone);
    final corrected = await history.summary(query);
    expect(corrected.seconds, 10);
    expect(corrected.pages, 1);
    expect((await history.sessions(query, (await history.page(query, 0)).rows.single)).single.id, 'part-30');
  });

  test('cached history follows changes to staging, timezone, reset and old corrections', () async {
    final library = await _openLibrary();
    final ledger = _offlineLedger();
    await library.commitTracking(activities: ledger);
    final query = _berlinQuery('all');
    final history = (await library.snapshot(indexed: true)).history! as LocalActivityHistory;
    final direct = await history.summary(query);
    final before = await history.page(query, 0);
    await history.refresh(query.timezone);
    expect((await history.page(query, 0)).rows, before.rows);
    expect((await history.summary(query)).seconds, direct.seconds);
    await library.enableTracking();
    await history.refresh('UTC');
    await library.commitTracking(statisticsResetAt: time.add(const Duration(minutes: 2)));
    final reset = (await library.snapshot(indexed: true)).history! as LocalActivityHistory;
    await reset.refresh(query.timezone);
    expect((await reset.summary(query)).seconds, 60);
    await library.database.execute("DELETE FROM reading_activities WHERE id='id2'");
    await reset.refresh(query.timezone);
    expect((await reset.page(query, 0)).rows, isEmpty);
  });

  test('a malformed timestamp does not hide valid history when a book is removed', () async {
    final library = await _openLibrary();
    final book = Book(id: 'a', title: 'Alpha', author: 'Author', addedAt: time);
    await library.commitTracking(
      book: book,
      activities: [entry('valid', now, book: book.id)],
    );

    for (final (index, value) in [null, 42, 'invalid'].indexed) {
      await library.database.execute('INSERT INTO reading_activities (id, payload) VALUES (?, ?)', [
        'invalid-$index',
        jsonEncode({'book_id': book.id, 'end_time': value}),
      ]);
    }

    await library.delete('books', book.id);
    final retained = await library.database.get('SELECT last_read_at FROM local_removed_books WHERE id = ?', [book.id]);
    expect(retained['last_read_at'], now.toIso8601String());
  });

  test('local history pages by book and civil day and reads details separately', () async {
    final library = await _openLibrary();
    final query = _berlinQuery('all');
    final date = DateTime.utc(2026, 3, 29, 1, 1);
    await library.commitTracking(
      activities: [
        for (var i = 0; i < 11; i++) entry('r$i', date),
        entry('again', date.add(const Duration(hours: 1)), book: 'r0'),
        entry('before', date),
        entry('undo', now, undo: 'before', book: 'before'),
        entry('midnight', DateTime.utc(2026, 3, 29, 22, 1)),
      ],
    );
    final snapshot = await library.snapshot(indexed: true);
    expect(snapshot.activities, isEmpty);
    final history = snapshot.history!;
    final first = await history.page(query, 0);
    final last = await history.page(query, 1);
    expect(first.total, 13);
    expect(first.rows.length, 10);
    expect(last.rows.length, 3);
    final header = first.rows.singleWhere((r) => r.bookId == 'r0');
    expect(header.multiple, isTrue);
    expect((await history.sessions(query, header)).map((r) => r.id), ['again', 'r0']);
    final summary = await history.summary(query);
    expect(summary.seconds, 360);
    expect(summary.pages, 13);
    expect(summary.calendar.values.map((d) => d.seconds), unorderedEquals([300, 60]));
    expect((await history.dailyMicroseconds('Europe/Berlin', now)).length, 2);
    expect((await history.entries(bookId: 'r0')).length, 2);
    expect((await history.recentSessions(8)).length, 8);
    await library.enableTracking();
    final promoted = (await library.snapshot(indexed: true)).history!;
    expect((await promoted.page(query, 1)).rows, last.rows);
    await library.commitTracking(statisticsResetAt: date.subtract(const Duration(seconds: 60)));
    final reset = (await library.snapshot(indexed: true)).history!;
    expect((await reset.summary(query)).seconds, 300);
    expect((await reset.sessions(query, header)).last.startTime, date.subtract(const Duration(seconds: 60)));
    library.active = false;
    await expectLater(history.page(query, 0), throwsStateError);
  });

  test('activity years respect midnight and show the years of corrected entries', () async {
    final library = await _openLibrary();
    await library.enableTracking();
    final promoted = (await library.snapshot(indexed: true)).history!;
    final newYear = DateTime.utc(2024, 12, 31, 23);
    final old = [
      entry('overnight', newYear.add(const Duration(minutes: 1))),
      entry('until-midnight', DateTime.utc(2021, 12, 31, 23)),
      entry('original', DateTime.utc(2022, 1, 2)),
      entry('reversal', now, undo: 'original', book: 'original'),
    ];
    await library.commitTracking(activities: old);
    for (final kind in ['all', 'corrected']) {
      final years = _berlinQuery(kind);
      final expected = kind == 'all' ? [2026, 2025, 2024, 2021] : [2026, 2022];
      expect((await promoted.summary(years)).years, expected);
      expect(calculateActivity((ledger: old, query: years)).summary.years, expected);
    }
  });

  test('offline history filters match in-memory totals and group counts', () async {
    final ledger = _offlineLedger();
    final store = await _offlineStore(ledger);
    expect(store.readingActivities.map((a) => a.id), ['done']);
    expect(store.hasHistory('a'), isTrue);
    final goal = ReadingGoal(
      id: 'g',
      type: GoalType.minutes,
      targetValue: 1,
      period: GoalPeriod.daily,
      createdAt: time,
      startDate: time,
      endDate: now,
      scope: GoalScope.shelf,
      scopeId: 'saved',
    );
    for (final query in [
      filter('all'),
      filter('reader', goal: goal),
      filter('manual'),
      filter('completed'),
      filter('all', ids: {}),
    ]) {
      final expected = calculateActivity((query: query, ledger: ledger));
      final actual = await store.history!.summary(query);
      expect(actual.pages, expected.summary.pages);
      expect(actual.seconds, expected.summary.seconds);
      expect(actual.finishedBooks, expected.summary.finishedBooks);
      expect((await store.history!.page(query, 0)).total, expected.groups.length);
    }
  });

  test('offline store pages history and edits only the chosen records', () async {
    final ledger = _offlineLedger();
    final store = await _offlineStore(ledger);
    final goals = GoalsProvider(now: () => now, watchClock: false, loadProgress: false)..attach(store);
    addTearDown(goals.dispose);
    await goals.reverseActivity(ledger.first);
    final corrected = await store.history!.page(filter('corrected'), 0);
    expect((await store.history!.sessions(filter('corrected'), corrected.rows.single)).single.id, 'id0');
    expect((await store.history!.entries()).map((e) => e.id), unorderedEquals(['done', 'id1', 'id2']));

    await store.commitTracking(statisticsResetAt: time.add(const Duration(minutes: 2)));
    expect((await store.history!.entries()).single.id, 'id2');
    expect(store.readingActivities, isEmpty);
    await store.deleteBookAndWait('a');
    expect(store.bookForHistory('a')?.author, 'Author');
    await store.commitTracking(statisticsResetAt: time.add(const Duration(minutes: 3)));
    expect(await store.history!.entries(), isEmpty);
    expect(store.hasHistory('a'), isFalse);
    expect(store.bookForHistory('a'), isNull);
  });
}
