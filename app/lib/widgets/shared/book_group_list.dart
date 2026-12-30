import 'package:flutter/material.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/book_group_header.dart';
import 'package:papyrus/widgets/shared/collection_scroll_view.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:provider/provider.dart';

/// One lazy viewport for all books, including books with thousands of entries.
class BookGroupList<T> extends StatefulWidget {
  const BookGroupList({
    super.key,
    required this.groups,
    required this.itemLabel,
    required this.itemBuilder,
    required this.onClearFilters,
  });

  final Map<String, List<T>> groups;
  final String itemLabel;
  final Widget Function(T item) itemBuilder;
  final VoidCallback onClearFilters;

  @override
  State<BookGroupList<T>> createState() => _BookGroupListState<T>();
}

class _BookGroupListState<T> extends State<BookGroupList<T>> {
  final _collapsed = <String>{};

  void _toggle(String id) {
    setState(() {
      if (!_collapsed.add(id)) {
        _collapsed.remove(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.groups.isEmpty) {
      return EmptyState(
        icon: Icons.search_off,
        title: 'No ${widget.itemLabel}s found',
        subtitle: 'Try adjusting your search or filters',
        action: EmptyStateAction(onPressed: widget.onClearFilters, label: 'Clear filters'),
      );
    }

    final ids = widget.groups.keys.toList();
    final starts = <int>[];
    var count = 0;

    for (final id in ids) {
      starts.add(count);
      count += 1 + (_collapsed.contains(id) ? 0 : widget.groups[id]!.length);
    }

    return CollectionScrollView(
      child: ListView.builder(
        padding: EdgeInsets.symmetric(horizontal: libraryPageHorizontalPadding(context)),
        itemCount: count,
        itemBuilder: (context, index) {
          final group = _groupAt(starts, index);
          final id = ids[group];
          final items = widget.groups[id]!;
          final offset = index - starts[group];

          if (offset > 0) {
            return widget.itemBuilder(items[offset - 1]);
          }

          final book = context.read<DataStore>().getBook(id);

          return BookGroupHeader(
            bookId: id,
            bookTitle: book?.title ?? 'Unknown book',
            coverUrl: book?.coverUrl,
            coverMediaId: book?.coverMediaId,
            count: items.length,
            itemLabel: widget.itemLabel,
            isCollapsed: _collapsed.contains(id),
            onToggle: () => _toggle(id),
          );
        },
      ),
    );
  }

  // Find the last header at or before this row without scanning preceding books.
  int _groupAt(List<int> starts, int row) {
    var low = 0;
    var high = starts.length;

    while (low + 1 < high) {
      final mid = (low + high) ~/ 2;

      if (starts[mid] <= row) {
        low = mid;
      } else {
        high = mid;
      }
    }

    return low;
  }
}
