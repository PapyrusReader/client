import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:papyrus/widgets/add_book/book_import_batch_item.dart';
import 'package:papyrus/widgets/add_book/book_import_drop_zone.dart';
import 'package:papyrus/widgets/add_book/book_import_item_card.dart';
import 'package:papyrus/widgets/add_book/book_import_sheet_actions.dart';

class BookImportSelectingSection extends StatelessWidget {
  const BookImportSelectingSection({
    super.key,
    required this.files,
    required this.readableFiles,
    required this.isPicking,
    required this.onBrowse,
    required this.onDroppedFiles,
    required this.onRemoveFile,
    required this.onClearSelection,
    required this.onStartImport,
    required this.onClose,
    this.pickerError,
    this.scrollController,
  });

  final List<SelectedBookFile> files;
  final List<SelectedBookFile> readableFiles;
  final bool isPicking;
  final String? pickerError;
  final ScrollController? scrollController;
  final VoidCallback onBrowse;
  final DroppedBookFilesCallback onDroppedFiles;
  final ValueChanged<SelectedBookFile> onRemoveFile;
  final VoidCallback onClearSelection;
  final VoidCallback onStartImport;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final hasFiles = files.isNotEmpty;

    return AppBottomSheet(
      headerKey: const Key('add-book-sheet-header'),
      footerKey: const Key('add-book-sheet-footer'),
      expandOnScroll: false,
      scrollable: false,
      contentPadding: EdgeInsets.zero,
      title: 'Import books',
      canClose: true,
      onClose: onClose,
      body: hasFiles ? _buildFileList(context) : _buildBrowseOnly(context),
      footer: BookImportSheetActions(
        primary: FilledButton(
          onPressed: !isPicking && readableFiles.isNotEmpty ? onStartImport : null,
          child: const Text('Import'),
        ),
        secondary: OutlinedButton(onPressed: onClose, child: const Text('Cancel')),
      ),
    );
  }

  Widget _buildBrowseOnly(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.all(Spacing.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: BookImportDropZone(isPicking: isPicking, onBrowse: onBrowse, onDroppedFiles: onDroppedFiles),
          ),
          if (pickerError case final message?) ...[
            const SizedBox(height: Spacing.sm),
            Semantics(
              liveRegion: true,
              child: Text(message, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.error)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFileList(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return ListView.builder(
      shrinkWrap: true,
      controller: scrollController,
      padding: const EdgeInsets.symmetric(horizontal: Spacing.lg, vertical: Spacing.md),
      itemCount: files.length + 1,
      itemBuilder: (context, index) {
        if (index > 0) {
          final file = files[index - 1];
          return BookImportItemCard.selected(file: file, onRemove: () => onRemoveFile(file), showDivider: index > 1);
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (pickerError case final message?) ...[
              Semantics(
                liveRegion: true,
                child: Text(message, style: TextStyle(color: colorScheme.error, fontSize: 13)),
              ),
              const SizedBox(height: Spacing.sm),
            ],
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: Spacing.sm,
              children: [
                Text(
                  '${files.length} ${files.length == 1 ? 'file' : 'files'} selected',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                Wrap(
                  spacing: Spacing.sm,
                  children: [
                    TextButton(onPressed: isPicking ? null : onBrowse, child: const Text('Add files')),
                    TextButton(onPressed: isPicking ? null : onClearSelection, child: const Text('Reset')),
                  ],
                ),
              ],
            ),
            const SizedBox(height: Spacing.sm),
          ],
        );
      },
    );
  }
}

class BookImportProcessingSection extends StatelessWidget {
  const BookImportProcessingSection({
    super.key,
    required this.items,
    required this.isClosing,
    required this.anyProcessing,
    required this.onRetry,
    required this.onRemove,
    required this.onClose,
    this.scrollController,
  });

  final List<BookImportBatchItem> items;
  final bool isClosing;
  final bool anyProcessing;
  final ScrollController? scrollController;
  final ValueChanged<String> onRetry;
  final ValueChanged<String> onRemove;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return AppBottomSheet(
      headerKey: const Key('add-book-sheet-header'),
      footerKey: const Key('add-book-sheet-footer'),
      expandOnScroll: false,
      scrollable: false,
      contentPadding: EdgeInsets.zero,
      title: 'Importing books',
      canClose: !isClosing,
      onClose: onClose,
      body: ListView.builder(
        shrinkWrap: true,
        controller: scrollController,
        padding: const EdgeInsets.symmetric(horizontal: Spacing.lg, vertical: Spacing.md),
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];

          return BookImportItemCard(
            key: ValueKey(item.id),
            item: item,
            showDivider: index > 0,
            onRetry: isClosing ? null : () => onRetry(item.id),
            onRemove: isClosing ? null : () => onRemove(item.id),
          );
        },
      ),
      footer: BookImportSheetActions(
        primary: OutlinedButton(onPressed: isClosing || anyProcessing ? null : onClose, child: const Text('Close')),
      ),
    );
  }
}

class BookImportSummarySection extends StatelessWidget {
  const BookImportSummarySection({
    super.key,
    required this.items,
    required this.failureCount,
    required this.isClosing,
    required this.onRetry,
    required this.onRetryFailed,
    required this.onDone,
    this.scrollController,
  });

  final List<BookImportBatchItem> items;
  final int failureCount;
  final bool isClosing;
  final ScrollController? scrollController;
  final ValueChanged<String> onRetry;
  final VoidCallback onRetryFailed;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final hasFailures = failureCount > 0;

    return AppBottomSheet(
      headerKey: const Key('add-book-sheet-header'),
      footerKey: const Key('add-book-sheet-footer'),
      expandOnScroll: false,
      scrollable: false,
      contentPadding: EdgeInsets.zero,
      title: 'Import complete',
      canClose: !isClosing,
      onClose: onDone,
      body: ListView.builder(
        shrinkWrap: true,
        controller: scrollController,
        padding: const EdgeInsets.symmetric(horizontal: Spacing.lg, vertical: Spacing.md),
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];

          return BookImportItemCard(
            key: ValueKey(item.id),
            item: item,
            showDivider: index > 0,
            onRetry: hasFailures && !isClosing ? () => onRetry(item.id) : null,
          );
        },
      ),
      footer: BookImportSheetActions(
        primary: FilledButton(onPressed: isClosing ? null : onDone, child: const Text('Done')),
        secondary: hasFailures
            ? OutlinedButton(onPressed: isClosing ? null : onRetryFailed, child: Text('Retry $failureCount failed'))
            : null,
      ),
    );
  }
}
