import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/book/private_book_cover.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/widgets/statistics/stat_card.dart';

enum BookStatisticsSort {
  title('Book'),
  time('Time'),
  pages('Pages'),
  sessions('Sessions'),
  lastRead('Last read');

  const BookStatisticsSort(this.label);
  final String label;

  int compare(BookStatistics left, BookStatistics right) => switch (this) {
    title => left.title.toLowerCase().compareTo(right.title.toLowerCase()),
    time => left.totals.seconds.compareTo(right.totals.seconds),
    pages => left.totals.pages.compareTo(right.totals.pages),
    sessions => left.sessions.length.compareTo(right.sessions.length),
    lastRead => (left.lastRead?.millisecondsSinceEpoch ?? 0).compareTo(right.lastRead?.millisecondsSinceEpoch ?? 0),
  };
}

Future<BookStatistics?> showReadingBooks(
  BuildContext context,
  String title,
  List<BookStatistics> books, {
  BookStatisticsSort order = BookStatisticsSort.time,
  bool descending = true,
}) => showModalBottomSheet<BookStatistics>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  sheetAnimationStyle: AppMotion.animationStyle(context),
  useSafeArea: true,
  constraints: const BoxConstraints(maxWidth: 840),
  builder: (context) => AppBottomSheet(
    title: title,
    scrollBodyBuilder: (context, controller) => BookStatisticsList(
      books: books,
      controller: controller,
      preview: false,
      order: order,
      descending: descending,
      onSelected: (row) => Navigator.pop(context, row),
    ),
  ),
);

class BookStatisticsList extends StatefulWidget {
  const BookStatisticsList({
    super.key,
    required this.books,
    this.preview = true,
    this.controller,
    this.onSelected,
    this.order = BookStatisticsSort.time,
    this.descending = true,
  });

  final List<BookStatistics> books;
  final bool preview;
  final BookStatisticsSort order;
  final bool descending;
  final ScrollController? controller;
  final ValueChanged<BookStatistics>? onSelected;

  @override
  State<BookStatisticsList> createState() => _BookStatisticsListState();
}

class _BookStatisticsListState extends State<BookStatisticsList> {
  static const _limit = 6;
  static const _minimumTableWidth = 480.0;
  ScrollController? _horizontal;
  late BookStatisticsSort _sort = widget.order;
  late bool _descending = widget.descending;

  @override
  void dispose() {
    _horizontal?.dispose();
    super.dispose();
  }

  void _orderBy(BookStatisticsSort sort) => setState(() {
    _descending = sort == _sort ? !_descending : sort != BookStatisticsSort.title;
    _sort = sort;
  });

  int _compare(BookStatistics left, BookStatistics right) {
    final order = _sort.compare(left, right);

    if (order == 0) {
      return BookStatisticsSort.title.compare(left, right);
    }

    return _descending ? -order : order;
  }

  @override
  Widget build(BuildContext context) {
    final books = [...widget.books]..sort(_compare);

    final header = _header(context);
    final table = widget.preview
        ? Column(
            children: [
              header,
              for (final book in books.take(_limit)) _row(context, book),
            ],
          )
        : ListView.builder(
            controller: widget.controller,
            shrinkWrap: true,
            itemCount: books.length + 1,
            itemBuilder: (context, index) => index == 0 ? header : _row(context, books[index - 1]),
          );

    final list = _tableViewport(table);

    if (!widget.preview) {
      return list;
    }

    return StatSectionCard(
      title: 'Reading by book',
      action: books.length <= _limit
          ? null
          : TextButton(
              onPressed: () async {
                final row = await showReadingBooks(
                  context,
                  'Reading by book',
                  books,
                  order: _sort,
                  descending: _descending,
                );

                if (mounted && row != null) {
                  widget.onSelected?.call(row);
                }
              },
              child: const Text('View all'),
            ),
      child: books.isEmpty
          ? const EmptyState.compact(icon: Icons.menu_book_outlined, title: 'No books read in this range')
          : list,
    );
  }

