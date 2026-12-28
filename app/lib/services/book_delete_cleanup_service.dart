import 'dart:typed_data';

import 'package:papyrus/media/history_thumbnail.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/media/media_upload_queue.dart';

typedef DeleteBookFile = Future<void> Function(String bookId);
typedef DeleteBookCover = Future<void> Function(String bookId);
typedef DeleteCoverFile = Future<void> Function(String mediaId);

Future<void> deleteBookWithMediaCleanup({
  required DataStore dataStore,
  required MediaUploadQueue mediaUploadQueue,
  required String bookId,
  required DeleteBookFile deleteBookFile,
  String? coverMediaId,
  Future<Uint8List?> Function()? loadCover,
  DeleteBookCover? deletePendingCover,
  DeleteBookCover? deleteGuestCover,
  DeleteCoverFile? deleteCoverFile,
}) async {
  final repository = dataStore.requireBookRepository();
  final mediaScope = mediaUploadQueue.activeScope;

  bool isCurrent() => dataStore.isBookRepositoryCurrent(repository) && mediaUploadQueue.activeScope == mediaScope;

  // Keep the file, covers and pending uploads intact if the library write fails.
  final completed = dataStore.getBook(bookId)?.completedAt;
  final thumbnail =
      loadCover != null &&
          ((completed != null && dataStore.isAfterStatisticsReset(completed)) || dataStore.hasHistory(bookId))
      ? await historyThumbnail(loadCover)
      : null;
  if (!isCurrent()) throw StateError('The selected library changed.');
  await dataStore.deleteBookAndWait(bookId, thumbnail: thumbnail);

  if (!isCurrent()) {
    return;
  }

  await _bestEffort(() => mediaUploadQueue.removeTasksForBook(bookId));

  if (deletePendingCover != null && isCurrent()) {
    await _bestEffort(() => deletePendingCover(bookId));
  }

  if (deleteGuestCover != null && isCurrent()) {
    await _bestEffort(() => deleteGuestCover(bookId));
  }

  if (coverMediaId != null && deleteCoverFile != null && isCurrent()) {
    await _bestEffort(() => deleteCoverFile(coverMediaId));
  }

  if (isCurrent()) {
    await _bestEffort(() => deleteBookFile(bookId));
  }
}

Future<void> _bestEffort(Future<void> Function() cleanup) async {
  try {
    await cleanup();
  } catch (_) {
    // The library write has already succeeded. Continue with the remaining cleanup.
  }
}
