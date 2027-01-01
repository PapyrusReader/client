import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;

import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/goals/reading_activity_calendar.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/powersync/activity_days.dart';
import 'package:papyrus/powersync/activity_index.dart';
import 'package:powersync/powersync.dart';
import 'package:sqlite_async/sqlite_async.dart';

// The staging overlay has the same precedence as the library snapshot, including deletions.
const _ledger = '''
  staged AS (
    SELECT row_id AS id, payload, deleted FROM tracking_staging WHERE table_name IN ('reading_activities','reader_draft')
  ),
  ledger AS (
    SELECT id, payload FROM reading_activities WHERE id NOT IN (SELECT id FROM staged)
    UNION ALL SELECT id, payload FROM staged WHERE deleted = 0
  )
''';

DateTime _instant(Object? micros) => DateTime.fromMicrosecondsSinceEpoch(micros as int, isUtc: true);

class _Query {
  _Query(DateTime? cutoff, {ActivityQuery? query, String? bookId, GoalRange? range, Set<String>? ids}) {
    final conditions = <String>[];
    void restrict(Iterable<String>? ids) {
      if (ids == null) return;
      conditions.add('book IN (SELECT value FROM json_each(?))');
      args.add(jsonEncode(ids.toList()));
    }

    args.add(cutoff?.microsecondsSinceEpoch ?? -8640000000000000);
    if (bookId != null) restrict([bookId]);
    if (query?.bookId != null) restrict([query!.bookId!]);
    restrict(query?.shelf);
    restrict(query?.topic);
    final goal = query?.selected;
    if (goal?.scope == GoalScope.book) restrict(goal!.selectedBookIds);
    if (goal?.scope == GoalScope.shelf) {
      conditions.add(r"? IN (SELECT value FROM json_each(payload, '$.shelf_ids'))");
      args.add(goal!.scopeId);
    }
    final corrected = query?.kind == 'corrected';
    final source = switch (query?.kind) {
      'reader' => "source = 'reader'",
      'manual' => "source != 'reader'",
      'completed' => "kind = 'completion'",
      _ => '1',
    };
    if (range != null) {
      conditions.add('t1 >= ? AND t0 < ? AND t1 <= ? + (SELECT max(t1-t0) FROM activity_index)');
      args.addAll([
        range.start.microsecondsSinceEpoch,
        range.end.microsecondsSinceEpoch,
        range.end.microsecondsSinceEpoch,
      ]);
    }

    if (ids != null) {
      conditions.add('id IN (SELECT value FROM json_each(?))');
      args.add(jsonEncode(ids.toList()));
    }

    sql =
        """
      WITH RECURSIVE bounds AS (SELECT ? AS cutoff),
      reversed AS (
        SELECT original FROM effective_activity,bounds
        WHERE original IS NOT NULL AND kind='reversal' AND t1 > cutoff
      ),
      filtered AS NOT MATERIALIZED (
        SELECT id, payload, book, kind, source, max(t0,cutoff) started,t1 ended,cutoff,
          t1 - (kind='reading' AND t0<t1) point,session,device
        FROM effective_activity,bounds
        WHERE t1>cutoff AND kind != 'reversal' AND $source AND
          id ${corrected ? 'IN' : 'NOT IN'} (SELECT original FROM reversed)
          ${conditions.isEmpty ? '' : 'AND ${conditions.join(" AND ")}'}
      )
    """;
  }

  final args = <Object?>[];
  late final String sql;
}

// Calendar days can have 23 or 25 hours. Use the same timezone boundaries
// as goals, independent of the database host's local time zone.
String _days(GoalRange range, String timezone) {
  int utcDay(int us) => (us - us % Duration.microsecondsPerDay) ~/ Duration.microsecondsPerDay;
  final values = <List<int>>[];
  var day = GoalCalendar.midnight(range.start, timezone);
  while (day.isBefore(range.end)) {
    final next = GoalCalendar.nextDay(day, timezone);
    final lo = (day.isBefore(range.start) ? range.start : day).microsecondsSinceEpoch;
    final hi = (next.isAfter(range.end) ? range.end : next).microsecondsSinceEpoch;
    for (var bin = utcDay(lo); bin <= utcDay(hi - 1); bin++) {
      values.add([day.microsecondsSinceEpoch, lo, hi, bin]);
    }
    day = next;
  }
  return jsonEncode(values);
}

