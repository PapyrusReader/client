import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/add_book/book_import_batch_item.dart';
import 'package:papyrus/widgets/book/cover_loading_placeholder.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// Keeps the book and its status in the same positions throughout import.
class BookImportItemCard extends StatelessWidget {
  const BookImportItemCard.selected({
    super.key,
    required this.file,
    required this.onRemove,
    this.showDivider = false,
  }) : item = null,
       onRetry = null;

  BookImportItemCard({
    super.key,
    required BookImportBatchItem item,
    this.onRetry,
    this.onRemove,
    this.showDivider = false,
  }) : item = item,
       file = item.file;

  static const _inlineStatusWidth = 420.0;

  final SelectedBookFile file;
  final BookImportBatchItem? item;
  final VoidCallback? onRetry;
  final VoidCallback? onRemove;
  final bool showDivider;

  String get _title {
    final title = item?.result?.title.trim();
    return title == null || title.isEmpty ? file.name : title;
  }

  String? get _error => switch (item?.status) {
    null when file.bytes == null => 'Could not read this file.',
    BookImportBatchStatus.processingFailed => item?.errorMessage ?? 'Could not read this file.',
    BookImportBatchStatus.commitFailed => item?.errorMessage ?? 'Could not save to library.',
    _ => null,
  };

  String? get _stage => switch (item?.status) {
    BookImportBatchStatus.queued => 'Preparing…',
    BookImportBatchStatus.processing => 'Extracting metadata…',
    BookImportBatchStatus.ready => 'Ready',
    BookImportBatchStatus.adding => 'Saving to library…',
    BookImportBatchStatus.added => 'Imported',
    _ => null,
  };

  String _detail(bool compact) {
    final author = item?.result?.author.trim();
    final stage = _stage;

    if (compact && stage != null && item?.status != BookImportBatchStatus.added) {
      return stage;
    }

    if (author != null && author.isNotEmpty) {
      return author;
    }

    if (compact && stage != null) {
      return stage;
    }

    final size = item?.result?.fileSize ?? file.bytes?.length;
    return size == null ? 'Unreadable' : _formatSize(size);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < _inlineStatusWidth * MediaQuery.textScalerOf(context).scale(1);
        final detail = _detail(compact);
        final error = _error;

        return DecoratedBox(
          decoration: BoxDecoration(
            border: showDivider ? Border(top: BorderSide(color: colors.outlineVariant)) : null,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    _ImportCover(file: file, item: item),
                    const SizedBox(width: Spacing.md),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: Spacing.xs,
                        children: [
                          Tooltip(
                            message: _title,
                            excludeFromSemantics: true,
                            child: Text(
                              _title,
                              style: theme.textTheme.titleSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (error != null && !compact)
                            InlineError(error)
                          else if (error == null || file.bytes != null)
                            Tooltip(
                              message: detail,
                              excludeFromSemantics: true,
                              child: Text(
                                detail,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: Spacing.sm),
                    _trailing(context, compact),
                  ],
                ),
                if (error != null && compact) ...[
                  const SizedBox(height: Spacing.xs),
                  InlineError(error),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _trailing(BuildContext context, bool compact) {
    final theme = Theme.of(context);
    final stage = _stage;

    if (!compact && item?.canRetry == true && onRetry != null) {
      return TextButton(onPressed: onRetry, child: const Text('Retry'));
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!compact && stage != null)
          Text(stage, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.primary)),
        SizedBox.square(
          dimension: TouchTargets.mobileRecommended,
          child: _control(context, compact),
        ),
      ],
    );
  }

  Widget _control(BuildContext context, bool compact) {
    final colors = Theme.of(context).colorScheme;
    final status = item?.status;
    final failed = item?.canRetry == true;

    if (failed && onRetry != null) {
      return IconButton(tooltip: 'Retry', onPressed: onRetry, color: colors.primary, icon: const Icon(Icons.refresh));
    }

    if (onRemove != null && (status == null || status == BookImportBatchStatus.ready || failed)) {
      return IconButton(
        onPressed: onRemove,
        color: colors.onSurfaceVariant,
        icon: Icon(Icons.close, size: 20, semanticLabel: 'Remove ${file.name}'),
      );
    }

    final icon = switch (status) {
      BookImportBatchStatus.queued => Icon(Icons.schedule, color: colors.onSurfaceVariant, size: 20),
      BookImportBatchStatus.processing || BookImportBatchStatus.adding =>
        AppMotion.disabled(context)
            ? Icon(Icons.hourglass_empty_rounded, color: colors.primary, size: 20)
            : const SizedBox.square(dimension: 18, child: AppCircularProgressIndicator(strokeWidth: 2)),
      BookImportBatchStatus.ready => Icon(Icons.check_circle_outline, color: colors.primary, size: 20),
      BookImportBatchStatus.added => Icon(Icons.check_circle, color: colors.primary, size: 20),
      _ => Icon(Icons.error_outline, color: colors.error, size: 20),
    };

    return Center(
      child: compact && status == BookImportBatchStatus.added ? Tooltip(message: 'Imported', child: icon) : icon,
    );
  }
}

class _ImportCover extends StatelessWidget {
  const _ImportCover({required this.file, required this.item});

  final SelectedBookFile file;
  final BookImportBatchItem? item;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final bytes = item?.result?.coverImage;
    final format = file.name.split('.').last.toUpperCase();

    final fallback = ColoredBox(
      color: colors.primaryContainer.withValues(alpha: 0.4),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: Spacing.xs,
        children: [
          Icon(Icons.menu_book_rounded, color: colors.primary, size: 20),
          if (file.name.contains('.'))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Spacing.xs),
              child: SizedBox(
                height: Spacing.md,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(format, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: colors.primary)),
                ),
              ),
            ),
        ],
      ),
    );

    return SizedBox(
      width: 40,
      height: 56,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: bytes == null
            ? fallback
            : Image.memory(
                bytes,
                fit: BoxFit.cover,
                frameBuilder: CoverLoadingPlaceholder.untilFirstFrame,
                errorBuilder: (_, _, _) => fallback,
              ),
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
