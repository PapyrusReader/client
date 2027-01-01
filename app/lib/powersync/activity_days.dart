import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;
import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/activity_groups.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/goals/reading_activity_calendar.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/powersync/activity_index.dart';
import 'package:powersync/powersync.dart';
import 'package:sqlite_async/sqlite_async.dart';

typedef _Span = (int, int);

/// Only full, unfiltered days can use these projections. Details, partial days
/// and scoped goal calculations always retain access to the original records.
class ActivityDays {
  ActivityDays(this.database, this.cutoff, this.checkActive, this.load);

  final PowerSyncDatabase database;
  final DateTime? cutoff;
  final void Function() checkActive;
  final Future<List<ReadingActivity>> Function(GoalRange) load;

  static final _running = Expando<Future<void>>();

  static final _pending = Expando<(ActivityDays, String)>();

  // An ordinary checkpoint dirties only the affected days. Let that small
  // refresh finish before asking SQLite to union a lifetime of intervals.
  Future<void> waitForChanges(String zone) async {
    final active = _running[database];
    if (active == null) return;
    final published = await database.getOptional(
      'SELECT 1 FROM activity_calendar WHERE zone=? AND cutoff IS ?',
      [zone, cutoff?.microsecondsSinceEpoch],
    );
    if (published != null) {
      try {
        await active;
      } catch (_) {
        // The read transaction checks cache validity and falls back to the ledger.
        checkActive();
      }
    }
  }

  Future<void> refresh(String zone) {
    _pending[database] = (this, zone);
    final active = _running[database];
    if (active != null) return active;

    return _running[database] = _drain();
  }

  Future<void> _drain() async {
    try {
      while (_pending[database] != null) {
        final (history, zone) = _pending[database]!;
        _pending[database] = null;
        await history._update(zone);
      }
    } finally {
      _running[database] = null;
    }
  }

  Future<({bool rebuild, int revision, int generation, List<Map<String, Object?>> rows})> _changes(String zone) =>
      database.readTransaction((tx) async {
        final meta = await tx.get('SELECT * FROM activity_calendar');
        final reset = cutoff?.microsecondsSinceEpoch;
        final rebuild = meta['zone'] != zone || meta['cutoff'] != reset;
        final rows = rebuild
            ? await tx.getAll(
                '''
                SELECT ${activityDaySql('t0')} day,${activityDaySql('max(t1)')} last FROM effective_activity
                WHERE t0 IS NOT NULL AND t1>? GROUP BY day ORDER BY day
              ''',
                [reset ?? -8640000000000000],
              )
            : await tx.getAll('SELECT day,last FROM activity_dirty ORDER BY day');
        return (rebuild: rebuild, revision: meta['revision'] as int, generation: meta['generation'] as int, rows: rows);
      });

  Future<void> _update(String zone) async {
    checkActive();
    final state = await _changes(zone);
    if (!state.rebuild && state.rows.isEmpty) return;
    // Clearing or restoring this library invalidates even an in-flight batch.
    Future<bool> current(SqliteWriteContext tx) async {
      checkActive();
      return (await tx.get('SELECT generation FROM activity_calendar'))['generation'] == state.generation;
    }

    if (state.rebuild) {
      await database.writeTransaction((tx) async {
        await tx.execute('DELETE FROM activity_days');
        await tx.execute('UPDATE activity_calendar SET zone=NULL');
      });
    }

    // Work in bounded batches. Until the revision is published, reads fall
    // through to the indexed history and can never see a partially built year.
    final calendar = _ActivityCalendar(zone);
    for (final range in calendar.batches(calendar.windowsFor(state.rows))) {
      checkActive();
      final days = await _calculate(calendar, range);
      checkActive();
      await database.writeTransaction((tx) async {
        if (!await current(tx)) return;
        await _replaceDays(tx, range, days);
      });
    }

    checkActive();
    await database.writeTransaction((tx) async {
      if (!await current(tx)) return;
      // Keep days touched during a long rebuild dirty until the next pass.
      // New checkpoints must never force a second full history rebuild.
      await tx.execute('UPDATE activity_calendar SET zone=?,cutoff=?', [zone, cutoff?.microsecondsSinceEpoch]);
      await tx.execute('DELETE FROM activity_dirty WHERE revision<=?', [state.revision]);
      if (await tx.getOptional('SELECT 1 FROM activity_dirty LIMIT 1') != null) {
        _pending[database] ??= (this, zone);
      }
    });
  }