// Match by UTC day first, then clip to the exact local boundary. A direct
// range join compares every activity with every calendar day.
final _calendar =
    """
  bins AS MATERIALIZED (
    SELECT json_extract(value,'\$[0]') day, json_extract(value,'\$[1]') lo,
      json_extract(value,'\$[2]') hi, json_extract(value,'\$[3]') bin
    FROM json_each(?)
  ),
  span AS (SELECT min(lo) start, max(hi) stop FROM bins),
  pieces AS (
    SELECT filtered.*, ${activityDaySql("max(CASE WHEN kind='reading' THEN started ELSE ended END,start)")} bin,
           ${activityDaySql('min(point,stop-1)')} last_bin
    FROM filtered, span WHERE point >= start AND (started < stop OR ended < stop)
    UNION ALL
    SELECT id,payload,book,kind,source,started,ended,cutoff,point,session,device,bin+1,last_bin FROM pieces WHERE bin < last_bin
  )
""";

final _dayJoin =
    """
  pieces JOIN bins USING(bin)
  WHERE ${activityDaySql("max(CASE WHEN kind='reading' THEN started ELSE ended END,lo)")} = bin AND $_overlap
""";

const _overlap = """
  ((kind = 'reading' AND started < ended AND started < hi AND ended > lo)
   OR (NOT (kind = 'reading' AND started < ended) AND ended >= lo AND ended < hi))
""";

class LocalActivityHistory implements ActivityRepository {
  LocalActivityHistory(this.database, this.cutoff, this.checkActive, {this.projection});

  final ActivityIndex? projection;

  final PowerSyncDatabase database;
  final DateTime? cutoff;
  final void Function() checkActive;
  late final days = ActivityDays(database, cutoff, checkActive, (range) => entries(range: range));

  Future<T> _read<T>(Future<T> Function(SqliteReadContext) load) async {
    checkActive();
    await projection?.prepare();
    final value = await database.readTransaction(load);
    checkActive();
    return value;
  }

  Future<void> refresh(String timezone) async {
    await projection?.prepare();
    await days.refresh(timezone);
  }

  Future<T> _calendarRead<T>(String zone, Future<T> Function(SqliteReadContext) load) async {
    checkActive();
    await days.waitForChanges(zone);
    return _read(load);
  }

  Future<List<ReadingActivity>> _entries(List<Map<String, Object?>> rows) {
    final input = (payloads: [for (final row in rows) row['payload'] as String], cutoff: cutoff);
    return rows.length < 200 ? Future.value(_decodeEntries(input)) : compute(_decodeEntries, input);
  }

  // Only explicit full-snapshot subscribers need raw entries, including
  // reversals and records before the statistics reset.
  Future<List<ReadingActivity>> rawLedger() => _read((tx) async {
    final rows = await tx.getAll('WITH $_ledger SELECT payload FROM ledger');
    return [
      for (final row in rows) ReadingActivity.fromJson(jsonDecode(row['payload'] as String) as Map<String, dynamic>),
    ];
  });

