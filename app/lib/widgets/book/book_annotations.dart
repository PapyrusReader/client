import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/collection_scroll_view.dart';
import 'package:papyrus/widgets/book_details/book_collection_scroll_view.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/models/annotation.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/book_details/annotation_card.dart';
import 'package:papyrus/widgets/book_details/empty_annotations_state.dart';
import 'package:papyrus/widgets/input/search_field.dart';
import 'package:papyrus/themes/app_motion.dart';

/// Sort options for annotations within a single book.
enum _AnnotationSort { dateNewest, dateOldest, position, color }

/// Annotations tab content for the book details page.
///
/// Displays a searchable list of annotations (highlights) associated with a book.
/// Supports desktop and mobile layouts with optimized interactions.
///
/// ## Features
///
/// - **Search**: Filter annotations by highlight text, notes, or location
/// - **Color indicators**: Each annotation shows its highlight color
/// - **Responsive**: Adapts layout to screen size
/// - **Empty states**: Shows helpful message when no annotations exist
///
/// ## Layout Variants
///
/// - **Desktop** (>=840px): Full-width search field at top
/// - **Mobile** (<840px): Full-width search field at top
///
/// ## Example
///
/// ```dart
/// BookAnnotations(
///   annotations: bookProvider.annotations,
///   onAnnotationTap: (annotation) => _showAnnotationDetail(annotation),
///   onAnnotationActions: (annotation) => _showAnnotationActions(annotation),
/// )
/// ```
class BookAnnotations extends StatefulWidget {
  /// List of annotations to display.
  final List<Annotation> annotations;

  /// Whether this is a physical book.
  final bool isPhysical;

  /// Called when the user wants to add a new annotation (physical books).
  final VoidCallback? onAddAnnotation;

  /// Called when an annotation is tapped.
  final Function(Annotation)? onAnnotationTap;

  /// Called when the user requests actions menu for an annotation (long press).
  final Function(Annotation)? onAnnotationActions;

  /// Creates an annotations tab widget.
  const BookAnnotations({
    super.key,
    required this.annotations,
    this.isPhysical = false,
    this.onAddAnnotation,
    this.onAnnotationTap,
    this.onAnnotationActions,
  });

  @override
  State<BookAnnotations> createState() => _BookAnnotationsState();
}

class _BookAnnotationsState extends State<BookAnnotations> {
  final _searchController = TextEditingController();
  String _searchQuery = '';
  _AnnotationSort _sortOption = _AnnotationSort.dateNewest;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<Annotation> get _filteredAndSortedAnnotations {
    var result = widget.annotations.toList();

    if (_searchQuery.isNotEmpty) {
      final query = _searchQuery.toLowerCase();

      result = result.where((annotation) {
        return annotation.selectedText.toLowerCase().contains(query) ||
            (annotation.note?.toLowerCase().contains(query) ?? false) ||
            annotation.location.displayLocation.toLowerCase().contains(query);
      }).toList();
    }

    result.sort((left, right) {
      switch (_sortOption) {
        case _AnnotationSort.dateNewest:
          return right.createdAt.compareTo(left.createdAt);
        case _AnnotationSort.dateOldest:
          return left.createdAt.compareTo(right.createdAt);
        case _AnnotationSort.position:
          return left.location.pageNumber.compareTo(right.location.pageNumber);
        case _AnnotationSort.color:
          return left.color.index.compareTo(right.color.index);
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

    if (widget.annotations.isEmpty) {
      return EmptyAnnotationsState(isPhysical: widget.isPhysical, onAddAnnotation: widget.onAddAnnotation);
    }

    if (isDesktop) {
      return _buildDesktopLayout(context);
    }

    return _buildMobileLayout(context);
  }

  Widget _buildDesktopLayout(BuildContext context) {
    final filtered = _filteredAndSortedAnnotations;

    return Column(
      children: [
        _buildHeader(isDesktop: true),
        Expanded(
          child: filtered.isEmpty
              ? _buildNoResultsState()
              : _buildAnnotationsList(
                  filtered,
                  padding: const EdgeInsets.only(top: Spacing.sm, bottom: Spacing.md),
                  separatorHeight: Spacing.md,
                  showActionMenu: true,
                ),
        ),
      ],
    );
  }

  Widget _buildMobileLayout(BuildContext context) {
    final filtered = _filteredAndSortedAnnotations;

    return BookCollectionScrollView(
      header: _buildHeader(),
      itemCount: filtered.length,
      itemBuilder: (context, index) => _buildAnnotationItem(filtered[index], showActionMenu: false),
      emptyState: _buildNoResultsState(),
    );
  }

  Widget _buildHeader({bool isDesktop = false}) {
    return Padding(
      padding: isDesktop ? const EdgeInsets.symmetric(vertical: Spacing.md) : const EdgeInsets.all(Spacing.md),
      child: Row(
        children: [
          Expanded(
            child: SearchField(
              controller: _searchController,
              hintText: 'Search annotations...',
              onChanged: _onSearchChanged,
              onClear: _clearSearch,
            ),
          ),
          const SizedBox(width: Spacing.sm),
          _buildSortButton(),
          if (isDesktop && widget.isPhysical) ...[
            const SizedBox(width: Spacing.md),
            FilledButton.icon(
              onPressed: widget.onAddAnnotation,
              icon: const Icon(Icons.add),
              label: const Text('Add annotation'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSortButton() {
    return PopupMenuButton<_AnnotationSort>(
      popUpAnimationStyle: AppMotion.animationStyle(context),
      icon: const Icon(Icons.sort),
      tooltip: 'Sort annotations',
      onSelected: (option) => setState(() => _sortOption = option),
      itemBuilder: (context) => [
        _buildSortMenuItem(_AnnotationSort.dateNewest, 'Newest first'),
        _buildSortMenuItem(_AnnotationSort.dateOldest, 'Oldest first'),
        _buildSortMenuItem(_AnnotationSort.position, 'By position'),
        _buildSortMenuItem(_AnnotationSort.color, 'By color'),
      ],
    );
  }

  PopupMenuItem<_AnnotationSort> _buildSortMenuItem(_AnnotationSort option, String label) {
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

  /// Builds the scrollable annotations list.
  Widget _buildAnnotationsList(
    List<Annotation> annotations, {
    required EdgeInsets padding,
    required double separatorHeight,
    required bool showActionMenu,
  }) {
    return CollectionScrollView(
      child: ListView.separated(
        padding: padding,
        itemCount: annotations.length,
        separatorBuilder: (_, _) => SizedBox(height: separatorHeight),
        itemBuilder: (context, index) => _buildAnnotationItem(annotations[index], showActionMenu: showActionMenu),
      ),
    );
  }

  Widget _buildAnnotationItem(Annotation annotation, {required bool showActionMenu}) {
    return AnnotationCard(
      annotation: annotation,
      showActionMenu: showActionMenu,
      onTap: () => widget.onAnnotationTap?.call(annotation),
      onLongPress: () => widget.onAnnotationActions?.call(annotation),
    );
  }

  /// Empty state shown when search yields no results.
  Widget _buildNoResultsState() {
    return const EmptyState(
      primary: true,
      icon: Icons.search_off,
      title: 'No annotations found',
      subtitle: 'Try a different search term',
    );
  }
}
