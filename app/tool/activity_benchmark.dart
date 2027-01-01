import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/providers/statistics_overview.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/powersync/activity_history.dart';
import 'package:papyrus/powersync/activity_index.dart';
import 'package:papyrus/powersync/reader_intervals.dart';
import 'package:papyrus/powersync/papyrus_schema.dart';
import 'package:powersync/powersync.dart';
import 'package:uuid/uuid.dart';

// Run with tools/flutter test tool/activity_benchmark.dart from app using
// the workspace wrapper. Pass --dart-define=LEGACY=true for ten-second rows.
// Add --dart-define=COLD=true to index an existing ten-year library at once.
void main() {
  const cold = bool.fromEnvironment('COLD');
  const legacy = bool.fromEnvironment('LEGACY');
  test('local history scaling', () async {
    final dir = await Directory.systemTemp.createTemp('measure-papyrus-');

    addTearDown(() => dir.delete(recursive: true));
    final db = PowerSyncDatabase(path: '${dir.path}/measure.db', schema: papyrusGuestSchema);
    await db.initialize();
    addTearDown(db.close);
    final fixture = _HistoryFixture(db);
    for (var day = 1; day <= 3652; day++) {
      await fixture.addDay(day, legacy: legacy);
      if (![30, 365, 1826, 3652].contains(day)) continue;
      if (cold && day != 3652) continue;
      await fixture.measureDay(day, cold: cold);
    }
  }, timeout: const Timeout(Duration(minutes: 25)));
}

class _HistoryFixture {
  _HistoryFixture(this.db);

  final PowerSyncDatabase db;
  late final index = ActivityIndex(db);
  late final repo = LocalActivityHistory(db, null, () {});
  final end = DateTime.utc(2027, 1, 1);
  String id() => const Uuid().v4();
  late final device = id(), shelf = id();
  var raw = 0;
  late String book;
  var count = 0;

  Future<void> addDay(int day, {required bool legacy}) async {
    if (day % 10 == 1) book = id();
    final session = id();
    final start = end.subtract(Duration(days: day)).add(const Duration(hours: 12));
    final samples = <ReadingActivity>[];
    for (var i = 0; i < 180; i++) {
      final t = start.add(Duration(seconds: i * 10));
      final stop = t.add(const Duration(seconds: 10));
      final p = (10 - day % 10) % 10 * 30 + i ~/ 6;
      final row = ReadingActivity(
        id: id(),
        bookId: book,
        bookTitle: 'A short example novel',
        source: 'reader',
        deviceId: device,
        shelfIds: [shelf],
        sessionId: session,
        startTime: t,
        endTime: stop,
        createdAt: stop,
        coverage: [
          PageCoverage(key: PageCoverage.bookKey(book), start: p / 300, end: (p + 1) / 300, pagesPerUnit: 300),
        ],
      );
      samples.add(row);
    }
    final records = legacy
        ? samples
        : await db.writeTransaction((tx) => ReaderIntervals.checkpoint(tx, session, samples, finish: true));
    final batch = <String>[];
    for (final record in records) {
      final payload = jsonEncode(record.toJson());
      raw += utf8.encode(payload).length;
      batch.add(payload);
    }
    await db.execute(
      r"""INSERT INTO reading_activities(id,payload,created_at,updated_at)
      SELECT json_extract(value,'$.id'), value, json_extract(value,'$.created_at'), json_extract(value,'$.created_at') FROM json_each(?)""",
      [jsonEncode(batch)],
    );
    count += records.length;
  }

  Future<void> measureDay(int day, {required bool cold}) async {
    final week = GoalRange(end.subtract(const Duration(days: 7)), end);
    final year = GoalRange(DateTime.utc(2026, 1, 1), end);
    final query = (
      year: 2026,
      yearRange: year,
      range: year,
      timezone: 'UTC',
      now: end.subtract(const Duration(seconds: 1)),
      kind: 'all',
      bookId: null,
      selected: null,
      shelf: null,
      topic: null,
    );
    if (cold) {
      final open = Stopwatch()..start();
      await index.install();
      final snapshot = await db.readTransaction(repo.index);
      expect(snapshot.books, hasLength(366));
      debugPrintSynchronously('first library index read ms=${open.elapsedMilliseconds}');
    }
    final backfill = Stopwatch()..start();
    await index.prepare();
    debugPrintSynchronously('backfill ms=${backfill.elapsedMilliseconds}');
    final build = Stopwatch()..start();
    await repo.days.refresh('UTC');
    expect(await db.readTransaction((tx) => repo.days.available(tx, 'UTC', end)), isTrue);
    debugPrintSynchronously('materialization ms=${build.elapsedMilliseconds}');
    final size = await db.get('select page_count*page_size as bytes from pragma_page_count, pragma_page_size');
    debugPrintSynchronously('days=$day rows=$count payload=$raw file=${size["bytes"]}');
    Future<void> measure(String name, Future<int> Function() work) async {
      final s = Stopwatch()..start();
      final rows = await work();
      debugPrintSynchronously('days=$day $name returned=$rows ms=${s.elapsedMilliseconds}');
    }

    await measure('index', () async => (await db.readTransaction(repo.index)).books.length);
    await measure('7days', () async => (await repo.entries(range: week)).length);
    await measure('weekOverview', () async {
      final previous = GoalRange(week.start.subtract(const Duration(days: 7)), week.start);
      final entries = await repo.entries(range: GoalRange(previous.start, week.end));
      final result = calculateOverview((
        allTime: false,
        ledger: entries,
        legacyCompletions: <String, DateTime>{},
        timezone: 'UTC',
        now: end,
        start: week.start,
        end: end,
        chartEnd: end,
        size: StatisticsBucketSize.day,
        previous: previous,
        streak: null,
      ));
      expect(result.period.seconds, 12600);
      return result.period.seconds;
    });
    await measure('page1in2026', () async => (await repo.page(query, 0)).rows.length);
    await measure('summary', () async => (await repo.summary(query)).seconds);
    expect((await repo.summary(query)).seconds, day.clamp(1, 365) * 1800);
    expect((await repo.entries(range: week)).length, 7 * (count ~/ day));
    expect((await repo.page(query, 0)).rows.length, 10);
  }
}
