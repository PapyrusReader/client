import 'package:papyrus/models/book.dart';
import 'package:papyrus/powersync/powersync_book_mapper.dart';
import 'package:sqlite_async/sqlite_async.dart';

/// Account deletes stay local until the server supplies its read-only projection.
class RemovedBooks {
  const RemovedBooks({required this.synced});
  final bool synced;

  String get _local => synced ? 'local_removed_books' : 'removed_books';

  DateTime? _afterReset(Object? value, DateTime? cutoff) {
    if (value is! String) {
      return null;
    }

    final date = DateTime.tryParse(value);
    if (date == null || cutoff == null) {
      return date;
    }

    return date.isAfter(cutoff) ? date : null;
  }

  Future<void> retain(SqliteWriteContext tx, String ids, DateTime? cutoff, Map<String, String?> thumbnails) async {
    final sessions = await tx.getAll(
      r"""
      WITH selected AS (SELECT value FROM json_each(?))
      SELECT json_extract(payload, '$.book_id') AS id, json_extract(payload, '$.end_time') AS ended FROM (
        SELECT payload FROM reading_activities
        UNION ALL
        SELECT payload FROM tracking_staging WHERE table_name IN ('reading_activities','reader_draft') AND deleted = 0
      ) WHERE json_extract(payload, '$.book_id') IN selected AND coalesce(json_extract(payload, '$.kind'), 'reading') != 'reversal'
      UNION ALL SELECT id, completed_at FROM books WHERE id IN selected AND completed_at IS NOT NULL
      """,
      [ids],
    );

    final latestByBook = <String, DateTime>{};

    for (final session in sessions) {
      final end = _afterReset(session['ended'], cutoff);

      if (end == null) {
        continue;
      }

      final id = session['id'] as String;
      final latest = latestByBook[id];

      if (latest == null || end.isAfter(latest)) {
        latestByBook[id] = end;
      }
    }

    for (final entry in latestByBook.entries) {
      final id = entry.key;

      await tx.execute(
        """
      INSERT OR REPLACE INTO $_local
        (id, title, author, co_authors, completed_at, file_format, is_physical, custom_metadata, cover_image_url, cover_media_id, last_read_at)
      SELECT id, title, author, co_authors, completed_at, file_format, is_physical,
        json_object('genre', json_extract(custom_metadata, '\$.genre')),
        COALESCE(?, cover_image_url), cover_media_id, ?
      FROM books WHERE id = ?
      """,
        [thumbnails[id], entry.value.toUtc().toIso8601String(), id],
      );
    }
  }

  Future<Map<String, Book>> load(SqliteReadContext tx, Set<String> visible, DateTime? cutoff) async {
    final books = <String, Book>{};

    for (final table in [if (synced) _local, 'removed_books']) {
      // A local preview belongs only to a queued deletion or a retained server row.
      // Once a restore replaces the history, old completed books must disappear.
      final query = table == 'local_removed_books'
          ? '''
        SELECT * FROM local_removed_books
        WHERE id IN (SELECT id FROM removed_books)
           OR id IN (SELECT json_extract(data, '\$.id') FROM ps_crud
                     WHERE json_extract(data, '\$.type') = 'books' AND json_extract(data, '\$.op') = 'DELETE')
      '''
          : 'SELECT * FROM removed_books';
      for (final row in await tx.getAll(query)) {
        final id = row['id'] as String;
        if (!visible.contains(id) && _afterReset(row['completed_at'], cutoff) == null) {
          continue;
        }

        final book = PowerSyncBookMapper.fromRow(Map<String, Object?>.from(row));
        final localCover = books[id]?.coverUrl;
        books[id] = localCover?.startsWith('data:') == true ? book.copyWith(coverUrl: localCover) : book;
      }
    }

    return books;
  }

  Future<void> prune(SqliteWriteContext tx, DateTime cutoff) async {
    for (final row in await tx.getAll('SELECT id, last_read_at FROM $_local')) {
      if (_afterReset(row['last_read_at'], cutoff) == null) {
        await tx.execute('DELETE FROM $_local WHERE id = ?', [row['id']]);
      }
    }
  }
}