  Future<({Set<String> books, List<ReadingActivity> completions})> index(SqliteReadContext tx) async {
    // The first library snapshot can open before an old ledger is indexed.
    // Read the original rows until the last batch commits in this snapshot.
    final building = (await tx.get('SELECT cursor FROM activity_calendar'))['cursor'] != null;
    final rows = building
        ? await tx.getAll(
            """
      WITH $_ledger
      SELECT DISTINCT CASE WHEN coalesce(json_extract(payload,'\$.kind'), 'reading') != 'reversal'
        THEN json_extract(payload,'\$.book_id') END book,
        CASE WHEN json_extract(payload,'\$.kind') = 'completion' OR
          (json_extract(payload,'\$.kind') = 'reversal' AND json_extract(payload,'\$.correction_of') IN
            (SELECT id FROM ledger WHERE json_extract(payload,'\$.kind') = 'completion'))
          THEN payload END completion
      FROM ledger WHERE ? IS NULL OR ${activityMicros(r"json_extract(payload,'$.end_time')")} > ?
    """,
            [cutoff?.microsecondsSinceEpoch, cutoff?.microsecondsSinceEpoch],
          )
        : await tx.getAll(
            """
      WITH RECURSIVE books(book) AS (
        SELECT min(book) FROM effective_activity WHERE kind!='reversal' AND t1 > ?1
        UNION ALL
        SELECT (SELECT min(a.book) FROM effective_activity a
          WHERE a.book>books.book AND a.kind!='reversal' AND a.t1>?1)
        FROM books WHERE books.book IS NOT NULL
      )
      SELECT book,NULL completion FROM books WHERE book IS NOT NULL
      UNION ALL SELECT NULL,payload FROM effective_activity
      WHERE t1 > ?1 AND kind IN ('completion','reversal') AND (kind='completion' OR original IN
        (SELECT id FROM effective_activity WHERE kind IN ('completion','reversal') AND kind='completion'))
    """,
            [cutoff?.microsecondsSinceEpoch ?? -8640000000000000],
          );
    return (
      books: {
        for (final row in rows)
          if (row['book'] != null) row['book'] as String,
      },
      completions: [
        for (final row in rows)
          if (row['completion'] != null) _decode(row['completion'] as String, cutoff),
      ],
    );
  }

  @override
  Future<List<ReadingActivity>> entries({GoalRange? range, String? bookId, Set<String>? ids}) => _read((tx) async {
    final q = _Query(cutoff, bookId: bookId, range: range, ids: ids);
    final rows = await tx.getAll('${q.sql} SELECT payload FROM filtered', q.args);
    return _entries(rows);
  });

  @override
  Future<List<ReadingActivity>> recentSessions(int limit) => _read((tx) async {
    final q = _Query(cutoff);
    final rows = await tx.getAll(
      """
      ${q.sql}, sessions AS (
        SELECT id,book,started,ended, CASE WHEN (source='reader' OR device='physical_timer')
          THEN session END sid FROM filtered WHERE kind='reading'
      ), recent AS (
        SELECT book,sid,CASE WHEN sid IS NULL THEN id END single_id, max(ended) last
        FROM sessions GROUP BY book,sid,single_id HAVING max(ended)>min(started)
        ORDER BY last DESC LIMIT ?
      )
      SELECT a.payload FROM sessions JOIN recent USING(book) JOIN effective_activity a ON a.id=sessions.id
        WHERE sessions.sid = recent.sid OR sessions.id=recent.single_id
    """,
      [...q.args, limit],
    );
    return _entries(rows);
  });

  @override
  Future<DateTime?> firstRead() => _read(_first);

  Future<DateTime?> _first(SqliteReadContext tx) async {
    final q = _Query(cutoff);
    final value = (await tx.get('${q.sql} SELECT min(started) t FROM filtered', q.args))['t'];
    return value == null ? null : _instant(value);
  }

  @override
  Future<ActivityPage> page(ActivityQuery query, int index) => _calendarRead(query.timezone, (tx) async {
    if (days.accepts(query) && await days.available(tx, query.timezone, query.now)) {
      return days.page(tx, query, index);
    }

    final q = _Query(cutoff, query: query, range: query.range);
    final rows = await tx.getAll(
      """
      ${q.sql}, $_calendar,
      parts AS (
        SELECT day, book, id, started, ended, kind, json_extract(payload,'\$.book_title') title,
          (source = 'reader' AND kind = 'reading' AND
            coalesce(device,'') != 'physical_timer') reader,
          CASE WHEN kind = 'reading' AND (source = 'reader' OR device = 'physical_timer')
            THEN session END session
        FROM $_dayJoin
      ),
      ordered AS (
        SELECT *, max(ended) OVER (PARTITION BY day, book ORDER BY started, id
          ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) prior_end FROM parts
      ),
      groups_by_day AS (
        SELECT day, book, min(started) first, max(ended) last, max(title) title,
          max(kind = 'completion') completed,
          CASE WHEN min(reader) = 1 THEN max(coalesce(started - prior_end,0)) >= 300000000
            ELSE count(*) > 1 AND (max(reader) = 1 OR count(session) < count(*) OR min(session) != max(session))
          END multiple
        FROM ordered GROUP BY day, book
      )
      SELECT *, count(*) OVER () total FROM groups_by_day
      ORDER BY day DESC, last DESC, book LIMIT ? OFFSET ?
    """,
      [...q.args, _days(query.range, query.timezone), activityPageSize, index * activityPageSize],
    );
    return (
      total: rows.isEmpty ? 0 : rows.first['total'] as int,
      rows: [
        for (final row in rows)
          (
            day: _instant(row['day']),
            bookId: row['book'] as String,
            title: row['title'] as String,
            first: _instant(row['first']),
            last: _instant(row['last']),
            completed: row['completed'] == 1,
            multiple: row['multiple'] == 1,
          ),
      ],
    );
  });