  Future<void> _replaceDays(SqliteWriteContext tx, GoalRange range, List<List<Object?>> days) async {
    await tx.execute('DELETE FROM activity_days WHERE day >= ? AND day < ?', [
      range.start.microsecondsSinceEpoch,
      range.end.microsecondsSinceEpoch,
    ]);
    if (days.isNotEmpty) await tx.executeBatch('INSERT INTO activity_days VALUES (?,?,?,?,?,?)', days);
  }

  Future<List<List<Object?>>> _calculate(_ActivityCalendar calendar, GoalRange range) async {
    final entries = await load(range);
    final input = (range: range, entries: entries);
    return entries.length > 200 ? compute(calendar.summarize, input) : calendar.summarize(input);
  }

  Future<bool> available(SqliteReadContext tx, String zone, DateTime now) async {
    final row = await tx.getOptional(
      """
      SELECT 1 FROM activity_calendar WHERE zone=? AND cutoff IS ? AND
        NOT EXISTS(SELECT 1 FROM activity_dirty) AND NOT EXISTS(SELECT 1 FROM activity_index WHERE t1>?)
    """,
      [zone, cutoff?.microsecondsSinceEpoch, now.microsecondsSinceEpoch],
    );
    return row != null;
  }

  bool accepts(ActivityQuery query) =>
      query.kind == 'all' &&
      query.shelf == null &&
      query.topic == null &&
      query.selected == null &&
      query.bookId == null &&
      GoalCalendar.midnight(query.range.start, query.timezone).isAtSameMomentAs(query.range.start) &&
      GoalCalendar.midnight(query.range.end, query.timezone).isAtSameMomentAs(query.range.end);

  Future<ActivityPage> page(SqliteReadContext tx, ActivityQuery query, int index) async {
    final rows = await tx.getAll(
      r"""
      SELECT day,value,count(*) OVER () total FROM activity_days,json_each(groups_json)
      WHERE day>=? AND day<? ORDER BY day DESC,json_extract(value,'$.last') DESC,json_extract(value,'$.book')
      LIMIT ? OFFSET ?
    """,
      [
        query.range.start.microsecondsSinceEpoch,
        query.range.end.microsecondsSinceEpoch,
        activityPageSize,
        index * activityPageSize,
      ],
    );
    return (
      total: rows.isEmpty ? 0 : rows.first['total'] as int,
      rows: [
        for (final row in rows) _row(row['day'] as int, jsonDecode(row['value'] as String) as Map<String, dynamic>),
      ],
    );
  }

  ActivityHeader _row(int day, Map<String, dynamic> row) => (
    day: _instant(day),
    bookId: row['book'] as String,
    title: row['title'] as String,
    first: _instant(row['first'] as int),
    last: _instant(row['last'] as int),
    completed: row['completed'] as bool,
    multiple: (row['sessions'] as int) > 1,
  );

  Future<Map<DateTime, int>> daily(SqliteReadContext tx) async => {
    for (final row in await tx.getAll('SELECT day,micros FROM activity_days'))
      _instant(row['day'] as int): row['micros'] as int,
  };

