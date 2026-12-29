import 'dart:typed_data';

import 'package:papyrus/models/book.dart';
import 'package:papyrus/powersync/library_database.dart';
import 'package:papyrus/powersync/powersync_book_mapper.dart';
import 'package:sqlite_async/sqlite_async.dart';
import 'package:uuid/uuid.dart';

/// Local to the guest database and excluded from backups. SQLite commits the
/// undo records before any file changes. The library transaction then removes
/// them atomically, leaving only obsolete files to delete after commit.
class RestoreJournal {
  final _token = const Uuid().v4();

  Future<void> prepare(
    LibraryDatabase library,
    Future<void> Function(Map<String, Book>, RestoreJournalWriter) stage,
  ) => library.database.writeTransaction((tx) async {
    await tx.execute('CREATE TABLE restore_files (id TEXT, extension TEXT, original BLOB, obsolete INTEGER)');
    await tx.execute("INSERT INTO restore_files VALUES (?, 'pending', NULL, 0)", [_token]);

    final previous = {
      for (final row in await tx.getAll('SELECT id, file_format, file_hash, is_physical FROM books'))
        row['id'] as String: PowerSyncBookMapper.fromRow(row),
    };

    await stage(previous, RestoreJournalWriter(tx));
  });

  Future<void> commit(SqliteWriteContext tx) async {
    // Another tab may have recovered the journal between transactions.
    final marker = await tx.getOptional("SELECT id FROM restore_files WHERE extension = 'pending' AND id = ?", [
      _token,
    ]);

    if (marker == null) {
      throw StateError('The restore was interrupted. Try again.');
    }

    await tx.execute('DELETE FROM restore_files WHERE obsolete = 0');
  }

  /// Replay is idempotent. Leave the journal in place if storage is unavailable.
  static Future<void> recover(
    LibraryDatabase library,
    Future<void> Function(String id, String? extension, Uint8List? bytes) apply,
    Future<void> Function(Set<String> ids) deleteBooks,
  ) => library.database.writeTransaction((tx) async {
    final table = await tx.getOptional(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'restore_files'",
    );

    if (table == null) {
      return;
    }

    final pending = await tx.getOptional("SELECT id FROM restore_files WHERE extension = 'pending'");
    final entries = await tx.getAll(
      "SELECT rowid, id, extension, original IS NOT NULL AS has_bytes FROM restore_files "
      "WHERE obsolete = ? AND (extension IS NULL OR extension != 'pending')",
      [pending == null ? 1 : 0],
    );

    final removed = <String>{};

    for (final row in entries) {
      final id = row['id'] as String;
      final extension = row['extension'] as String?;

      if (row['has_bytes'] == 0 && extension != null) {
        removed.add(id);
        continue;
      }

      final original = row['has_bytes'] == 0
          ? null
          : (await tx.get('SELECT original FROM restore_files WHERE rowid = ?', [row['rowid']]))['original']
                as Uint8List;

      await apply(id, extension, original);
    }

    if (removed.isNotEmpty) {
      await deleteBooks(removed);
    }

    await tx.execute('DROP TABLE restore_files');
  });
}

class RestoreJournalWriter {
  RestoreJournalWriter(this._tx);
  final SqliteWriteContext _tx;

  // A null extension identifies a cover. Null original bytes mean delete.
  Future<void> record(String id, String? extension, Uint8List? original, {bool obsolete = false}) async {
    await _tx.execute('INSERT INTO restore_files VALUES (?, ?, ?, ?)', [id, extension, original, obsolete ? 1 : 0]);
  }
}
