import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:uuid/uuid.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/persistent_save.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/library_repository.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/shelf.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/utils/text_utils.dart';
import 'package:papyrus/widgets/input/search_field.dart';
import 'package:papyrus/widgets/book/private_book_cover.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/widgets/shelves/add_shelf_sheet.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/shared/app_motion_control.dart';

/// Bottom sheet for moving a book (or multiple books) to one or more shelves.
class MoveToShelfSheet extends StatefulWidget {
  /// The book to move (single-book mode).
  final Book? book;

  /// Book IDs for bulk mode.
  final List<String>? bulkBookIds;

  /// Called when shelf assignments change.
  final FutureOr<void> Function(List<String> shelfIds)? onSave;

  const MoveToShelfSheet({super.key, this.book, this.bulkBookIds, this.onSave});

  bool get isBulkMode => bulkBookIds != null && bulkBookIds!.isNotEmpty;

  /// Shows the move to shelf sheet for a single book.
  static Future<void> show(
    BuildContext context, {
    required Book book,
    FutureOr<void> Function(List<String> shelfIds)? onSave,
  }) {
    return showModalBottomSheet(
      sheetAnimationStyle: AppMotion.animationStyle(context),
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (context) => MoveToShelfSheet(book: book, onSave: onSave),
    );
  }

  /// Shows the move to shelf sheet for multiple books (bulk mode).
  static Future<void> showBulk(
    BuildContext context, {
    required List<String> bookIds,
    FutureOr<void> Function(List<String> shelfIds)? onSave,
  }) {
    return showModalBottomSheet(
      sheetAnimationStyle: AppMotion.animationStyle(context),
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      builder: (context) => MoveToShelfSheet(bulkBookIds: bookIds, onSave: onSave),
    );
  }

  @override
  State<MoveToShelfSheet> createState() => _MoveToShelfSheetState();
}

class _MoveToShelfSheetState extends State<MoveToShelfSheet> with PersistentSave<MoveToShelfSheet> {
  late Set<String> _selectedShelfIds;
  final _searchController = TextEditingController();
  String _searchQuery = '';
  EntityRepository<Shelf>? _repository;

