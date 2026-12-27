import 'package:papyrus/models/book.dart';
import 'package:papyrus/powersync/powersync_book_mapper.dart';
import 'package:sqlite_async/sqlite_async.dart';

/// Account deletes stay local until the server supplies its read-only projection.
class RemovedBooks {
  const RemovedBooks({required this.synced});
  final bool synced;

  String get _local => synced ? 'local_removed_books' : 'removed_books';

  Future<void> retain(SqliteWriteContext tx, String id, DateTime? cutoff, String? thumbnail) async {
    final sessions = await tx.getAll(
      r"""
      SELECT json_extract(payload, '$.end_time') AS ended FROM (
        SELECT payload FROM reading_activities
        UNION ALL
        SELECT payload FROM tracking_staging WHERE table_name = 'reading_activities' AND deleted = 0
      ) WHERE json_extract(payload, '$.book_id') = ? AND coalesce(json_extract(payload, '$.kind'), 'reading') != 'reversal'
      UNION ALL SELECT completed_at FROM books WHERE id = ? AND completed_at IS NOT NULL
      """,
      [id, id],
    );

    DateTime? latest;
    for (final session in sessions) {
      final end = DateTime.parse(session['ended'] as String);
      if (latest == null || end.isAfter(latest)) latest = end;
    }
    if (latest == null || (cutoff != null && !latest.isAfter(cutoff))) return;

    await tx.execute(
      """
      INSERT OR REPLACE INTO $_local
        (id, title, author, co_authors, completed_at, file_format, is_physical, custom_metadata, cover_image_url, cover_media_id, last_read_at)
      SELECT id, title, author, co_authors, completed_at, file_format, is_physical,
        json_object('genre', json_extract(custom_metadata, '\$.genre')),
        COALESCE(?, cover_image_url), cover_media_id, ?
      FROM books WHERE id = ?
      """,
      [thumbnail, latest.toUtc().toIso8601String(), id],
    );
  }

  Future<Map<String, Book>> load(SqliteReadContext tx, Set<String> visible, DateTime? cutoff) async {
    final books = <String, Book>{};
    for (final table in [if (synced) _local, 'removed_books']) {
      for (final row in await tx.getAll('SELECT * FROM $table')) {
        final id = row['id'] as String;
        final completed = DateTime.tryParse(row['completed_at'] as String? ?? '');
        if (!visible.contains(id) && (completed == null || (cutoff != null && !completed.isAfter(cutoff)))) continue;
        final localCover = books[id]?.coverUrl;
        final book = PowerSyncBookMapper.fromRow(Map<String, Object?>.from(row));
        books[id] = localCover != null && localCover.startsWith('data:') ? book.copyWith(coverUrl: localCover) : book;
      }
    }
    return books;
  }

  Future<void> prune(SqliteWriteContext tx, DateTime cutoff) async {
    for (final row in await tx.getAll('SELECT id, last_read_at FROM $_local')) {
      if (!DateTime.parse(row['last_read_at'] as String).isAfter(cutoff)) {
        await tx.execute('DELETE FROM $_local WHERE id = ?', [row['id']]);
      }
    }
  }
}
