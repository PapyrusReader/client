import 'package:flutter/material.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/reader/reader_book_adapter.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// Progress bar widget for book reading progress.
/// Shows a linear progress bar with an optional label.
class BookProgressBar extends StatelessWidget {
  final Book book;
  final bool showLabel;
  final double? height;
  final VoidCallback? onTap;

  const BookProgressBar({
    super.key,
    required this.book,
    this.showLabel = true,
    this.height,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final progress = book.displayProgress ?? 0;
    final barHeight = height ?? 4.0;

    Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(barHeight / 2),
                child: AppLinearProgressIndicator(
                  value: progress,
                  backgroundColor: colorScheme.surfaceContainerHighest,
                  color: book.readingStatus == LibraryReadingStatus.completed
                      ? colorScheme.tertiary
                      : colorScheme.primary,
                  minHeight: barHeight,
                ),
              ),
            ),
            if (showLabel) ...[
              const SizedBox(width: Spacing.sm),
              Text(
                _getProgressLabel(progress),
                style: Theme.of(context).textTheme.labelSmall?.copyWith(color: colorScheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ],
    );

    if (onTap != null) {
      content = GestureDetector(onTap: onTap, child: content);
    }

    return content;
  }

  String _getProgressLabel(double progress) {
    final percentage = (progress * 100).round();
    final pages = ReaderBookAdapter.displayPages(book);

    if (pages != null) {
      return '${pages.number} / ${pages.count} ($percentage%)';
    }

    return '$percentage%';
  }
}
