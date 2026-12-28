import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/reader/reader_book_adapter.dart';
import 'package:papyrus/reader/reader_navigation.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/book_details/book_progress_bar.dart';
import 'package:papyrus/widgets/dashboard/dashboard_cover.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';

class ContinueReadingCard extends StatelessWidget {
  const ContinueReadingCard({super.key, this.book});

  final Book? book;

  @override
  Widget build(BuildContext context) {
    final current = book;

    if (current == null) {
      return EmptyState.compact(
        icon: Icons.menu_book_outlined,
        title: 'Nothing to continue reading',
        action: EmptyStateAction(label: 'Browse library', onPressed: () => context.go('/library')),
      );
    }

    return _CurrentBook(book: current);
  }
}

class _CurrentBook extends StatelessWidget {
  const _CurrentBook({required this.book});

  final Book book;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scaler = MediaQuery.textScalerOf(context);
        final compact = constraints.maxWidth < 480 || constraints.maxWidth < scaler.scale(420);
        final gap = compact ? Spacing.md : Spacing.lg;
        final coverWidth = compact ? (constraints.maxWidth * .28).clamp(72.0, 112.0) : 144.0;
        final cover = DashboardCover(book: book, width: coverWidth);
        final identity = _identity(context, compact);
        final actions = _progressAndActions(context);
        final stack = constraints.maxWidth < scaler.scale(230);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (stack) ...[
              Align(alignment: Alignment.centerLeft, child: cover),
              SizedBox(height: gap),
              identity,
            ] else
              Row(
                children: [
                  cover,
                  SizedBox(width: gap),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [identity, if (!compact) actions],
                    ),
                  ),
                ],
              ),
            if (compact) actions,
          ],
        );
      },
    );
  }

  Widget _identity(BuildContext context, bool compact) {
    final theme = Theme.of(context);
    final titleStyle = compact ? theme.textTheme.titleLarge : theme.textTheme.headlineMedium;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          book.title,
          style: titleStyle?.copyWith(fontWeight: FontWeight.w600),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        if (book.allAuthors.isNotEmpty) ...[
          const SizedBox(height: Spacing.xs),
          Text(
            book.allAuthors,
            style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ],
    );
  }

  Widget _progressAndActions(BuildContext context) {
    final theme = Theme.of(context);
    final pages = ReaderBookAdapter.displayPages(book);
    final canRead = !book.isPhysical && ReaderBookAdapter.formatFor(book.fileFormat) != null;

    void details() {
      context.pushNamed('BOOK_DETAILS', pathParameters: {'bookId': book.id});
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Spacing.md),
        DefaultTextStyle(
          style: theme.textTheme.bodyMedium!.copyWith(color: theme.colorScheme.onSurfaceVariant),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: Spacing.sm,
            children: [
              if (pages != null) Text('Page ${pages.number} of ${pages.count}'),
              Text(book.progressLabel),
            ],
          ),
        ),
        const SizedBox(height: Spacing.sm),
        BookProgressBar(book: book, showLabel: false, height: 6),
        const SizedBox(height: Spacing.md),
        Wrap(
          spacing: Spacing.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: canRead ? () => openBookReader(context, book.id) : details,
              icon: const Icon(Icons.menu_book_rounded, size: 20),
              label: Text(canRead ? 'Continue' : 'Book details'),
              style: FilledButton.styleFrom(minimumSize: const Size(0, TouchTargets.mobileRecommended)),
            ),
            if (canRead)
              TextButton(
                style: TextButton.styleFrom(textStyle: theme.textTheme.labelLarge),
                onPressed: details,
                child: const Text('Details'),
              ),
          ],
        ),
      ],
    );
  }
}
