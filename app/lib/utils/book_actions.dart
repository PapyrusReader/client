import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/media/media_cache_service.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/services/book_delete_cleanup_service.dart';
import 'package:papyrus/services/book_download_service.dart';
import 'package:papyrus/services/book_import_service_stub.dart'
    if (dart.library.js_interop) 'package:papyrus/services/book_import_service.dart';
import 'package:papyrus/widgets/context_menu/book_context_menu.dart';
import 'package:papyrus/widgets/shelves/move_to_shelf_sheet.dart';
import 'package:papyrus/widgets/topics/manage_topics_sheet.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/themes/app_motion.dart';

/// Show the book context menu with standard actions.
///
/// This helper centralizes the context menu logic used by book cards and list items.
/// The [position] parameter determines where the menu appears; if null, it will
/// be positioned at the center of the screen.
void showBookContextMenu({
  required BuildContext context,
  required Book book,
  Offset? position,
  VoidCallback? onRemoveFromShelf,
}) {
  final libraryProvider = context.read<LibraryProvider>();
  final deleteScope = captureBookDeleteScope(context);
  final isFavorite = libraryProvider.isBookFavorite(book.id, book.isFavorite);

  BookContextMenu.show(
    context: context,
    book: book,
    isFavorite: isFavorite,
    tapPosition: position,
    onRemoveFromShelf: onRemoveFromShelf,
    onSelect: () {
      libraryProvider.enterSelectionMode(book.id);
    },
    onFavoriteToggle: () {
      toggleBookFavorite(context, book.id, isFavorite);
    },
    onEdit: () {
      context.pushNamed('BOOK_EDIT', pathParameters: {'bookId': book.id});
    },
    onMoveToShelf: () {
      _showMoveToShelfSheet(context, book);
    },
    onManageTopics: () {
      _showManageTopicsSheet(context, book);
    },
    onStatusChange: (status) {
      final dataStore = context.read<DataStore>();
      final currentBook = dataStore.getBook(book.id);

      if (currentBook == null) {
        return;
      }

      dataStore.updateBook(currentBook.copyWith(readingStatus: status));
    },
    onDownload: () {
      unawaited(downloadBookFile(context, book));
    },
    onDelete: () async {
      if (context.mounted) {
        await deleteLibraryBooks(context, deleteScope, {book.id});
      }
    },
  );
}

typedef BookDeleteScope = ({BookRepository repository, MediaStorageScope? mediaScope});

BookDeleteScope? captureBookDeleteScope(BuildContext context) {
  final store = context.read<DataStore?>();
  final queue = context.read<MediaUploadQueue?>();

  if (store == null || queue == null) {
    return null;
  }

  try {
    return (repository: store.requireBookRepository(), mediaScope: queue.activeScope);
  } on StateError {
    // The library may be closing while the menu opens.
    return null;
  }
}

Future<Set<String>> deleteLibraryBooks(
  BuildContext context,
  BookDeleteScope? deleteScope,
  Set<String> bookIds, {
  void Function(int current)? onProgress,
  ValueChanged<Set<String>>? onRetry,
}) async {
  if (deleteScope == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      snackBarAnimationStyle: AppMotion.animationStyle(context),
      const SnackBar(content: Text('Your library is unavailable. Please try again.')),
    );

    return {};
  }

  final dataStore = context.read<DataStore>();
  final queue = context.read<MediaUploadQueue>();
  final importService = context.read<BookImportService>();
  final scope = deleteScope.mediaScope;
  bool isCurrent() => dataStore.isBookRepositoryCurrent(deleteScope.repository) && queue.activeScope == scope;

  if (!isCurrent()) {
    return {};
  }

  final deleted = await deleteBooksWithMediaCleanup(
    dataStore: dataStore,
    mediaUploadQueue: queue,
    bookIds: bookIds,
    onProgress: onProgress,
    loadCover: (bookId, coverId) async {
      if (scope == null) {
        return importService.getGuestCoverFile(bookId);
      }

      final pending = await importService.getPendingCoverFile(scope, bookId);

      if (pending != null || coverId == null) {
        return pending;
      }

      return importService.getCoverFile(scope, coverId);
    },
    deleteBookFiles: (ids, isCurrent) => importService.deleteBookFiles(ids, isCurrent: isCurrent),
    deletePendingCover: scope == null ? null : (id) => importService.deletePendingCoverFile(scope, id),
    deleteGuestCover: scope == null ? importService.deleteGuestCoverFile : null,
    deleteCoverFile: scope == null ? null : (id) => importService.deleteCoverFile(scope, id),
  );

  if (!isCurrent()) {
    return deleted;
  }

  final failed = bookIds.length - deleted.length;

  if (failed > 0 && context.mounted) {
    final description = bookIds.length == 1 ? 'this book' : '$failed of ${bookIds.length} books';

    ScaffoldMessenger.of(context).showSnackBar(
      snackBarAnimationStyle: AppMotion.animationStyle(context),
      SnackBar(
        content: Text('Could not delete $description. Please try again.'),
        action: onRetry == null
            ? null
            : SnackBarAction(label: 'Retry', onPressed: () => onRetry(bookIds.difference(deleted))),
      ),
    );
  }

  return deleted;
}

