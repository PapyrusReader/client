import 'dart:async';
import 'dart:typed_data';

import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/media/history_thumbnail.dart';
import 'package:papyrus/media/media_upload_queue.dart';

typedef DeleteBookMedia = Future<void> Function(String id);

Future<Set<String>> deleteBooksWithMediaCleanup({
  required DataStore dataStore,
  required MediaUploadQueue mediaUploadQueue,
  required Set<String> bookIds,
  required Future<void> Function(Set<String> ids, bool Function() isCurrent) deleteBookFiles,
  Future<Uint8List?> Function(String bookId, String? coverId)? loadCover,
  DeleteBookMedia? deletePendingCover,
  DeleteBookMedia? deleteGuestCover,
  DeleteBookMedia? deleteCoverFile,
  void Function(int current)? onProgress,
}) async {
  final repository = dataStore.requireBookRepository();
  final mediaScope = mediaUploadQueue.activeScope;
  final covers = <String, String?>{};
  final hashesByBook = <String, String>{};
  final history = dataStore.booksWithHistory;
  final thumbnails = <String, String?>{};

  bool isCurrent() => dataStore.isBookRepositoryCurrent(repository) && mediaUploadQueue.activeScope == mediaScope;

  for (final (index, id) in bookIds.indexed) {
    if (!isCurrent()) {
      return {};
    }

    onProgress?.call(index + 1);
    final book = dataStore.getBook(id);
    final completed = book?.completedAt;
    final coverId = book?.coverMediaId;
    covers[id] = coverId;

    try {
      final thumbnail =
          loadCover != null &&
              ((completed != null && dataStore.isAfterStatisticsReset(completed)) || history.contains(id))
          ? await historyThumbnail(() => loadCover(id, coverId))
          : null;

      if (!isCurrent()) {
        return {};
      }

      final hash = await dataStore.prepareBookDeletion(repository, id);

      if (hash != null) {
        hashesByBook[id] = hash;
      }

      thumbnails[id] = thumbnail;
    } catch (_) {
      // Keep books that could not be prepared selected for retry.
    }
  }

  if (!isCurrent() || thumbnails.isEmpty) {
    return {};
  }

  final deleted = await _commit(dataStore, repository, thumbnails, hashesByBook, isCurrent);

  if (!isCurrent() || deleted.isEmpty) {
    return {};
  }

  // Keep the files, covers and uploads intact until the library write succeeds.
  await _bestEffort(() => mediaUploadQueue.removeTasksForBooks(deleted));

  Future<void> cleanup() async {
    if (isCurrent()) {
      await _bestEffort(() => deleteBookFiles(deleted, isCurrent));
    }

    for (final id in deleted) {
      if (!isCurrent()) {
        return;
      }

      if (deletePendingCover != null) {
        await _bestEffort(() => deletePendingCover(id));
      }

      if (deleteGuestCover != null && isCurrent()) {
        await _bestEffort(() => deleteGuestCover(id));
      }

      final coverId = covers[id];

      if (coverId != null && deleteCoverFile != null && isCurrent()) {
        await _bestEffort(() => deleteCoverFile(coverId));
      }
    }
  }

  if (bookIds.length == 1) {
    await cleanup();
  } else {
    unawaited(cleanup());
  }

  return deleted;
}

Future<Set<String>> _commit(
  DataStore store,
  BookRepository repository,
  Map<String, String?> thumbnails,
  Map<String, String> hashesByBook,
  bool Function() isCurrent,
) async {
  if (repository is BulkBookRepository || thumbnails.length == 1) {
    try {
      await store.deletePreparedBooks(repository, thumbnails, hashesByBook, isCurrent: isCurrent);
      return thumbnails.keys.toSet();
    } catch (_) {
      // A failed transaction leaves the entire batch available for retry.
      return {};
    }
  }

  final deleted = <String>{};

  for (final entry in thumbnails.entries) {
    if (!isCurrent()) {
      break;
    }

    try {
      await store.deletePreparedBooks(
        repository,
        {entry.key: entry.value},
        {entry.key: ?hashesByBook[entry.key]},
        isCurrent: isCurrent,
      );
      deleted.add(entry.key);
    } catch (_) {
      // Repositories without batch support may reject individual books.
    }
  }

  return deleted;
}

Future<void> _bestEffort(Future<void> Function() cleanup) async {
  try {
    await cleanup();
  } catch (_) {
    // The library write has already succeeded. Continue with the remaining cleanup.
  }
}