  @override
  Future<List<ReadingActivity>> sessions(ActivityQuery query, ActivityHeader header) => _read((tx) async {
    final next = GoalCalendar.nextDay(header.day, query.timezone);
    final start = header.day.isAfter(query.range.start) ? header.day : query.range.start;
    final end = next.isBefore(query.range.end) ? next : query.range.end;
    final q = _Query(cutoff, query: query, bookId: header.bookId, range: GoalRange(start, end));
    final rows = await tx.getAll(
      """
      ${q.sql}, days AS (SELECT ? lo, ? hi)
      SELECT payload FROM filtered JOIN days ON $_overlap ORDER BY ended DESC, id
    """,
      [...q.args, start.microsecondsSinceEpoch, end.microsecondsSinceEpoch],
    );
    return _entries(rows);
  });

  // Union overlapping intervals with the running right edge, so concurrent
  // devices don't double count time. Return at most one row per civil day.
  Future<Map<DateTime, int>> _daily(SqliteReadContext tx, _Query q, GoalRange range, String zone, DateTime now) async {
    final rows = await tx.getAll(
      """
      ${q.sql}, $_calendar,
      clock AS (SELECT ? AS instant),
      parts AS (
        SELECT day, max(started, lo) a, min(ended, hi, instant) b,
          point >= lo AND point < hi AND point <= instant AND
            (kind = 'completion' OR json_extract(payload,'\$.pages') > 0 OR json_array_length(payload,'\$.coverage') > 0) credit,
          kind FROM clock CROSS JOIN $_dayJoin
      ),
      spans AS (
        SELECT day, a, b FROM parts WHERE kind = 'reading' AND b > a
        UNION ALL SELECT day, a, a FROM parts WHERE credit
      ),
      ordered AS (
        SELECT *, max(b) OVER (PARTITION BY day ORDER BY a, b
          ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) prior_end FROM spans
      )
      SELECT day, sum(max(0, b - max(a, coalesce(prior_end, a)))) elapsed
      FROM ordered GROUP BY day
    """,
      [...q.args, _days(range, zone), now.microsecondsSinceEpoch],
    );
    return {for (final row in rows) _instant(row['day']): row['elapsed'] as int};
  }

  @override
  Future<Map<DateTime, int>> dailyMicroseconds(String timezone, DateTime now) => _calendarRead(timezone, (tx) async {
    if (await days.available(tx, timezone, now)) return days.daily(tx);
    final first = await _first(tx);
    if (first == null || !first.isBefore(now)) return {};
    return _daily(tx, _Query(cutoff), GoalRange(first, now), timezone, now);
  });

