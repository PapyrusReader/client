import 'dart:convert';
import 'package:papyrus/powersync/tracking_schema_version.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/auth/auth_repository.dart';
import 'package:papyrus/auth/papyrus_api_config.dart';
import 'package:papyrus/powersync/powersync_book_mapper.dart';
import 'package:papyrus/powersync/library_row_mapper.dart';
import 'package:powersync/powersync.dart';
import 'package:sqlite_async/sqlite_async.dart' show SqliteReadContext;

class PapyrusPowerSyncConnector extends PowerSyncBackendConnector {
  final AuthRepository authRepository;
  final PapyrusApiConfig config;
  final Future<void> Function()? onUploadComplete;
  final bool Function()? supportsTracking;
  final bool Function()? supportsCompactActivity;
  final bool Function()? supportsStatisticsReset;
  final bool Function()? supportsArchivedGoalDeletion;
  final int Function()? trackingSchemaVersion;

  PapyrusPowerSyncConnector({
    required this.authRepository,
    required this.config,
    this.onUploadComplete,
    this.supportsTracking,
    this.supportsCompactActivity,
    this.supportsStatisticsReset,
    this.supportsArchivedGoalDeletion,
    this.trackingSchemaVersion,
  });

  @override
  Future<PowerSyncCredentials?> fetchCredentials() async {
    try {
      final token = await authRepository.createPowerSyncToken();

      return PowerSyncCredentials(
        endpoint: config.powerSyncServiceUri.toString(),
        token: token.token,
        expiresAt: DateTime.now().add(Duration(seconds: token.expiresIn)),
      );
    } on AuthApiException catch (error) {
      if (error.statusCode == 401) {
        return null;
      }

      rethrow;
    }
  }

  @override
  Future<void> uploadData(PowerSyncDatabase database) async {
    while (true) {
      final transaction = await database.getNextCrudTransaction();

      if (transaction == null) {
        return;
      }

      final batch = await _prepareUpload(database, transaction.crud);

      if (batch.isEmpty) {
        await transaction.complete();
        continue;
      }

      await _attachRemovedBookPreviews(database, batch);
      await authRepository.uploadPowerSyncBatch(batch);
      await transaction.complete();
      await onUploadComplete?.call();
    }
  }

  Future<List<Map<String, dynamic>>> _prepareUpload(PowerSyncDatabase database, List<CrudEntry> queue) async {
    final capability = _trackingCapability(queue);
    final holdActivities = !capability.compactActivity && await _requiresCompactSupport(database, queue);
    final deferred = <CrudEntry>[];
    final ready = <CrudEntry>[];

    for (final entry in queue.map(_resolveGoalDeletion)) {
      if (holdActivities && entry.table == 'reading_activities') {
        deferred.add(entry);
        continue;
      }
      final allowed =
          !trackingTableNames.contains(entry.table) ||
          capability.allows(
            entry.table,
            deleting: entry.op == UpdateType.delete,
            archived: _archivedDefinition(entry) != null,
          );
      (allowed ? ready : deferred).add(entry);
    }

    if (deferred.isNotEmpty) {
      await _stageTracking(database, deferred);
    }

    return powerSyncUploadBatchFromCrud(ready);
  }

  // A retry can reach a different server version after a lost response. Keep
  // the immutable payload intact, including a reversal and its replacement.
  Future<bool> _requiresCompactSupport(PowerSyncDatabase database, List<CrudEntry> queue) async {
    for (final activity in _queuedActivities(queue)) {
      if (requiresCompactActivity(activity)) return true;
      final original = activity['correction_of'];
      if (original == null) continue;
      final staged = await database.getOptional('SELECT 1 FROM tracking_staging WHERE id=?', [
        'reading_activities:$original',
      ]);
      if (staged != null) return true;
    }
    return false;
  }

  Iterable<Map<String, dynamic>> _queuedActivities(List<CrudEntry> queue) => queue
      .where((entry) => entry.table == 'reading_activities')
      .map((entry) => entry.opData?['payload'])
      .whereType<String>()
      .map((raw) => jsonDecode(raw) as Map<String, dynamic>);

