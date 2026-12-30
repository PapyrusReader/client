import 'package:flutter/material.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/library_repository.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/utils/book_actions.dart';
import 'package:papyrus/widgets/library/bulk_action_bar.dart';
import 'package:papyrus/widgets/library/bulk_status_sheet.dart';
import 'package:papyrus/widgets/shelves/move_to_shelf_sheet.dart';
import 'package:papyrus/widgets/topics/manage_topics_sheet.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/shared/destructive_confirmation.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// Add all selected books to the given shelves.
Future<void> bulkAddToShelves(
  DataStore dataStore,
  Set<String> bookIds,
  List<String> shelfIds, {
  LibraryMembershipWriter? repository,
}) => dataStore.updateBookMemberships(bookIds: bookIds, shelfIds: shelfIds, additive: true, repository: repository);

Future<void> bulkRemoveFromShelf(
  DataStore dataStore,
  Set<String> bookIds,
  String shelfId, {
  LibraryMembershipWriter? repository,
}) => dataStore.updateBookMemberships(
  bookIds: bookIds,
  shelfIds: const [],
  previousShelfIds: {shelfId},
  repository: repository,
);

/// Set topics for all selected books (additive — does not remove existing).
Future<void> bulkAddTopics(
  DataStore dataStore,
  Set<String> bookIds,
  List<String> tagIds, {
  LibraryMembershipWriter? repository,
}) => dataStore.updateBookMemberships(bookIds: bookIds, tagIds: tagIds, additive: true, repository: repository);

/// Change reading status for all selected books.
void bulkChangeStatus(DataStore dataStore, Set<String> bookIds, LibraryReadingStatus status) {
  for (final bookId in bookIds) {
    final book = dataStore.getBook(bookId);

    if (book != null) {
      dataStore.updateBook(book.copyWith(readingStatus: status));
    }
  }
}

/// Toggle favorite for all selected books.
/// If any are not favorited, sets all to favorite; otherwise un-favorites all.
Future<void> bulkToggleFavorite(LibraryProvider libraryProvider, DataStore dataStore, Set<String> bookIds) async {
  final allFavorite = bookIds.every((id) {
    final book = dataStore.getBook(id);
    return book != null && libraryProvider.isBookFavorite(id, book.isFavorite);
  });

  final writes = <Future<void>>[];

  for (final bookId in bookIds) {
    final book = dataStore.getBook(bookId);

    if (book == null) {
      continue;
    }

    final currentFav = libraryProvider.isBookFavorite(bookId, book.isFavorite);

    if (allFavorite) {
      // Un-favorite all
      if (currentFav) {
        writes.add(libraryProvider.toggleFavorite(bookId, true));
      }
    } else {
      // Favorite all
      if (!currentFav) {
        writes.add(libraryProvider.toggleFavorite(bookId, false));
      }
    }
  }

  await Future.wait(writes);
}

/// Show the move-to-shelf sheet for selected books.
void handleBulkAddToShelf(BuildContext context, LibraryProvider libraryProvider) {
  final dataStore = context.read<DataStore>();
  final selectedIds = libraryProvider.selectedBookIds.toList();
  final repository = dataStore.libraryRepository?.memberships;

  MoveToShelfSheet.showBulk(
    context,
    bookIds: selectedIds,
    onSave: (shelfIds) async {
      await bulkAddToShelves(dataStore, selectedIds.toSet(), shelfIds, repository: repository);
      libraryProvider.exitSelectionMode();
    },
  );
}

/// Show the manage-topics sheet for selected books.
void handleBulkManageTopics(BuildContext context, LibraryProvider libraryProvider) {
  final dataStore = context.read<DataStore>();
  final selectedIds = libraryProvider.selectedBookIds.toList();
  final repository = dataStore.libraryRepository?.memberships;

  ManageTopicsSheet.showBulk(
    context,
    bookIds: selectedIds,
    onSave: (tagIds) async {
      await bulkAddTopics(dataStore, selectedIds.toSet(), tagIds, repository: repository);
      libraryProvider.exitSelectionMode();
    },
  );
}

/// Show the status change sheet for selected books.
void handleBulkChangeStatus(BuildContext context, LibraryProvider libraryProvider) {
  final dataStore = context.read<DataStore>();

  BulkStatusSheet.show(
    context,
    bookCount: libraryProvider.selectedCount,
    onStatusSelected: (status) {
      bulkChangeStatus(dataStore, libraryProvider.selectedBookIds, status);
      libraryProvider.exitSelectionMode();
    },
  );
}

