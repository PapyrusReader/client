import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/data/repositories/library_repository.dart';
import 'package:papyrus/data/repositories/reading_timer_repository.dart';
import 'package:papyrus/data/repositories/tracking_repository.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/goal_period_record.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/powersync/activity_history.dart';
import 'package:papyrus/powersync/activity_index.dart';
import 'package:papyrus/powersync/library_row_mapper.dart';
import 'package:papyrus/powersync/powersync_book_mapper.dart';
import 'package:papyrus/powersync/removed_books.dart';
import 'package:papyrus/powersync/reader_intervals.dart';
import 'package:papyrus/powersync/tracking_schema_version.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/timer/reading_timer.dart';
import 'package:powersync/powersync.dart';
import 'package:sqlite_async/sqlite_async.dart';
import 'package:uuid/uuid.dart';

/// A handle bound to one opened library, invalidated before a profile switch.
class LibraryDatabase implements LibraryMembershipWriter, TrackingRepository, ReadingTimerRepository {
  final PowerSyncDatabase database;
  final Future<void> Function() onWrite;
  final String? profileId;
  bool supportsStatisticsReset = false;
  bool supportsArchivedGoalDeletion = false;
  bool supportsCompactActivity = false;
  bool _active = true;
  StreamIterator<bool>? _replacement;
  bool get active => _active;

  set active(bool value) {
    _active = value;
    if (!value) unawaited(_replacement?.cancel());
  }

  bool restoring = false;
  bool trackingDiscoveryFailed = false;
  int trackingSchemaVersion = 0;
  bool get trackingSupported => trackingSchemaVersion == currentTrackingSchemaVersion;
  set trackingSupported(bool value) => trackingSchemaVersion = value ? currentTrackingSchemaVersion : 0;

  @override
  bool get isCurrent => active;

  final Future<bool> Function(String attempt)? resolveRestore;
  final Future<void> Function()? onRestoreFinished;

  LibraryDatabase(this.database, this.onWrite, {this.profileId, this.resolveRestore, this.onRestoreFinished});

  late final shelves = SqlEntityRepository(this, shelfRowMapper);
  late final tags = SqlEntityRepository(this, tagRowMapper);
  late final notes = SqlEntityRepository(this, noteRowMapper);
  late final annotations = SqlEntityRepository(this, annotationRowMapper);
  late final bookmarks = SqlEntityRepository(this, bookmarkRowMapper);
  late final bookShelves = SqlEntityRepository(this, bookShelfRowMapper);
  late final bookTags = SqlEntityRepository(this, bookTagRowMapper);
  late final books = ScopedBooks(this);

  void checkActive() {
    if (!active) {
      throw StateError('The library changed. Reopen this item before saving.');
    }
  }

  static Future<void> clearLocalData(SqliteWriteContext tx) async {
    await tx.execute('DELETE FROM reading_timer');
    await tx.execute('DELETE FROM reading_timers');

    for (final table in libraryTableNames.reversed) {
      await tx.execute('DELETE FROM $table');
    }
    await ActivityIndex.clear(tx);
  }

  Future<void> write(Future<void> Function(SqliteWriteContext) action) async {
    checkActive();

    await database.writeTransaction((tx) async {
      checkActive();
      if (restoring) {
        throw StateError('Wait for your restored library to finish syncing before making changes.');
      }
      await action(tx);
    });

    if (active) {
      try {
        await onWrite();
      } catch (error) {
        // The transaction has committed. A failed status refresh must not cause a retry.
        debugPrint('Could not refresh pending library writes: $error');
      }
    }
  }

  // The server assigns new IDs on restore. The statistics reset keeps its
  // account ID, so use its server-assigned modification time instead.
  static final _restoreKeys = {
    for (final name in libraryTableNames)
      if (name != 'tracking_staging') name: name == 'statistics_resets' ? 'updated_at' : 'id',
  };
  static final _previousRows = _restoreKeys.entries
      .map((entry) => '(SELECT json_group_array(${entry.value}) FROM ${entry.key}) AS ${entry.key}')
      .join(', ');
  static final _remainingRows = _restoreKeys.entries
      .map((entry) => 'SELECT 1 FROM ${entry.key} WHERE ${entry.value} IN (SELECT value FROM json_each(?))')
      .join(' UNION ALL ');

