import 'dart:convert';

import 'package:papyrus/models/reading_activity.dart';
import 'package:sqlite_async/sqlite_async.dart';

/// Drafts share the existing local staging overlay but never enter the upload
/// queue. Only the transaction sealing an interval publishes its immutable ID.
class ReaderIntervals {
  static const draft = 'reader_draft';
  static const _window = Duration(minutes: 5);
  static const _limit = 1000;

  static Future<List<ReadingActivity>> seal(SqliteWriteContext tx) async {
    final drafts = await tx.getAll("SELECT payload FROM tracking_staging WHERE table_name = '$draft'");

    if (drafts.isNotEmpty) {
      await tx.execute("DELETE FROM tracking_staging WHERE table_name = '$draft'");
    }

    return [for (final row in drafts) _decode(row['payload'] as String)];
  }

  static ReadingActivity _decode(String payload) =>
      ReadingActivity.fromJson(jsonDecode(payload) as Map<String, dynamic>);

  static Future<List<ReadingActivity>> checkpoint(
    SqliteWriteContext tx,
    String session,
    List<ReadingActivity> batch, {
    required bool finish,
  }) async {
    final key = '$draft:$session';
    final row = await tx.getOptional('SELECT payload FROM tracking_staging WHERE id = ?', [key]);
    ReadingActivity? current = row == null ? null : _decode(row['payload'] as String);
    final ready = <ReadingActivity>[];

    for (final entry in batch) {
      if (current != null) {
        final merged = _merge(current, entry);

        if (merged == null) {
          ready.add(current);
        }

        current = merged ?? entry;
      } else {
        current = entry;
      }

      if (current.endTime.difference(current.startTime) >= _window || current.coverage.length >= _limit) {
        ready.add(current);
        current = null;
      }
    }

    if (finish && current != null) {
      ready.add(current);
      current = null;
    }

    await _saveDraft(tx, key, current, existing: row != null);
    return ready;
  }

  static Future<void> _saveDraft(
    SqliteWriteContext tx,
    String key,
    ReadingActivity? current, {
    required bool existing,
  }) async {
    // A replacement may start a new immutable ID under the same draft key.
    if (existing) {
      await tx.execute('DELETE FROM tracking_staging WHERE id = ?', [key]);
    }
    if (current != null) {
      await tx.execute(
        'INSERT OR REPLACE INTO tracking_staging (id, table_name, row_id, payload, deleted) VALUES (?, ?, ?, ?, 0)',
        [key, draft, current.id, jsonEncode(current.toJson())],
      );
    }
  }

  static ReadingActivity? _merge(ReadingActivity first, ReadingActivity next) {
    if (!_continuous(first, next) || !_sameScope(first, next)) return null;

    final coverage = _mergeCoverage(first, next);
    if (coverage == null) return null;
    return ReadingActivity(
      id: first.id,
      bookId: first.bookId,
      bookTitle: first.bookTitle,
      sessionId: first.sessionId,
      startTime: first.startTime,
      endTime: next.endTime,
      createdAt: next.createdAt,
      source: 'reader',
      deviceId: first.deviceId,
      shelfIds: first.shelfIds,
      coverage: coverage,
    );
  }

  static List<PageCoverage>? _mergeCoverage(ReadingActivity first, ReadingActivity next) {
    // One extent can earn credit again after a rule change or statistics reset.
    // Keep all exposure instants while sharing its coordinates and book key.
    final times = <(String, double, double, double, bool), Set<int>>{};

    for (final entry in [first, next]) {
      final delta = next.endTime.difference(entry.endTime).inMicroseconds;

      for (final extent in entry.coverage) {
        final key = (extent.key, extent.start, extent.end, extent.pagesPerUnit, extent.estimated);
        final offsets = times.putIfAbsent(key, () => {});

        for (final offset in extent.creditOffsets) {
          offsets.add(delta + offset);
        }

        if (times.length > _limit || offsets.length > _limit) return null;
      }
    }

    return [
      for (final entry in times.entries)
        PageCoverage(
          key: entry.key.$1,
          start: entry.key.$2,
          end: entry.key.$3,
          pagesPerUnit: entry.key.$4,
          estimated: entry.key.$5,
          creditOffsets: entry.value.toList(),
        ),
    ];
  }

  static bool _continuous(ReadingActivity first, ReadingActivity next) =>
      first.endTime.isAtSameMomentAs(next.startTime) &&
      next.endTime.difference(first.startTime) <= _window &&
      _day(first.endTime) == _day(next.endTime);

  static bool _sameScope(ReadingActivity first, ReadingActivity next) {
    if (first.sessionId != next.sessionId || first.deviceId != next.deviceId) return false;
    if (first.bookId != next.bookId || first.bookTitle != next.bookTitle) return false;
    return first.shelfIds.length == next.shelfIds.length && first.shelfIds.every(next.shelfIds.contains);
  }

  static int _day(DateTime end) => (end.microsecondsSinceEpoch - 1) ~/ Duration.microsecondsPerDay;
}