  Widget _tableViewport(Widget table) => LayoutBuilder(
    builder: (context, constraints) {
      final fontSize = Theme.of(context).textTheme.bodyMedium!.fontSize!;
      final minimumWidth = _minimumTableWidth * MediaQuery.textScalerOf(context).scale(fontSize) / fontSize;

      if (constraints.maxWidth >= minimumWidth) {
        return table;
      }

      final controller = _horizontal ??= ScrollController(keepScrollOffset: false);
      return Scrollbar(
        controller: controller,
        thumbVisibility: true,
        child: SingleChildScrollView(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.only(bottom: Spacing.sm),
          child: SizedBox(width: minimumWidth, child: table),
        ),
      );
    },
  );

  Widget _header(BuildContext context) {
    final arrow = Icon(_descending ? Icons.arrow_downward : Icons.arrow_upward, size: 15);
    final padding = EdgeInsets.only(top: widget.preview ? Spacing.xs : Spacing.sm, bottom: Spacing.sm);

    return DefaultTextStyle(
      style: Theme.of(context).textTheme.labelMedium!,
      child: _columns(
        (sort) => InkWell(
          onTap: () => _orderBy(sort),
          child: Padding(
            padding: padding,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_sort == sort) arrow,
                Flexible(child: Text(sort.label, textAlign: TextAlign.end)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _columns(Widget Function(BookStatisticsSort) cell) => Row(
    children: [
      for (final sort in BookStatisticsSort.values)
        Expanded(
          flex: switch (sort) {
            BookStatisticsSort.title => 16,
            BookStatisticsSort.lastRead => 9,
            BookStatisticsSort.sessions => 7,
            _ => 6,
          },
          child: Align(
            alignment: sort == BookStatisticsSort.title
                ? AlignmentDirectional.centerStart
                : AlignmentDirectional.centerEnd,
            child: cell(sort),
          ),
        ),
    ],
  );

  Widget _cover(BuildContext context, BookStatistics row) {
    final colors = Theme.of(context).colorScheme;
    final book = row.book;
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: const Icon(Icons.menu_book_outlined, size: 18),
    );

    final cover = book == null
        ? placeholder
        : CoverImage(
            bookId: book.id,
            imageUrl: book.coverUrl,
            mediaId: book.coverMediaId,
            thumbnail: true,
            placeholder: placeholder,
          );

    return SizedBox(
      width: 30,
      height: 44,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: row.isRemoved
            ? Tooltip(
                message: 'Removed from library',
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    cover,
                    Positioned(
                      bottom: 1,
                      right: 1,
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: colors.surface, shape: BoxShape.circle),
                        child: Icon(Icons.remove_circle, size: 14, color: colors.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              )
            : cover,
      ),
    );
  }

  Widget _row(BuildContext context, BookStatistics row) {
    final theme = Theme.of(context);
    final authors = row.isRemoved && row.authors.isEmpty ? 'Unknown author' : row.authors;
    final last = row.lastRead;
    final date = last == null ? '—' : DateFormat.yMMMd().format(last);
    final sessions = row.sessions.length;
    final title = Row(
      children: [
        _cover(context, row),
        const SizedBox(width: Spacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                row.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall,
              ),
              if (authors.isNotEmpty)
                Text(
                  authors,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
            ],
          ),
        ),
      ],
    );

    return InkWell(
      onTap: widget.onSelected == null ? null : () => widget.onSelected!(row),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
        child: _columns(
          (sort) => switch (sort) {
            BookStatisticsSort.title => title,
            BookStatisticsSort.time => Text(row.timeLabel),
            BookStatisticsSort.pages => Text(row.pagesLabel),
            BookStatisticsSort.sessions => Text('$sessions'),
            BookStatisticsSort.lastRead => Text(date, textAlign: TextAlign.end),
          },
        ),
      ),
    );
  }
}
