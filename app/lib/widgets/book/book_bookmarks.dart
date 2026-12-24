import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/collection_scroll_view.dart';
import 'package:papyrus/widgets/book_details/book_collection_scroll_view.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/models/bookmark.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/book_details/empty_bookmarks_state.dart';
import 'package:papyrus/widgets/bookmarks/bookmark_list_item.dart';
import 'package:papyrus/widgets/input/search_field.dart';
import 'package:papyrus/themes/app_motion.dart';

/// Sort options for bookmarks within a single book.
enum _BookmarkSort { dateNewest, dateOldest, position }

/// Bookmarks tab content for the book details page.
///
/// Displays a searchable, sortable list of bookmarks associated with a book.
/// Supports desktop and mobile layouts with optimized interactions.
class BookBookmarks extends StatefulWidget {
  final List<Bookmark> bookmarks;
  final String bookTitle;
  final bool isPhysical;
  final VoidCallback? onAddBookmark;
  final ValueChanged<Bookmark>? onBookmarkTap;

  /// Called when the user requests actions menu for a bookmark (long press).
  final Function(Bookmark)? onBookmarkActions;

  const BookBookmarks({
    super.key,
    required this.bookmarks,
    required this.bookTitle,
    this.isPhysical = false,
    this.onAddBookmark,
    this.onBookmarkTap,
    this.onBookmarkActions,
  });

  @override
  State<BookBookmarks> createState() => _BookBookmarksState();
}

class _BookBookmarksState extends State<BookBookmarks> {
  final _searchController = TextEditingController();
  String _searchQuery = '';
  _BookmarkSort _sortOption = _BookmarkSort.dateNewest;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<Bookmark> get _filteredAndSortedBookmarks {
    var result = widget.bookmarks.toList();

    if (_searchQuery.isNotEmpty) {
      final query = _searchQuery.toLowerCase();

      result = result.where((bookmark) {
        return bookmark.displayLocation.toLowerCase().contains(query) ||
            (bookmark.note?.toLowerCase().contains(query) ?? false) ||
            (bookmark.chapterTitle?.toLowerCase().contains(query) ?? false);
      }).toList();
    }

    result.sort((left, right) {
      switch (_sortOption) {
        case _BookmarkSort.dateNewest:
          return right.createdAt.compareTo(left.createdAt);
        case _BookmarkSort.dateOldest:
          return left.createdAt.compareTo(right.createdAt);
        case _BookmarkSort.position:
          return left.position.compareTo(right.position);
      }
    });

    return result;
  }

  void _onSearchChanged(String value) {
    setState(() => _searchQuery = value);
  }

  void _clearSearch() {
    setState(() {
      _searchController.clear();
      _searchQuery = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final isDesktop = screenWidth >= Breakpoints.desktopSmall;

    if (widget.bookmarks.isEmpty) {
      return EmptyBookmarksState(isPhysical: widget.isPhysical, onAddBookmark: widget.onAddBookmark);
    }

    if (isDesktop) {
      return _buildDesktopLayout(context);
    }

    return _buildMobileLayout(context);
  }

  Widget _buildDesktopLayout(BuildContext context) {
    final filtered = _filteredAndSortedBookmarks;

    return Column(
      children: [
        _buildDesktopHeader(),
        Expanded(
          child: filtered.isEmpty
              ? _buildNoResultsState()
              : _buildBookmarksList(
                  filtered,
                  padding: const EdgeInsets.only(top: Spacing.sm, bottom: Spacing.md),
                  separatorHeight: Spacing.md,
                  showActionMenu: true,
                ),
        ),
      ],
    );
  }

  Widget _buildDesktopHeader() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Spacing.md),
      child: Row(
        children: [
          Expanded(
            child: SearchField(
              controller: _searchController,
              hintText: 'Search bookmarks...',
              onChanged: _onSearchChanged,
              onClear: _clearSearch,
            ),
          ),
          const SizedBox(width: Spacing.sm),
          _buildSortButton(),
          if (widget.isPhysical) ...[
            const SizedBox(width: Spacing.md),
            FilledButton.icon(
              onPressed: widget.onAddBookmark,
              icon: const Icon(Icons.add),
              label: const Text('Add bookmark'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMobileLayout(BuildContext context) {
    final filtered = _filteredAndSortedBookmarks;

    return BookCollectionScrollView(
      header: _buildMobileHeader(),
      itemCount: filtered.length,
      itemBuilder: (context, index) => _buildBookmarkItem(filtered[index], showActionMenu: false),
      emptyState: _buildNoResultsState(),
    );
  }

  Widget _buildMobileHeader() {
    return Padding(
      padding: EdgeInsets.all(Spacing.md),
      child: Row(
        children: [
          Expanded(
            child: SearchField(
              controller: _searchController,
              hintText: 'Search bookmarks...',
              onChanged: _onSearchChanged,
              onClear: _clearSearch,
            ),
          ),
          const SizedBox(width: Spacing.sm),
          _buildSortButton(),
        ],
      ),
    );
  }

  Widget _buildSortButton() {
    return PopupMenuButton<_BookmarkSort>(
      popUpAnimationStyle: AppMotion.animationStyle(context),
      icon: const Icon(Icons.sort),
      tooltip: 'Sort bookmarks',
      onSelected: (option) => setState(() => _sortOption = option),
      itemBuilder: (context) => [
        _buildSortMenuItem(_BookmarkSort.dateNewest, 'Newest first'),
        _buildSortMenuItem(_BookmarkSort.dateOldest, 'Oldest first'),
        _buildSortMenuItem(_BookmarkSort.position, 'By position'),
      ],
    );
  }

  PopupMenuItem<_BookmarkSort> _buildSortMenuItem(_BookmarkSort option, String label) {
    return PopupMenuItem(
      value: option,
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Icon(
            Icons.check,
            size: IconSizes.small,
            color: option == _sortOption ? Theme.of(context).colorScheme.primary : Colors.transparent,
          ),
        ],
      ),
    );
  }

  Widget _buildBookmarksList(
    List<Bookmark> bookmarks, {
    required EdgeInsets padding,
    required double separatorHeight,
    required bool showActionMenu,
  }) {
    return CollectionScrollView(
      child: ListView.separated(
        padding: padding,
        itemCount: bookmarks.length,
        separatorBuilder: (_, _) => SizedBox(height: separatorHeight),
        itemBuilder: (context, index) => _buildBookmarkItem(bookmarks[index], showActionMenu: showActionMenu),
      ),
    );
  }

  Widget _buildBookmarkItem(Bookmark bookmark, {required bool showActionMenu}) {
    return BookmarkListItem(
      bookmark: bookmark,
      bookTitle: widget.bookTitle,
      showActionMenu: showActionMenu,
      onTap: widget.onBookmarkTap == null ? null : () => widget.onBookmarkTap!(bookmark),
      onLongPress: () => widget.onBookmarkActions?.call(bookmark),
    );
  }

  Widget _buildNoResultsState() {
    return const EmptyState(
      primary: true,
      icon: Icons.search_off,
      title: 'No bookmarks found',
      subtitle: 'Try a different search term',
    );
  }
}
