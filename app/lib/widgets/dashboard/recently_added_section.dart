import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/dashboard/dashboard_cover.dart';
import 'package:papyrus/widgets/dashboard/dashboard_heading.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';

class RecentlyAddedSection extends StatelessWidget {
  const RecentlyAddedSection({super.key, required this.books});

  final List<Book> books;

  @override
  Widget build(BuildContext context) {
    if (books.isEmpty) {
      return const EmptyState.compact(icon: Icons.library_books_outlined, title: 'No books added recently');
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DashboardHeading('Recently added', action: 'Library', onPressed: () => context.go('/library')),
        for (final book in books) _RecentBook(book: book),
      ],
    );
  }
}

class _RecentBook extends StatelessWidget {
  const _RecentBook({required this.book});

  final Book book;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: () => context.pushNamed('BOOK_DETAILS', pathParameters: {'bookId': book.id}),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
        child: Row(
          children: [
            DashboardCover(book: book, width: 44),
            const SizedBox(width: Spacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(book.title, style: theme.textTheme.titleSmall, maxLines: 2, overflow: TextOverflow.ellipsis),
                  if (book.allAuthors.isNotEmpty) ...[
                    const SizedBox(height: Spacing.xs),
                    Text(
                      book.allAuthors,
                      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: Spacing.sm),
            Icon(Icons.chevron_right, size: 20, color: theme.colorScheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}
