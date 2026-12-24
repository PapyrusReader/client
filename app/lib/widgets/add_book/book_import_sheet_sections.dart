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
          return _FileSelectCard(file: file, onRemove: () => onRemoveFile(file));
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
      body: ListView.separated(
        shrinkWrap: true,
        controller: scrollController,
        padding: const EdgeInsets.symmetric(horizontal: Spacing.lg, vertical: Spacing.md),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(height: Spacing.xs),
        itemBuilder: (context, index) {
          final item = items[index];

          return BookImportItemCard(
            key: ValueKey(item.id),
            item: item,
            presentation: BookImportItemCardPresentation.progress,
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
            presentation: BookImportItemCardPresentation.summary,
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

class _FileSelectCard extends StatelessWidget {
  const _FileSelectCard({required this.file, required this.onRemove});

  final SelectedBookFile file;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final readable = file.bytes != null;
    final sizeText = file.bytes != null ? _formatSize(file.bytes!.length) : 'Unknown size';

    return Container(
      margin: const EdgeInsets.only(bottom: Spacing.sm),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      padding: const EdgeInsets.symmetric(horizontal: Spacing.md, vertical: Spacing.sm),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: readable ? colorScheme.primaryContainer : colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(
              readable ? _iconForExtension(file.name) : Icons.error_outline,
              size: 20,
              color: readable ? colorScheme.onPrimaryContainer : colorScheme.onErrorContainer,
            ),
          ),
          const SizedBox(width: Spacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(file.name, style: textTheme.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(
                  readable ? sizeText : 'Unreadable',
                  style: textTheme.bodySmall?.copyWith(
                    color: readable ? colorScheme.onSurfaceVariant : colorScheme.error,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Remove ${file.name}',
            onPressed: onRemove,
            icon: const Icon(Icons.close, size: 20),
            constraints: const BoxConstraints(
              minWidth: TouchTargets.mobileRecommended,
              minHeight: TouchTargets.mobileRecommended,
            ),
          ),
        ],
      ),
    );
  }
}

String _formatSize(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }

  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }

  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

IconData _iconForExtension(String name) {
  final extension = name.toLowerCase().split('.').last;

  return switch (extension) {
    'pdf' => Icons.picture_as_pdf,
    'epub' || 'mobi' || 'azw3' => Icons.menu_book,
    'cbz' || 'cbr' => Icons.folder_zip,
    'txt' => Icons.text_snippet,
    _ => Icons.insert_drive_file,
  };
}