  TrackingCapability _trackingCapability(List<CrudEntry> queue) {
    final version = supportsTracking?.call() == false
        ? 0
        : trackingSchemaVersion?.call() ?? currentTrackingSchemaVersion;
    // Timer transactions must upload their associated activity atomically.
    final timer = queue.any((entry) => entry.table == 'reading_timers');
    return (
      compactActivity: supportsCompactActivity?.call() == true,
      version: timer ? currentTrackingSchemaVersion : version,
      statisticsReset: supportsStatisticsReset?.call() == true,
      archivedGoalDeletion: supportsArchivedGoalDeletion?.call() == true,
    );
  }
}

Future<void> _stageTracking(PowerSyncDatabase database, List<CrudEntry> deferred) =>
    database.writeTransaction((tx) async {
      for (final entry in deferred) {
        final deleted = entry.op == UpdateType.delete;
        final payload = deleted ? _deletionPayload(entry) : await _currentPayload(tx, entry);

        // A staged edit already includes earlier queued changes. A queued
        // deletion supersedes those edits and retains the final archive rule.
        final conflict = deleted ? 'REPLACE' : 'IGNORE';

        await tx.execute(
          'INSERT OR $conflict INTO tracking_staging (id, table_name, row_id, payload, deleted) VALUES (?, ?, ?, ?, ?)',
          ['${entry.table}:${entry.id}', entry.table, entry.id, payload, deleted ? 1 : 0],
        );
      }
    });

Future<String> _currentPayload(SqliteReadContext tx, CrudEntry entry) async {
  final row = await tx.getOptional('SELECT payload FROM ${entry.table} WHERE id = ?', [entry.id]);
  // A row can disappear before its queued write is staged. Keep the transaction
  // pending if neither source can supply the edit.
  final payload = row?['payload'] ?? entry.opData?['payload'];
  if (payload is! String) {
    throw StateError('Cannot defer a ${entry.table} write without its payload.');
  }
  return payload;
}

String _deletionPayload(CrudEntry entry) => _archivedDefinition(entry) ?? jsonEncode({'id': entry.id});

CrudEntry _resolveGoalDeletion(CrudEntry entry) {
  if (entry.table != 'goal_deletions') return entry;
  final target = entry.opData!['target_table'];
  if (target != 'reading_goals' && target != 'goal_periods') {
    throw StateError('Invalid goal deletion target.');
  }
  return CrudEntry(entry.clientId, UpdateType.delete, target as String, entry.id, entry.transactionId, null);
}

String? _archivedDefinition(CrudEntry entry) {
  if (entry.table != 'reading_goals' || entry.op != UpdateType.delete) return null;
  final payload = entry.previousValues?['payload'] as String?;
  return payload != null && jsonDecode(payload)['is_archived'] == true ? payload : null;
}

Future<void> _attachRemovedBookPreviews(PowerSyncDatabase database, List<Map<String, dynamic>> batch) async {
  for (final mutation in batch) {
    if (mutation['type'] != 'books' || mutation['op'] != 'DELETE') continue;
    final local = await database.getOptional(
      'SELECT cover_image_url, last_read_at FROM local_removed_books WHERE id = ?',
      [mutation['id']],
    );
    if (local == null) continue;
    final cover = local['cover_image_url'] as String?;
    mutation['data'] = {
      'last_read_at': local['last_read_at'],
      if (cover?.startsWith('data:image/jpeg;base64,') == true) 'cover_image_url': cover,
    };
  }
}

List<Map<String, dynamic>> powerSyncUploadBatchFromCrud(List<CrudEntry> entries) {
  return entries.map(powerSyncCrudEntryToJson).toList();
}

Map<String, dynamic> powerSyncCrudEntryToJson(CrudEntry entry) {
  final json = entry.toJson();
  // The pre-delete definition is needed only for local retries.
  if (entry.table == 'reading_goals') json.remove('old');

  if (entry.table == 'books') {
    json['data'] = PowerSyncBookMapper.decodeUploadData(entry.opData);
  } else if (entry.opData != null) {
    json['data'] = decodeLibraryRow(entry.opData!);
  }

  return json;
}