  Future<void> replaceFromServer({
    required Future<Set<String>> Function(SqliteWriteContext) prepare,
    required Future<bool> Function(String attempt) replace,
    required Future<void> Function(Set<String>) clearDownloads,
  }) async {
    final attempt = const Uuid().v4();
    final (previous, downloads) = await database.writeTransaction((tx) async {
      checkActive();
      if (restoring) throw StateError('A restore is already in progress.');
      final ids = await prepare(tx);
      final keys = await tx.get('SELECT $_previousRows');
      final previous = [for (final name in _restoreKeys.keys) keys[name]];
      await tx.execute(
        "INSERT INTO account_restore (id, attempt, previous_rows, downloads) VALUES ('pending', ?, ?, ?)",
        [attempt, jsonEncode(previous), jsonEncode(ids.toList())],
      );
      return (previous, ids);
    });
    restoring = true;
    final bool acknowledged;
    try {
      acknowledged = await replace(attempt);
    } catch (_) {
      // Validation and explicit rejection leave the original library intact.
      await _releaseRestore();
      rethrow;
    }

    await _finishReplacement(previous, () => clearDownloads(downloads), acknowledged ? null : attempt).timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        throw StateError('Restore pending. Reconnect to finish syncing.');
      },
    );
  }

  Future<void> resumeAccountRestore(Future<void> Function(Set<String>) clearDownloads) async {
    final row = await database.getOptional("SELECT * FROM account_restore WHERE id = 'pending'");
    if (row == null) return;
    final previous = jsonDecode(row['previous_rows'] as String) as List;
    final downloads = (jsonDecode(row['downloads'] as String) as List).cast<String>().toSet();
    restoring = true;
    unawaited(
      _finishReplacement(previous, () => clearDownloads(downloads), row['attempt'] as String?).catchError((
        Object error,
      ) {
        if (active) debugPrint('Could not finish the pending restore: $error');
      }),
    );
  }

  Future<void> _releaseRestore() async {
    await database.execute("DELETE FROM account_restore WHERE id = 'pending'");
    restoring = false;
    if (active) await onRestoreFinished?.call();
  }

  Future<bool> _resolveAttempt(String attempt) async {
    final resolve = resolveRestore;
    if (resolve == null) throw StateError('No account restore resolver.');
    while (active) {
      try {
        return await resolve(attempt);
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 10));
      }
    }
    throw StateError('Library closed before restore completed.');
  }

  Future<void> _finishReplacement(
    List<Object?> previous,
    Future<void> Function() clearDownloads,
    String? attempt,
  ) async {
    if (attempt != null && !await _resolveAttempt(attempt)) {
      checkActive();
      await _releaseRestore();
      throw StateError('Restore was cancelled. Your library is unchanged.');
    }
    checkActive();
    // A restart can also resolve the original attempt if this update fails.
    try {
      await database.execute("UPDATE account_restore SET attempt = NULL WHERE id = 'pending'");
    } catch (error) {
      debugPrint('Could not save restore acknowledgement: $error');
    }
    final pending = database.watch(
      '$_remainingRows LIMIT 1',
      parameters: previous,
      triggerOnTables: _restoreKeys.keys.toList(),
    );
    checkActive();
    final changes = _replacement = StreamIterator(pending.map((rows) => rows.isEmpty).where((applied) => applied));
    try {
      if (!await changes.moveNext()) throw StateError('Library closed before restore completed.');
    } finally {
      _replacement = null;
      await changes.cancel();
    }
    checkActive();
    await database.execute('DELETE FROM local_removed_books');
    await _releaseRestore();
    if (active) await clearDownloads();
  }

  Future<void> upsert(String table, Map<String, Object?> row, {Map<String, Object?>? previous}) =>
      write((tx) => upsertRow(tx, table, row, previous: previous));

  Future<void> upsertRow(
    SqliteWriteContext tx,
    String table,
    Map<String, Object?> row, {
    Map<String, Object?>? previous,
  }) async {
    final id = row['id'];
    final existing = await tx.getOptional('SELECT * FROM $table WHERE id = ?', [id]);

    if (existing == null) {
      if (previous != null) {
        return;
      }

      await _validateReferences(tx, table, row);

      await tx.execute(
        'INSERT INTO $table (${row.keys.join(', ')}) VALUES (${List.filled(row.length, '?').join(', ')})',
        row.values.toList(),
      );

      return;
    }

    final baseline = previous ?? Map<String, Object?>.from(existing);

    final changes = Map<String, Object?>.fromEntries(
      row.entries.where(
        (entry) =>
            !['id', 'updated_at', 'created_at', 'added_at'].contains(entry.key) &&
            !_sameValue(entry.key, entry.value, baseline[entry.key]),
      ),
    );

    if (changes.isEmpty) {
      return;
    }

    if (row.containsKey('updated_at')) {
      changes['updated_at'] = DateTime.now().toUtc().toIso8601String();
    }

    await _validateReferences(tx, table, {...existing, ...changes});

    await tx.execute('UPDATE $table SET ${changes.keys.map((key) => '$key = ?').join(', ')} WHERE id = ?', [
      ...changes.values,
      id,
    ]);
  }

  Future<void> _validateReferences(SqliteReadContext tx, String table, Map<String, Object?> row) async {
    for (final reference in {'book_id': 'books', 'shelf_id': 'shelves', 'tag_id': 'tags'}.entries) {
      final id = row[reference.key];

      if (id != null && await tx.getOptional('SELECT id FROM ${reference.value} WHERE id = ?', [id]) == null) {
        throw StateError('The referenced ${reference.value} record no longer exists.');
      }
    }

    if (table != 'shelves') {
      return;
    }

    final visited = <Object?>{row['id']};
    var parent = row['parent_shelf_id'];

    while (parent != null) {
      if (!visited.add(parent)) {
        throw StateError('A shelf cannot contain itself.');
      }

      final ancestor = await tx.getOptional('SELECT parent_shelf_id FROM shelves WHERE id = ?', [parent]);

      if (ancestor == null) {
        throw StateError('The parent shelf no longer exists.');
      }

      parent = ancestor['parent_shelf_id'];
    }
  }

  late final removedBooks = RemovedBooks(synced: profileId != null);

  Future<void> deleteBooks(Map<String, String?> thumbnails) => write((tx) async {
    final ids = jsonEncode(thumbnails.keys.toList());
    await removedBooks.retain(tx, ids, await _statisticsResetAt(tx), thumbnails);

    for (final dependent in ['notes', 'annotations', 'bookmarks', 'book_shelves', 'book_tags']) {
      await tx.execute('DELETE FROM $dependent WHERE book_id IN (SELECT value FROM json_each(?))', [ids]);
    }

    await tx.execute('DELETE FROM books WHERE id IN (SELECT value FROM json_each(?))', [ids]);
    checkActive();
  });

  Future<void> delete(String table, String id, {String? thumbnail}) {
    if (table == 'books') {
      return deleteBooks({id: thumbnail});
    }

    return write((tx) async {
      if (table == 'shelves') {
        await tx.execute('DELETE FROM book_shelves WHERE shelf_id = ?', [id]);

        await tx.execute('UPDATE shelves SET parent_shelf_id = NULL, updated_at = ? WHERE parent_shelf_id = ?', [
          DateTime.now().toUtc().toIso8601String(),
          id,
        ]);
      } else if (table == 'tags') {
        await tx.execute('DELETE FROM book_tags WHERE tag_id = ?', [id]);
      }

      await tx.execute('DELETE FROM $table WHERE id = ?', [id]);
    });
  }

  @override
  Future<void> updateMemberships({
    required Set<String> bookIds,
    List<String>? shelfIds,
    List<String>? tagIds,
    Set<String>? previousShelfIds,
    Set<String>? previousTagIds,
    bool additive = false,
  }) => write((tx) async {
    Future<void> update(String table, String field, List<String>? selected, Set<String>? baseline) async {
      if (selected == null) {
        return;
      }

      final wanted = selected.toSet();

      for (final bookId in bookIds) {
        final rows = await tx.getAll('SELECT $field FROM $table WHERE book_id = ?', [bookId]);
        final current = rows.map((row) => row[field] as String).toSet();
        final original = baseline ?? current;

        if (!additive) {
          for (final removed in original.difference(wanted)) {
            await tx.execute('DELETE FROM $table WHERE id = ?', ['$bookId:$removed']);
          }
        }

        final additions = additive ? wanted : wanted.difference(original);

        for (final added in additions.difference(current)) {
          await upsertRow(tx, table, {
            'id': '$bookId:$added',
            'book_id': bookId,
            field: added,
            table == 'book_shelves' ? 'added_at' : 'created_at': DateTime.now().toUtc().toIso8601String(),
            if (table == 'book_shelves') 'sort_order': 0,
          });
        }
      }
    }

    await update('book_shelves', 'shelf_id', shelfIds, previousShelfIds);
    await update('book_tags', 'tag_id', tagIds, previousTagIds);
  });

  // Keep the last published rows in this library only. Staged replacements and
  // server corrections can reuse an ID with a different payload.
  Map<String, (String, ReadingActivity)> _activityCache = {};

  late final activityIndex = ActivityIndex(database);

  Future<LibrarySnapshot> snapshot({bool indexed = false}) async {
    if (indexed) await activityIndex.install();
    return database.readTransaction((tx) => readSnapshot(tx, indexed: indexed));
  }

  Future<LibrarySnapshot> readSnapshot(SqliteReadContext tx, {bool indexed = false}) async {
    Future<List<T>> rows<T>(LibraryRowMapper<T> mapper) async => (await tx.getAll(
      'SELECT * FROM ${mapper.table}',
    )).map((row) => mapper.fromRow(Map<String, dynamic>.from(row))).toList();

    Future<Map<String, String>> trackingPayloads(String table) async {
      final rows = {
        for (final row in await tx.getAll('SELECT id, payload FROM $table'))
          row['id'] as String: row['payload'] as String,
      };

      for (final staged in await tx.getAll(
        'SELECT row_id, payload, deleted FROM tracking_staging WHERE table_name IN (?, ?)',
        [table, table == 'reading_activities' ? ReaderIntervals.draft : table],
      )) {
        if (staged['deleted'] == 1) {
          rows.remove(staged['row_id']);
        } else {
          rows[staged['row_id'] as String] = staged['payload'] as String;
        }
      }

      return rows;
    }

    Future<List<T>> trackingRows<T>(String table, T Function(Map<String, dynamic>) decode) async {
      final rows = await trackingPayloads(table);
      return rows.values.map((payload) => decode(jsonDecode(payload) as Map<String, dynamic>)).toList();
    }

    Future<List<ReadingActivity>> activities() async {
      final rows = await trackingPayloads('reading_activities');
      final next = <String, (String, ReadingActivity)>{};

      for (final entry in rows.entries) {
        final cached = _activityCache[entry.key];
        final payload = entry.value;
        next[entry.key] = cached != null && cached.$1 == payload
            ? cached
            : (payload, ReadingActivity.fromJson(jsonDecode(payload) as Map<String, dynamic>));
      }

      _activityCache = next;
      return next.values.map((row) => row.$2).toList();
    }

    final cutoff = await _statisticsResetAt(tx);
    final history = LocalActivityHistory(database, cutoff, checkActive, projection: activityIndex);
    final index = indexed ? await history.index(tx) : null;
    final ledger = index?.completions ?? await activities();
    final readIds =
        index?.books ??
        {
          for (final entry in ledger)
            if (entry.kind != 'reversal' && (cutoff == null || entry.endTime.isAfter(cutoff))) entry.bookId,
        };

    return LibrarySnapshot(
      history: indexed ? history : null,
      readBookIds: readIds,
      removedBooks: await removedBooks.load(tx, readIds, cutoff),
      statisticsResetAt: cutoff,
      goals: await trackingRows('reading_goals', ReadingGoal.fromJson),
      activities: ledger,
      goalPeriods: await trackingRows('goal_periods', GoalPeriodRecord.fromJson),
      books: (await tx.getAll(
        'SELECT * FROM books ORDER BY added_at DESC',
      )).map((row) => PowerSyncBookMapper.fromRow(Map<String, Object?>.from(row))).toList(),
      shelves: await rows(shelfRowMapper),
      tags: await rows(tagRowMapper),
      notes: await rows(noteRowMapper),
      annotations: await rows(annotationRowMapper),
      bookmarks: await rows(bookmarkRowMapper),
      bookShelves: await rows(bookShelfRowMapper),
      bookTags: await rows(bookTagRowMapper),
    );
  }

  Future<DateTime?> _statisticsResetAt(SqliteReadContext tx) async {
    final rows = await tx.getAll(
      "SELECT payload FROM statistics_resets UNION ALL SELECT payload FROM tracking_staging WHERE table_name = 'statistics_resets'",
    );

    DateTime? latest;

    for (final row in rows) {
      final at = DateTime.parse(jsonDecode(row['payload'] as String)['reset_at'] as String).toUtc();

      if (latest == null || at.isAfter(latest)) {
        latest = at;
      }
    }

    return latest;
  }

  Future<void> enableTracking({
    int schemaVersion = currentTrackingSchemaVersion,
    bool statisticsReset = false,
    bool archivedGoalDeletion = false,
    bool compactActivity = false,
  }) async {
    final previousCompact = supportsCompactActivity;
    final previousDeletion = supportsArchivedGoalDeletion;
    final previousReset = supportsStatisticsReset;
    final previous = trackingSchemaVersion;

    try {
      await write((tx) async {
        trackingSchemaVersion = schemaVersion;
        if (schemaVersion == currentTrackingSchemaVersion && profileId != null) {
          supportsCompactActivity = compactActivity;
          await tx.execute("INSERT OR REPLACE INTO activity_capabilities(id,compact) VALUES ('reader',?)", [
            compactActivity ? 1 : 0,
          ]);
        }

        supportsStatisticsReset = statisticsReset;
        supportsArchivedGoalDeletion = archivedGoalDeletion;

        final staged = await tx.getAll(
          r"SELECT * FROM tracking_staging ORDER BY json_extract(payload,'$.correction_of') IS NOT NULL",
        );

        for (final table in trackingTableNames) {
          final rows = staged.where((row) => row['table_name'] == table);
          if (table == 'reading_activities' &&
              !supportsCompactActivity &&
              rows.any(
                (row) => requiresCompactActivity(jsonDecode(row['payload'] as String) as Map<String, dynamic>),
              )) {
            continue;
          }

          for (final row in rows) {
            final payload = Map<String, dynamic>.from(jsonDecode(row['payload'] as String) as Map);
            final deleted = row['deleted'] == 1;
            if (!trackingCapability.allows(table, deleting: deleted, archived: payload['is_archived'] == true)) {
              continue;
            }

            if (deleted) {
              await _replayGoalDeletion(tx, table, payload);
            } else {
              if (table == 'statistics_resets') {
                payload['reset_at'] = (await _statisticsResetAt(tx))!.toIso8601String();
              }

              await _trackingRow(tx, table, payload, force: true);
            }

            await tx.execute('DELETE FROM tracking_staging WHERE id = ?', [row['id']]);
          }
        }
      });
    } catch (_) {
      supportsCompactActivity = previousCompact;
      trackingSchemaVersion = previous;
      supportsStatisticsReset = previousReset;
      supportsArchivedGoalDeletion = previousDeletion;
      rethrow;
    }
  }

  Future<void> _replayGoalDeletion(SqliteWriteContext tx, String table, Map<String, dynamic> payload) async {
    final id = payload['id'] as String;

    // The server preserves an active goal's last period. Send the archive rule
    // before its deletion in the same transaction so it stays removed.
    if (table == 'reading_goals' && payload['is_archived'] == true) {
      await _trackingRow(tx, table, payload, force: true);
    }

    if (await tx.getOptional('SELECT id FROM $table WHERE id = ?', [id]) != null) {
      await tx.execute('DELETE FROM $table WHERE id = ?', [id]);
    } else if (table == 'reading_goals' || table == 'goal_periods') {
      // An SQL delete affecting zero rows would enqueue nothing.
      await tx.execute('INSERT INTO goal_deletions (id, target_table) VALUES (?, ?)', [id, table]);
    }
  }

  TrackingCapability get trackingCapability => (
    version: trackingSchemaVersion,
    compactActivity: supportsCompactActivity,
    statisticsReset: supportsStatisticsReset,
    archivedGoalDeletion: supportsArchivedGoalDeletion,
  );

  Future<void> _trackingRow(
    SqliteWriteContext tx,
    String table,
    Map<String, dynamic> payload, {
    bool deleted = false,
    bool force = false,
  }) async {
    final id = payload['id'] as String;

    final staged = deleted
        ? await tx.getOptional('SELECT payload FROM tracking_staging WHERE id = ?', ['$table:$id'])
        : null;

    if (deleted && table == 'reading_goals') {
      final goal = staged ?? await tx.getOptional('SELECT payload FROM reading_goals WHERE id = ?', [id]);
      if (goal != null) {
        final definition = jsonDecode(goal['payload'] as String) as Map<String, dynamic>;
        if (definition['is_archived'] == true) payload = definition;
      }
    }

    if (!trackingCapability.allows(table, deleting: deleted, archived: payload['is_archived'] == true) ||
        staged != null) {
      await tx.execute(
        'INSERT OR REPLACE INTO tracking_staging (id, table_name, row_id, payload, deleted) VALUES (?, ?, ?, ?, ?)',
        ['$table:$id', table, id, jsonEncode(payload), deleted ? 1 : 0],
      );

      return;
    }

    if (deleted) {
      await tx.execute('DELETE FROM $table WHERE id = ?', [id]);
      return;
    }

    final date = DateTime.now().toUtc().toIso8601String();
    // Replaying an immutable row as UPDATE may only enqueue a timestamp
    // because PowerSync omits unchanged columns from PATCH operations.
    if (force && table == 'reading_activities') {
      await tx.execute('INSERT OR REPLACE INTO reading_activities(id,payload,created_at,updated_at) VALUES (?,?,?,?)', [
        id,
        jsonEncode(payload),
        payload['created_at'] ?? date,
        date,
      ]);
      return;
    }
    final existing = force ? await tx.getOptional('SELECT id FROM $table WHERE id = ?', [id]) : null;

    await upsertRow(tx, table, {
      'id': id,
      'payload': jsonEncode(payload),
      'created_at': date,
      'updated_at': date,
    }, previous: force && existing != null ? {'payload': null} : null);
  }

  static const _activeTimerQuery =
      "SELECT payload FROM reading_timers WHERE status = 'active' "
      "ORDER BY json_extract(payload, '\$.started_at'), id LIMIT 1";

  Future<void> migrateTimer() => write((tx) async {
    final legacy = await tx.getOptional('SELECT payload FROM reading_timer WHERE id = ?', ['active']);

    if (legacy == null) {
      return;
    }

    final timer = ReadingTimer.fromJson(jsonDecode(legacy['payload'] as String) as Map<String, dynamic>);
    final existing = await tx.getOptional('SELECT id FROM reading_timers WHERE id = ?', [timer.id]);

    if (existing == null) {
      await _writeTimer(tx, timer);
    }

    await tx.execute('DELETE FROM reading_timer WHERE id = ?', ['active']);
  });

  @override
  Future<ReadingTimer?> loadTimer() async {
    checkActive();
    final row = await database.getOptional(_activeTimerQuery);
    checkActive();
    return row == null ? null : ReadingTimer.fromJson(jsonDecode(row['payload'] as String) as Map<String, dynamic>);
  }

  @override
  Stream<ReadingTimer?> watchTimer() => database.watch(_activeTimerQuery).map((rows) {
    checkActive();
    return rows.isEmpty
        ? null
        : ReadingTimer.fromJson(jsonDecode(rows.single['payload'] as String) as Map<String, dynamic>);
  });

  Future<void> _checkTimer(SqliteWriteContext tx, ReadingTimer? expected) async {
    final row = await tx.getOptional(_activeTimerQuery);
    final current = row == null
        ? null
        : ReadingTimer.fromJson(jsonDecode(row['payload'] as String) as Map<String, dynamic>);

    if (current?.id != expected?.id || current?.version != expected?.version) {
      throw StateError('The timer changed on another device or window. Reload it before continuing.');
    }
  }

  Future<void> _writeTimer(
    SqliteWriteContext tx,
    ReadingTimer timer, {
    ReadingTimer? previous,
    String status = 'active',
  }) => upsertRow(tx, 'reading_timers', {
    'id': timer.id,
    'payload': jsonEncode(timer.toJson()),
    'status': status,
    'base_version': previous?.version,
    'created_at': timer.startedAt.toIso8601String(),
    'updated_at': DateTime.now().toUtc().toIso8601String(),
  });

  @override
  Future<void> writeTimer(ReadingTimer timer, {ReadingTimer? previous}) => write((tx) async {
    await _checkTimer(tx, previous);
    await _writeTimer(tx, timer, previous: previous);
  });

  @override
  Future<void> discardTimer(ReadingTimer timer) => write((tx) async {
    await _checkTimer(tx, timer);
    await _writeTimer(tx, timer.stop(DateTime.now().toUtc()), previous: timer, status: 'discarded');
  });

  Future<void> _timerActivity(SqliteWriteContext tx, Map<String, dynamic> payload) =>
      upsertRow(tx, 'reading_activities', {
        'id': payload['id'],
        'payload': jsonEncode(payload),
        'created_at': payload['created_at'],
        'updated_at': payload['created_at'],
      });

  @override
  Future<void> finishTimer(ReadingTimer timer, DateTime now, {int? currentPage}) => write((tx) async {
    await _checkTimer(tx, timer);
    final row = await tx.getOptional('SELECT * FROM books WHERE id = ?', [timer.bookId]);

    if (row == null) {
      throw StateError('This book is no longer in the library. Discard this session to start another.');
    }

    final book = PowerSyncBookMapper.fromRow(Map<String, Object?>.from(row));

    if (currentPage != null && currentPage < 0) {
      throw ArgumentError('Page must not be negative.');
    }

    final pages = currentPage != null && currentPage > timer.startPage ? currentPage - timer.startPage : 0;
    final activities = timer.activities(now, pages: pages);

    if (activities.isEmpty || timer.elapsed(now).inSeconds < 1) {
      throw StateError('Read for at least a second before saving a session.');
    }

    await _writeTimer(tx, timer.stop(now, finish: true), previous: timer, status: 'saved');

    for (final activity in activities) {
      await _timerActivity(tx, activity.toJson());
    }

    final end = activities.last.endTime;
    final completed = currentPage != null && book.pageCount != null && currentPage == book.pageCount;
    final position = currentPage != null && (book.pageCount ?? 0) > 0
        ? (currentPage / book.pageCount!).clamp(0.0, 1.0)
        : null;

    var status = book.readingStatus;

    if (completed) {
      status = LibraryReadingStatus.completed;
    } else if (status == LibraryReadingStatus.unread) {
      status = LibraryReadingStatus.inProgress;
    }

    final updated = book.copyWith(
      currentPage: currentPage,
      currentPosition: position,
      lastReadAt: book.lastReadAt != null && book.lastReadAt!.isAfter(end) ? book.lastReadAt : end,
      startedAt: book.startedAt ?? timer.startedAt,
      readingStatus: status,
      completedAt: completed ? end : null,
    );

    if (completed && book.readingStatus != LibraryReadingStatus.completed) {
      await _timerActivity(
        tx,
        ReadingActivity(
          id: timer.id,
          bookId: timer.bookId,
          bookTitle: timer.bookTitle,
          startTime: end,
          endTime: end,
          createdAt: now.isBefore(end) ? end : now,
          kind: 'completion',
          deviceId: timer.deviceId,
          deviceType: 'physical_timer',
          shelfIds: timer.shelfIds,
        ).toJson(),
      );
    }

    await upsertRow(tx, 'books', PowerSyncBookMapper.toRow(updated), previous: PowerSyncBookMapper.toRow(book));
  });

  // Moving back changes the current status. Keep credit for the first finish
  // unless the user reset statistics or explicitly undid that completion.
  Future<bool> _needsCompletionActivity(SqliteReadContext tx, String bookId, String? completedAt) async {
    if (completedAt == null) return true;
    final cutoff = await _statisticsResetAt(tx);
    if (cutoff != null && !DateTime.parse(completedAt).isAfter(cutoff)) return true;

    final rows = await tx.getAll(
      r"""
      SELECT payload FROM (
        SELECT payload FROM reading_activities
        UNION ALL
        SELECT payload FROM tracking_staging WHERE table_name IN ('reading_activities','reader_draft') AND deleted = 0
      )
      WHERE json_extract(payload, '$.book_id') = ? AND json_extract(payload, '$.kind') IN ('completion', 'reversal')
      """,
      [bookId],
    );
    final history = rows
        .map((row) => ReadingActivity.fromJson(jsonDecode(row['payload'] as String)))
        .where((entry) => cutoff == null || entry.endTime.isAfter(cutoff))
        .toList();
    // Older books may have only a completion date.
    return history.any((entry) => entry.kind == 'completion') && effectiveActivities(history).isEmpty;
  }

  Future<void> recoverReaderIntervals() async {
    supportsCompactActivity =
        profileId == null ||
        (await database.getOptional("SELECT compact FROM activity_capabilities WHERE id = 'reader'"))?['compact'] == 1;
    await finishReaderIntervals();
  }

  Future<void> finishReaderIntervals() async {
    if (await database.getOptional("SELECT 1 FROM tracking_staging WHERE table_name = 'reader_draft' LIMIT 1") !=
        null) {
      await write(_sealReaderIntervals);
    }
  }

  Future<void> _sealReaderIntervals(SqliteWriteContext tx) async {
    for (final activity in await ReaderIntervals.seal(tx)) {
      await _trackingRow(tx, 'reading_activities', activity.toJson());
    }
  }

  @override
  Future<void> commitTracking({
    List<ReadingGoal> goals = const [],
    List<ReadingActivity> activities = const [],
    List<GoalPeriodRecord> periods = const [],
    DateTime? statisticsResetAt,
    String? deleteGoalId,
    String? deleteArchivedPeriodId,
    Book? book,
    Book? previousBook,
    ReadingActivity? readerCompletion,
    String? readerBookId,
    String? readerSessionId,
    bool finishReaderInterval = false,
    Map<String, dynamic>? readerPatch,
  }) => write((tx) async {
    if (statisticsResetAt != null || activities.any((entry) => entry.correctionOf != null)) {
      await _sealReaderIntervals(tx);
    }

    if (readerSessionId != null) {
      if (supportsCompactActivity) {
        activities = await ReaderIntervals.checkpoint(
          tx,
          readerSessionId,
          activities,
          finish: finishReaderInterval || readerCompletion != null,
        );
      } else {
        await _sealReaderIntervals(tx);
      }
    }

    if (statisticsResetAt != null) {
      final latest = await _statisticsResetAt(tx);

      if (latest == null || statisticsResetAt.isAfter(latest)) {
        await removedBooks.prune(tx, statisticsResetAt);
        await _trackingRow(tx, 'statistics_resets', {
          'id': profileId ?? '00000000-0000-0000-0000-000000000000',
          'reset_at': statisticsResetAt.toUtc().toIso8601String(),
        });
      }
    }

    if (book != null) {
      await upsertRow(
        tx,
        'books',
        PowerSyncBookMapper.toRow(book),
        previous: previousBook == null ? null : PowerSyncBookMapper.toRow(previousBook),
      );
    }

    if (readerBookId != null && (readerPatch != null || readerCompletion != null)) {
      final row = await tx.getOptional('SELECT * FROM books WHERE id = ?', [readerBookId]);

      if (row != null) {
        final patch = Map<String, dynamic>.from(readerPatch ?? {});

        final metadata = row['custom_metadata'] is String
            ? Map<String, dynamic>.from(jsonDecode(row['custom_metadata'] as String) as Map)
            : <String, dynamic>{};

        for (final key in ['reader_locator', 'reader_pages']) {
          if (patch.containsKey(key)) {
            final value = patch.remove(key);

            if (value == null) {
              metadata.remove(key);
            } else {
              metadata[key] = value;
            }
          }
        }

        patch['custom_metadata'] = jsonEncode(metadata);
        patch['started_at'] = row['started_at'] ?? patch['last_read_at'] ?? readerCompletion?.endTime.toIso8601String();

        if (readerCompletion != null && row['reading_status'] != 'completed') {
          patch.putIfAbsent('reading_status', () => 'completed');
          if (await _needsCompletionActivity(tx, readerBookId, row['completed_at'] as String?)) {
            patch['completed_at'] = readerCompletion.endTime.toIso8601String();
            await _trackingRow(tx, 'reading_activities', readerCompletion.toJson());
          }
        } else if (row['reading_status'] == null || row['reading_status'] == 'unread') {
          patch.putIfAbsent('reading_status', () => 'inProgress');
        }

        await upsertRow(tx, 'books', {...row, ...patch});
      }
    }

    for (final goal in goals) {
      await _trackingRow(tx, 'reading_goals', goal.toJson());
    }

    for (final activity in activities) {
      await _trackingRow(tx, 'reading_activities', activity.toJson());
    }

    for (final period in periods) {
      await _trackingRow(tx, 'goal_periods', period.toJson());
    }

    if (deleteArchivedPeriodId != null) {
      await _trackingRow(tx, 'goal_periods', {'id': deleteArchivedPeriodId}, deleted: true);
    }

    if (deleteGoalId != null) {
      await _trackingRow(tx, 'reading_goals', {'id': deleteGoalId}, deleted: true);
    }
  });
}