  @override
  Future<ActivitySummary> summary(ActivityQuery query) => _calendarRead(query.timezone, (tx) async {
    if (days.accepts(query) && await days.available(tx, query.timezone, query.now)) {
      return days.summary(tx, query);
    }
    final q = _Query(cutoff, query: query);
    final zone = query.timezone;
    final now = query.now;
    final year = GoalCalendar.local(now, zone).year;
    final years = {year, query.year};
    // A session can cross New Year. Its exclusive end belongs to the last
    // instant of reading, while a point entry belongs to its exact timestamp.
    final stamps = await tx.getAll("""
      ${q.sql} SELECT min(started) first, max(point) last FROM filtered
      GROUP BY strftime('%Y', started / 1000000, 'unixepoch'),
        CASE strftime('%m%d', started / 1000000, 'unixepoch')
          WHEN '1231' THEN 1 WHEN '0101' THEN 2 ELSE 0 END
    """, q.args);
    for (final row in stamps) {
      final first = GoalCalendar.local(_instant(row['first']), zone).year;
      final last = GoalCalendar.local(_instant(row['last']), zone).year;
      for (var y = first; y <= last && y <= year; y++) {
        years.add(y);
      }
    }
    final available = years.where((y) => y <= year).toList()..sort((a, b) => b.compareTo(a));
    if (query.kind == 'corrected') {
      return (seconds: 0, pages: 0, finishedBooks: 0, years: available, calendar: <DateTime, ReadingActivityDay>{});
    }

    final calendar = await _daily(tx, _Query(cutoff, query: query, range: query.yearRange), query.yearRange, zone, now);
    final daily = identical(query.range, query.yearRange)
        ? calendar
        : await _daily(tx, _Query(cutoff, query: query, range: query.range), query.range, zone, now);
    final totals = await _credits(tx, _Query(cutoff, query: query, range: query.range), query);
    return (
      seconds: daily.values.fold<int>(0, (sum, value) => sum + value) ~/ 1000000,
      pages: totals.pages,
      finishedBooks: totals.completed,
      years: available,
      calendar: calendar.map(
        (day, value) => MapEntry(day, ReadingActivityDay(seconds: value ~/ 1000000, hasActivity: true)),
      ),
    );
  });

  Future<({int pages, int completed})> _credits(SqliteReadContext tx, _Query q, ActivityQuery query) async {
    final range = query.range;
    final args = [
      ...q.args,
      range.start.microsecondsSinceEpoch,
      range.end.microsecondsSinceEpoch,
      query.now.microsecondsSinceEpoch,
    ];
    const within = 'point >= ? AND point < ? AND point <= ?';
    final row = await tx.get("""
      ${q.sql}
      SELECT count(DISTINCT CASE WHEN kind = 'completion' THEN book END) completed,
        sum(CASE WHEN kind = 'reading' THEN json_extract(payload,'\$.pages') ELSE 0 END) pages
      FROM filtered WHERE $within
    """, args);

    // Normalized page ranges can overlap across devices. Only fetch coverage
    // coordinates for this calculation, never session notes or other details.
    final rows = await tx.getAll("""
      ${q.sql}
      SELECT book, id, started, ended, json_extract(payload,'\$.coverage') coverage FROM filtered
      WHERE kind = 'reading' AND json_array_length(payload,'\$.coverage') > 0
      ORDER BY ended, id
    """, q.args);
    final input = (
      rows: [
        for (final row in rows)
          (
            row['id'] as String,
            row['book'] as String,
            row['started'] as int,
            row['ended'] as int,
            row['coverage'] as String,
          ),
      ],
      range: range,
      zone: query.timezone,
      now: query.now,
    );
    final pages = rows.length < 200 ? _coveragePages(input) : await compute(_coveragePages, input);
    return (completed: row['completed'] as int, pages: (row['pages'] as int? ?? 0) + pages);
  }
}

ReadingActivity _decode(String payload, DateTime? cutoff) {
  final entry = ReadingActivity.fromJson(jsonDecode(payload) as Map<String, dynamic>);
  return cutoff != null && entry.startTime.isBefore(cutoff) ? entry.fromCutoff(cutoff) : entry;
}

List<ReadingActivity> _decodeEntries(({List<String> payloads, DateTime? cutoff}) input) => [
  for (final payload in input.payloads) _decode(payload, input.cutoff),
];

int _coveragePages(
  ({List<(String, String, int, int, String)> rows, GoalRange range, String zone, DateTime now}) input,
) {
  if (input.rows.isEmpty) return 0;
  final covered = [
    for (final (id, book, started, ended, coverage) in input.rows)
      ReadingActivity(
        id: id,
        bookId: book,
        bookTitle: '',
        startTime: _instant(started),
        endTime: _instant(ended),
        createdAt: _instant(ended),
        coverage: [
          for (final page in jsonDecode(coverage) as List) PageCoverage.fromJson(page as Map<String, dynamic>),
        ],
      ),
  ];
  return projectReadingTotals(
    covered,
    input.range.start,
    input.range.end,
    timezone: input.zone,
    now: input.now,
  ).pages.floor();
}