/// Toggle favorite status for all selected books.
Future<void> handleBulkToggleFavorite(BuildContext context, LibraryProvider libraryProvider) async {
  final dataStore = context.read<DataStore>();

  try {
    await bulkToggleFavorite(libraryProvider, dataStore, libraryProvider.selectedBookIds);
    libraryProvider.exitSelectionMode();
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        snackBarAnimationStyle: AppMotion.animationStyle(context),
        const SnackBar(content: Text('Could not save favorites. Please try again.')),
      );
    }
  }
}

/// Show a confirmation dialog and delete all selected books.
Future<void> handleBulkDelete(BuildContext context, LibraryProvider libraryProvider) async {
  final deleteScope = captureBookDeleteScope(context);
  final selectedBookIds = libraryProvider.selectedBookIds;
  final count = selectedBookIds.length;

  if (count == 0 || libraryProvider.deletion != null) {
    return;
  }

  final confirmed = await showDestructiveConfirmation(
    context: context,
    title: 'Delete books?',
    message: 'Are you sure you want to delete $count ${count == 1 ? 'book' : 'books'}? This cannot be undone.',
  );

  if (!confirmed || !context.mounted) {
    return;
  }

  if (captureBookDeleteScope(context) != deleteScope) {
    return;
  }

  await libraryProvider.deleteSelection(
    selectedBookIds,
    (onProgress) => deleteLibraryBooks(
      context,
      deleteScope,
      selectedBookIds,
      onProgress: onProgress,
      onRetry: (failed) => _retryBulkDelete(context, libraryProvider, deleteScope, failed),
    ),
  );
}

void _retryBulkDelete(BuildContext context, LibraryProvider library, BookDeleteScope? scope, Set<String> failed) {
  if (!context.mounted || library.deletion != null) {
    return;
  }

  if (captureBookDeleteScope(context) != scope) {
    return;
  }

  library.enterSelectionMode();
  library.selectAll(failed);
  handleBulkDelete(context, library);
}

Widget buildBookSelectionBar(
  BuildContext context,
  LibraryProvider libraryProvider, {
  required Widget selectionToggle,
  VoidCallback? onRemoveFromShelf,
}) {
  final colorScheme = Theme.of(context).colorScheme;
  final compact = MediaQuery.sizeOf(context).width < 360;
  final deletion = libraryProvider.deletion;

  final actions = BulkActionBar(
    enabled: libraryProvider.selectedCount > 0,
    onAddToShelf: () => handleBulkAddToShelf(context, libraryProvider),
    onManageTopics: () => handleBulkManageTopics(context, libraryProvider),
    onChangeStatus: () => handleBulkChangeStatus(context, libraryProvider),
    onToggleFavorite: () => handleBulkToggleFavorite(context, libraryProvider),
    onDelete: onRemoveFromShelf == null ? () => handleBulkDelete(context, libraryProvider) : null,
    onRemoveFromShelf: onRemoveFromShelf,
  );

  return Container(
    decoration: BoxDecoration(
      color: colorScheme.surface,
      border: Border(top: BorderSide(color: colorScheme.outlineVariant)),
    ),
    child: SafeArea(
      child: deletion != null
          ? _DeletionProgress(deletion: deletion)
          : SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: compact ? Spacing.xs : Spacing.md, vertical: Spacing.sm),
              child: Row(
                spacing: Spacing.xs,
                children: [
                  selectionToggle,
                  actions,
                ],
              ),
            ),
    ),
  );
}

class _DeletionProgress extends StatelessWidget {
  const _DeletionProgress({required this.deletion});

  final BookDeletion deletion;

  @override
  Widget build(BuildContext context) {
    final total = deletion.ids.length;
    final actionHeight = kMinInteractiveDimension + Theme.of(context).visualDensity.baseSizeAdjustment.dy;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Spacing.md, vertical: Spacing.sm),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: actionHeight),
        child: ValueListenableBuilder<int>(
          valueListenable: deletion,
          builder: (context, current, _) => Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: Spacing.sm,
            children: [
              Text(total == 1 ? 'Deleting book…' : 'Deleting $current of $total books…'),
              AppLinearProgressIndicator(value: total == 1 ? null : (current - 1) / total),
            ],
          ),
        ),
      ),
    );
  }
}