bool _sameValue(String key, Object? a, Object? b) {
  if (a == b) {
    return true;
  }

  if ((key.endsWith('_at') || key == 'publication_date') && a is String && b is String) {
    final first = DateTime.tryParse(a);
    final second = DateTime.tryParse(b);

    if (first != null && second != null) {
      return first.isAtSameMomentAs(second);
    }
  }

  return false;
}

class SqlEntityRepository<T> implements EntityRepository<T> {
  final LibraryDatabase library;
  final LibraryRowMapper<T> mapper;
  SqlEntityRepository(this.library, this.mapper);

  @override
  Future<T?> getById(String id) async {
    library.checkActive();
    final row = await library.database.getOptional('SELECT * FROM ${mapper.table} WHERE id = ?', [id]);
    return row == null ? null : mapper.fromRow(Map<String, dynamic>.from(row));
  }

  @override
  Future<void> upsert(T value, {T? previous}) =>
      library.upsert(mapper.table, mapper.toRow(value), previous: previous == null ? null : mapper.toRow(previous));

  @override
  Future<void> delete(String id) => library.delete(mapper.table, id);
}

class ScopedBooks implements EditableBookRepository, BookHistoryWriter, BulkBookRepository {
  final LibraryDatabase library;
  ScopedBooks(this.library);

  @override
  bool get isCurrent => library.active;

  @override
  Future<Book?> getById(String id) async {
    library.checkActive();
    final row = await library.database.getOptional('SELECT * FROM books WHERE id = ?', [id]);
    return row == null ? null : PowerSyncBookMapper.fromRow(Map<String, Object?>.from(row));
  }

  @override
  Stream<List<Book>> watchAll() => library.database
      .watch('SELECT * FROM books ORDER BY added_at DESC')
      .map((rows) => rows.map((row) => PowerSyncBookMapper.fromRow(Map<String, Object?>.from(row))).toList());

  @override
  Future<void> upsert(Book book) => library.upsert('books', PowerSyncBookMapper.toRow(book));

  @override
  Future<void> update(Book book, {required Book previous}) =>
      library.upsert('books', PowerSyncBookMapper.toRow(book), previous: PowerSyncBookMapper.toRow(previous));

  @override
  Future<void> delete(String id) => deleteBooks({id: null});

  @override
  Future<void> deleteWithThumbnail(String id, String thumbnail) => deleteBooks({id: thumbnail});

  @override
  Future<void> deleteBooks(Map<String, String?> thumbnails) => library.deleteBooks(thumbnails);
}
