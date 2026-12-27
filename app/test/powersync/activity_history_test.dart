import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/goal_calendar.dart';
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

void main() {
  test('local history pages by book and civil day and reads details separately', () async {
    final dir = await Directory.systemTemp.createTemp('papyrus-activity');
    addTearDown(() => dir.delete(recursive: true));
    final db = PowerSyncDatabase(path: '${dir.path}/activity.db', schema: papyrusAccountSchema);
    await db.initialize();
    addTearDown(db.close);
    final library = LibraryDatabase(db, () async {}, profileId: 'owner');
    final now = DateTime.utc(2026, 12, 25);
    final year = GoalCalendar.calendarPeriod(GoalPeriod.yearly, now, 'Europe/Berlin');
    final ActivityQuery query = (
      year: 2026,
      yearRange: year,
      range: year,
      timezone: 'Europe/Berlin',
      now: now,
      kind: 'all',
      bookId: null,
      selected: null,
      shelf: null,
      topic: null,
    );
    final date = DateTime.utc(2026, 3, 29, 1, 1);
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
    final newYear = DateTime.utc(2024, 12, 31, 23);
    final old = [
      entry('overnight', newYear.add(const Duration(minutes: 1))),
      entry('until-midnight', DateTime.utc(2021, 12, 31, 23)),
      entry('original', DateTime.utc(2022, 1, 2)),
      entry('reversal', now, undo: 'original', book: 'original'),
    ];
    await library.commitTracking(activities: old);
    for (final kind in ['all', 'corrected']) {
      final ActivityQuery years = (
        year: 2026,
        yearRange: year,
        range: year,
        timezone: query.timezone,
        now: now,
        kind: kind,
        bookId: null,
        selected: null,
        shelf: null,
        topic: null,
      );
      final expected = kind == 'all' ? [2026, 2025, 2024, 2021] : [2026, 2022];
      expect((await promoted.summary(years)).years, expected);
      expect(calculateActivity((ledger: old, query: years)).summary.years, expected);
    }
    await library.commitTracking(statisticsResetAt: date.subtract(const Duration(seconds: 60)));
    final reset = (await library.snapshot(indexed: true)).history!;
    expect((await reset.summary(query)).seconds, 300);
    expect((await reset.sessions(query, header)).last.startTime, date.subtract(const Duration(seconds: 60)));
    library.active = false;
    await expectLater(history.page(query, 0), throwsStateError);
  });

  test('offline store pages history and edits only the chosen records', () async {
    final dir = await Directory.systemTemp.createTemp('papyrus-activity-local');
    addTearDown(() => dir.delete(recursive: true));
    final service = PapyrusPowerSyncService(
      connectorFactory: OfflineConnector.new,
      connectAuthenticated: false,
      pathResolver: (mode, profile, user) async => '${dir.path}/local.db',
    );
    addTearDown(service.close);
    await service.activateGuest();
    final now = DateTime.utc(2026, 12, 25);
    final book = Book(id: 'a', title: 'Alpha', author: 'Author', addedAt: now);
    await service.upsert(book);
    final time = DateTime.utc(2026, 12, 21, 10);
    final ledger = [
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
    await service.trackingRepository.commitTracking(activities: ledger);
    await service.watchLibraryIndex().firstWhere((s) => s.activities.any((a) => a.id == 'done'));
    final store = DataStore(bookRepository: service);
    addTearDown(store.dispose);
    await store.waitUntilLoaded();
    expect(store.readingActivities.map((a) => a.id), ['done']);
    expect(store.hasHistory('a'), isTrue);
    final year = GoalCalendar.calendarPeriod(GoalPeriod.yearly, now, 'UTC');
    final range = GoalRange(DateTime.utc(2026, 12, 21), DateTime.utc(2026, 12, 22));
    ActivityQuery filter(String kind, {Set<String>? ids, ReadingGoal? goal}) => (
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
