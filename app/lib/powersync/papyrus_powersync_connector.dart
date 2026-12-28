import 'dart:convert';
import 'package:papyrus/powersync/tracking_schema_version.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/auth/auth_repository.dart';
import 'package:papyrus/auth/papyrus_api_config.dart';
import 'package:papyrus/powersync/powersync_book_mapper.dart';
import 'package:papyrus/powersync/library_row_mapper.dart';
import 'package:powersync/powersync.dart';

class PapyrusPowerSyncConnector extends PowerSyncBackendConnector {
  final AuthRepository authRepository;
  final PapyrusApiConfig config;
  final Future<void> Function()? onUploadComplete;
  final bool Function()? supportsTracking;
  final bool Function()? supportsStatisticsReset;
  final int Function()? trackingSchemaVersion;

  PapyrusPowerSyncConnector({
    required this.authRepository,
    required this.config,
    this.onUploadComplete,
    this.supportsTracking,
    this.supportsStatisticsReset,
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

      final version = supportsTracking?.call() == false
          ? 0
          : trackingSchemaVersion?.call() ?? currentTrackingSchemaVersion;
      final timerTransaction = transaction.crud.any((entry) => entry.table == 'reading_timers');
      final deferred = transaction.crud.where((entry) {
        if (entry.table == 'statistics_resets') {
          return supportsStatisticsReset?.call() != true;
        }

        return !timerTransaction && version != currentTrackingSchemaVersion && trackingTableNames.contains(entry.table);
      }).toList();

      if (deferred.isNotEmpty) {
        await database.writeTransaction((tx) async {
          for (final entry in deferred) {
            final row = await tx.getOptional('SELECT payload FROM ${entry.table} WHERE id = ?', [entry.id]);
            final payload = row?['payload'] as String? ?? jsonEncode({'id': entry.id});

            // A reset staged while offline already includes any earlier queued cutoff.
            final conflict = entry.table == 'statistics_resets' ? 'IGNORE' : 'REPLACE';

            await tx.execute(
              'INSERT OR $conflict INTO tracking_staging (id, table_name, row_id, payload, deleted) VALUES (?, ?, ?, ?, ?)',
              ['${entry.table}:${entry.id}', entry.table, entry.id, payload, row == null ? 1 : 0],
            );
          }
        });
      }

      final batch = powerSyncUploadBatchFromCrud(transaction.crud.where((entry) => !deferred.contains(entry)).toList());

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

  if (entry.table == 'books') {
    json['data'] = PowerSyncBookMapper.decodeUploadData(entry.opData);
  } else if (entry.opData != null) {
    json['data'] = decodeLibraryRow(entry.opData!);
  }

  return json;
}
