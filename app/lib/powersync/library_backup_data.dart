import 'package:papyrus/powersync/library_database.dart';
import 'package:papyrus/powersync/library_row_mapper.dart';
import 'package:papyrus/powersync/papyrus_schema.dart';
import 'package:papyrus/powersync/powersync_book_mapper.dart';
import 'package:papyrus/powersync/restore_journal.dart';
import 'package:sqlite_async/sqlite_async.dart';

class BackupFailure implements Exception {
  const BackupFailure(this.message);
  final String message;
}

/// The local library tables, excluding sync staging and device timers.
/// Completed timer sessions are already in the reading activity ledger.
class LibraryBackupData {
  LibraryBackupData._(this.tables);

  static final _columns = {
    for (final table in papyrusGuestSchema.tables)
      if (libraryTableNames.contains(table.name) && table.name != 'tracking_staging')
        table.name: ['id', for (final column in table.columns) column.name],
  };

  final Map<String, List<Map<String, Object?>>> tables;
  late final books = tables['books']!.map(PowerSyncBookMapper.fromRow).toList();

  static Future<LibraryBackupData> read(LibraryDatabase library) => library.database.readTransaction((tx) async {
    if (await _hasTimer(tx)) {
      throw const BackupFailure('Finish your reading timer before exporting a backup.');
    }

    return LibraryBackupData._({
      for (final table in _columns.keys)
        table: [for (final row in await tx.getAll('SELECT * FROM $table')) Map<String, Object?>.from(row)],
    });
  });

  static Future<bool> _hasTimer(SqliteReadContext tx) async =>
      await tx.getOptional("SELECT id FROM reading_timers WHERE status = 'active' LIMIT 1") != null;

  factory LibraryBackupData.decode(Map<String, dynamic> data) {
    if (data.length != _columns.length) {
      throw const FormatException();
    }

    final tables = <String, List<Map<String, Object?>>>{};
    final identities = <String, Set<String>>{};

    for (final entry in _columns.entries) {
      final rows = (data[entry.key] as List).cast<Map<String, dynamic>>();
      final ids = <String>{};

      for (final row in rows) {
        final id = row['id'] as String;

        if (id.isEmpty || !ids.add(id) || row['owner_user_id'] != null) {
          throw const FormatException();
        }

        if (row.length != entry.value.length || !entry.value.every(row.containsKey)) {
          throw const FormatException();
        }
      }

      identities[entry.key] = ids;
      tables[entry.key] = rows;
    }

    for (final table in ['notes', 'annotations', 'bookmarks', 'book_shelves', 'book_tags']) {
      for (final row in tables[table]!) {
        if (!identities['books']!.contains(row['book_id'])) {
          throw const FormatException();
        }
      }
    }

    _checkShelves(tables['shelves']!);

    for (final (table, key, target) in [('book_shelves', 'shelf_id', 'shelves'), ('book_tags', 'tag_id', 'tags')]) {
      if (tables[table]!.any((row) => !identities[target]!.contains(row[key]))) {
        throw const FormatException();
      }
    }

    return LibraryBackupData._(tables);
  }

  static void _checkShelves(List<Map<String, Object?>> shelves) {
    final parents = {for (final row in shelves) row['id'] as String: row['parent_shelf_id'] as String?};
    final checked = <String>{};

    for (final id in parents.keys) {
      final chain = <String>{};
      String? current = id;

      while (current != null && !checked.contains(current)) {
        if (!parents.containsKey(current) || !chain.add(current)) {
          throw const FormatException();
        }

        current = parents[current];
      }

      checked.addAll(chain);
    }
  }

  /// Keep the undo records until the transaction with the new library commits.
  Future<void> restore(LibraryDatabase library, RestoreJournal journal, Future<void> Function() saveFiles) =>
      library.write((tx) async {
        await journal.commit(tx);
        await LibraryDatabase.clearLocalData(tx);

        for (final entry in _columns.entries) {
          final columns = entry.value;
          final values = [for (final row in tables[entry.key]!) columns.map((key) => row[key]).toList()];

          if (values.isNotEmpty) {
            await tx.executeBatch(
              'INSERT INTO ${entry.key} (${columns.join(', ')}) VALUES (${columns.map((_) => '?').join(', ')})',
              values,
            );
          }
        }

        await library.readSnapshot(tx);
        await saveFiles();
      });
}