  Future<ActivitySummary> summary(SqliteReadContext tx, ActivityQuery query) async {
    final dailyTimes = await daily(tx);
    final current = GoalCalendar.local(query.now, query.timezone).year;
    final years = {
      current,
      query.year,
      for (final day in dailyTimes.keys) GoalCalendar.local(day, query.timezone).year,
    };
    final rows = await tx.getAll('SELECT micros,pages,completions FROM activity_days WHERE day>=? AND day<?', [
      query.range.start.microsecondsSinceEpoch,
      query.range.end.microsecondsSinceEpoch,
    ]);
    return (
      seconds: rows.fold<int>(0, (sum, row) => sum + (row['micros'] as int)) ~/ 1000000,
      pages: normalizePageCount(rows.fold<double>(0, (sum, row) => sum + (row['pages'] as num))).floor(),
      finishedBooks: {for (final row in rows) ...jsonDecode(row['completions'] as String) as List}.length,
      years: years.where((year) => year <= current).toList()..sort((a, b) => b.compareTo(a)),
      calendar: {
        for (final entry in dailyTimes.entries)
          if (query.yearRange.contains(entry.key))
            entry.key: ReadingActivityDay(seconds: entry.value ~/ 1000000, hasActivity: true),
      },
    );
  }
}

DateTime _instant(int us) => DateTime.fromMicrosecondsSinceEpoch(us, isUtc: true);

/// Contains only the time zone, so a worker can calculate summaries without
/// capturing the database or any profile state.
class _ActivityCalendar {
  _ActivityCalendar(this.zone);
  final String zone;
  static const _day = Duration.microsecondsPerDay;
  List<_Span> windowsFor(List<Map<String, Object?>> rows) {
    final windows = <_Span>[];
    for (final row in rows) {
      final lo = GoalCalendar.midnight(_instant((row['day'] as int) * _day), zone).microsecondsSinceEpoch;
      final hi = GoalCalendar.nextDay(_instant(((row['last'] as int) + 1) * _day - 1), zone).microsecondsSinceEpoch;
      if (windows.isNotEmpty && windows.last.$2 >= lo) {
        if (hi > windows.last.$2) windows.last = (windows.last.$1, hi);
      } else {
        windows.add((lo, hi));
      }
    }

    return windows;
  }

  Iterable<GoalRange> batches(List<_Span> windows) sync* {
    for (final (start, stop) in windows) {
      var left = _instant(start);
      while (left.microsecondsSinceEpoch < stop) {
        final next = GoalCalendar.dayOffset(left, 21, zone);
        final right = next.microsecondsSinceEpoch > stop ? _instant(stop) : next;
        yield GoalRange(left, right);
        left = right;
      }
    }
  }

  List<List<Object?>> summarize(({GoalRange range, List<ReadingActivity> entries}) input) {
    final days = <DateTime, List<List<ReadingActivity>>>{};
    for (final (day, items) in groupActivityDays(input.entries, zone, input.range)) {
      days.putIfAbsent(day, () => []).add(items);
    }
    return [
      for (final day in days.entries) _dayRow(day.key, day.value),
    ];
  }

  List<Object?> _dayRow(DateTime day, List<List<ReadingActivity>> groups) {
    final end = GoalCalendar.nextDay(day, zone);
    final entries = groups.expand((row) => row).toList();
    final totals = projectReadingTotals(entries, day, end, timezone: zone);
    final micros = unionMicroseconds(totals.activityIntervals.values.expand((row) => row).toList());
    final finished = {
      for (final row in entries)
        if (row.kind == 'completion') row.bookId,
    };
    return [
      day.microsecondsSinceEpoch,
      end.microsecondsSinceEpoch,
      micros,
      totals.pages,
      jsonEncode(finished.toList()),
      jsonEncode([for (final group in groups) _header(group)]),
    ];
  }

  Map<String, Object> _header(List<ReadingActivity> rows) {
    return {
      'book': rows.first.bookId,
      'title': rows.map((entry) => entry.bookTitle).reduce((a, b) => a.compareTo(b) > 0 ? a : b),
      'first': rows.map((entry) => entry.startTime.microsecondsSinceEpoch).reduce((a, b) => a < b ? a : b),
      'last': rows.first.endTime.microsecondsSinceEpoch,
      'completed': rows.any((entry) => entry.kind == 'completion'),
      'sessions': dailyBookSessions(rows).length,
    };
  }
}