  @override
  void initState() {
    super.initState();
    _repository = context.read<DataStore>().libraryRepository?.shelves;

    if (widget.isBulkMode) {
      _selectedShelfIds = {};
    } else {
      final dataStore = context.read<DataStore>();
      _selectedShelfIds = dataStore.getShelfIdsForBook(widget.book!.id).toSet();
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final dataStore = context.watch<DataStore>();
    final shelves = dataStore.shelves;
    final filtered = shelves.where((item) => item.name.toLowerCase().contains(_searchQuery.toLowerCase())).toList();
    final mobile = MediaQuery.sizeOf(context).width < Breakpoints.tablet;
    final shortViewport = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom < 400;

    Widget buildSheet(ScrollController? scrollController) => AppBottomSheet(
      avoidKeyboard: false,
      expandBody: !mobile && shelves.isNotEmpty,
      expandOnScroll: shelves.isNotEmpty,
      scrollable: shelves.isEmpty,
      contentPadding: EdgeInsets.zero,
      header: Row(
        children: [
          // Book cover or bulk icon
          if (!widget.isBulkMode) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: SizedBox(width: 40, height: 60, child: _buildCover(context)),
            ),

            SizedBox(width: Spacing.sm + Spacing.xs),
          ],
          // const SizedBox(width: Spacing.md),
          // Title
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.isBulkMode
                      ? 'Add ${widget.bulkBookIds!.length} ${maybePluralize(widget.bulkBookIds!.length, "book")} to shelves'
                      : 'Add to shelves',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (!widget.isBulkMode) ...[
                  const SizedBox(height: 2),
                  Text(
                    widget.book!.title,
                    style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
          // Create new shelf button
          IconButton.filledTonal(
            onPressed: _showCreateShelfSheet,
            icon: const Icon(Icons.add),
            tooltip: 'Create new shelf',
          ),
        ],
      ),
      footer: BottomSheetFormActions(
        onCancel: isSaving ? null : () => Navigator.pop(context),
        onSave: isSaving ? null : _onSave,
      ),
      body: shelves.isEmpty
          ? _buildEmptyState(context)
          : CustomScrollView(
              controller: scrollController,
              shrinkWrap: mobile,
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(Spacing.lg, Spacing.lg, Spacing.lg, Spacing.sm),
                  sliver: SliverToBoxAdapter(
                    child: SearchField(
                      controller: _searchController,
                      hintText: 'Search shelves...',
                      onChanged: (value) => setState(() => _searchQuery = value),
                    ),
                  ),
                ),
                if (filtered.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: const EmptyState.compact(
                      icon: Icons.search_off,
                      title: 'No shelves found',
                      subtitle: 'Try a different search term',
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(Spacing.lg, 0, Spacing.lg, Spacing.lg - Spacing.xs),
                    sliver: SliverList.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) => _buildShelfTile(context, filtered[index]),
                    ),
                  ),
              ],
            ),
    );

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: mobile || shelves.isEmpty
          ? buildSheet(null)
          : DraggableScrollableSheet(
              initialChildSize: shortViewport
                  ? 0.9
                  : (MediaQuery.sizeOf(context).width < Breakpoints.tablet ? 0.8 : 0.5),
              minChildSize: shortViewport ? 0.85 : 0.4,
              maxChildSize: 0.9,
              expand: false,
              builder: (context, scrollController) => buildSheet(scrollController),
            ),
    );
  }

  Widget _buildCover(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final book = widget.book;

    final placeholder = Container(
      color: colorScheme.surfaceContainerHighest,
      child: Icon(Icons.menu_book, color: colorScheme.onSurfaceVariant, size: 20),
    );

    if (book == null) {
      return placeholder;
    }

    return CoverImage(
      thumbnail: true,
      bookId: book.id,
      imageUrl: book.coverUrl,
      mediaId: book.coverMediaId,
      placeholder: placeholder,
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final compact =
        MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom < 400 ||
        MediaQuery.textScalerOf(context).scale(16) > 20;

    return SizedBox(
      width: double.infinity,
      child: EmptyState(
        iconSize: compact ? 32 : 64,
        padding: EdgeInsets.symmetric(horizontal: Spacing.lg, vertical: compact ? Spacing.sm : Spacing.md),
        icon: Icons.shelves,
        title: 'No shelves yet',
        subtitle: 'Tap + to create a shelf',
      ),
    );
  }

  Widget _buildShelfTile(BuildContext context, Shelf shelf) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final isSelected = _selectedShelfIds.contains(shelf.id);
    final shelfColor = shelf.color ?? colorScheme.primary;

    return Card(
      margin: const EdgeInsets.only(bottom: Spacing.xs),
      elevation: 0,
      color: isSelected ? shelfColor.withValues(alpha: 0.1) : colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: isSelected ? shelfColor : colorScheme.outlineVariant, width: isSelected ? 2 : 1),
      ),
      child: InkWell(
        onTap: () => _toggleShelf(shelf.id),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Spacing.md, vertical: Spacing.sm),
          child: Row(
            children: [
              // Shelf icon
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: shelfColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Icon(shelf.displayIcon, color: shelfColor, size: 20),
              ),
              const SizedBox(width: Spacing.md),
              // Shelf info
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      shelf.name,
                      style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      shelf.bookCountLabel,
                      style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              // Checkbox
              AppMotionControl(
                value: isSelected,
                builder: (focusNode) => Checkbox(
                  focusNode: focusNode,
                  value: isSelected,
                  onChanged: (_) => _toggleShelf(shelf.id),
                  activeColor: shelfColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _toggleShelf(String shelfId) {
    setState(() {
      if (_selectedShelfIds.contains(shelfId)) {
        _selectedShelfIds.remove(shelfId);
      } else {
        _selectedShelfIds.add(shelfId);
      }
    });
  }

  void _showCreateShelfSheet() {
    final dataStore = context.read<DataStore>();
    final repository = _repository;

    AddShelfSheet.show(
      context,
      onSave: (name, description, colorHex, icon) async {
        final now = DateTime.now();

        final newShelf = Shelf(
          id: const Uuid().v4(),
          name: name,
          description: description,
          colorHex: colorHex,
          icon: icon,
          sortOrder: dataStore.shelfCount,
          createdAt: now,
          updatedAt: now,
        );

        await dataStore.addShelf(newShelf, repository: repository);

        if (!mounted) {
          return;
        }

        // Auto-select the newly created shelf
        setState(() {
          _selectedShelfIds.add(newShelf.id);
        });
      },
    );
  }

  Future<void> _onSave() async {
    final saved = await persist(() => widget.onSave?.call(_selectedShelfIds.toList()));

    if (saved && mounted) {
      Navigator.pop(context);
    }
  }
}