Future<void> toggleBookFavorite(BuildContext context, String bookId, bool currentFavorite) async {
  try {
    await context.read<LibraryProvider>().toggleFavorite(bookId, currentFavorite);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        snackBarAnimationStyle: AppMotion.animationStyle(context),
        const SnackBar(content: Text('Could not save favorite. Please try again.')),
      );
    }
  }
}

Future<void> downloadBookFile(BuildContext context, Book book) async {
  final store = context.read<DataStore>();
  final repository = store.requireBookRepository();
  final messenger = ScaffoldMessenger.of(context);
  final importService = context.read<BookImportService>();
  final mediaCacheService = context.read<MediaCacheService>();
  final downloadService = context.read<BookDownloadService>();

  final animation = AppMotion.animationStyle(context);
  bool isCurrent() => context.mounted && store.isBookRepositoryCurrent(repository);

  void retry() {
    if (isCurrent()) {
      unawaited(downloadBookFile(context, book));
    }
  }

  messenger.showSnackBar(
    snackBarAnimationStyle: animation,
    const SnackBar(content: Text('Preparing download...')),
  );

  try {
    final bytes = await mediaCacheService.ensureBookFileCached(
      book,
      readLocalBookFile: importService.getBookFile,
      writeLocalBookFile: importService.storeBookFile,
      downloadMedia: (assetId) {
        if (!isCurrent()) {
          throw StateError('Library changed during download');
        }

        return context.read<AuthProvider>().downloadMedia(assetId);
      },
    );

    if (!isCurrent()) {
      return;
    }

    final result = await downloadService.saveBookFile(book: book, bytes: bytes);

    if (!isCurrent()) {
      return;
    }

    messenger.hideCurrentSnackBar();

    if (result.saved) {
      messenger.showSnackBar(
        snackBarAnimationStyle: animation,
        SnackBar(content: Text('Downloaded "${book.title}"')),
      );
    } else {
      messenger.showSnackBar(
        snackBarAnimationStyle: animation,
        const SnackBar(content: Text('Download canceled')),
      );
    }
  } catch (error) {
    if (!isCurrent()) {
      return;
    }

    messenger.hideCurrentSnackBar();

    final unavailable = isServiceUnavailable(error);

    messenger.showSnackBar(
      snackBarAnimationStyle: animation,
      SnackBar(
        content: Text(unavailable ? bookDownloadUnavailableMessage : 'Could not download this book file.'),
        action: unavailable ? SnackBarAction(label: 'Retry', onPressed: retry) : null,
      ),
    );
  }
}

/// Shows the manage topics sheet and handles topic assignments.
void _showManageTopicsSheet(BuildContext context, Book book) {
  final dataStore = context.read<DataStore>();
  final currentTagIds = dataStore.getTagIdsForBook(book.id).toSet();
  final repository = dataStore.libraryRepository?.memberships;
  final bookId = book.id;

  ManageTopicsSheet.show(
    context,
    book: book,
    onSave: (newTagIds) => dataStore.updateBookMemberships(
      bookIds: {bookId},
      tagIds: newTagIds,
      previousTagIds: currentTagIds,
      repository: repository,
    ),
  );
}

/// Shows the move to shelf sheet and handles shelf assignments.
void _showMoveToShelfSheet(BuildContext context, Book book) {
  final dataStore = context.read<DataStore>();
  final currentShelfIds = dataStore.getShelfIdsForBook(book.id).toSet();
  final repository = dataStore.libraryRepository?.memberships;
  final bookId = book.id;

  MoveToShelfSheet.show(
    context,
    book: book,
    onSave: (newShelfIds) => dataStore.updateBookMemberships(
      bookIds: {bookId},
      shelfIds: newShelfIds,
      previousShelfIds: currentShelfIds,
      repository: repository,
    ),
  );
}
