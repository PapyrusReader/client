import 'package:papyrus/widgets/shared/app_drawer.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/widgets/input/search_field.dart';
import 'package:papyrus/reader/reader_navigation.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/library_repository.dart';
import 'package:papyrus/models/annotation.dart';
import 'package:papyrus/providers/annotations_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/book_group_list.dart';
import 'package:papyrus/widgets/annotations/annotation_action_sheet.dart';
import 'package:papyrus/widgets/book_details/annotation_action_sheet.dart';
import 'package:papyrus/widgets/book_details/annotation_card.dart';
import 'package:papyrus/widgets/book_details/annotation_dialog.dart';
import 'package:papyrus/widgets/library/library_drawer.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/shared/app_motion_control.dart';

/// Annotations page showing all annotations across all books.
///
/// Features search, color filtering, sorting, and grouping by book.
class AnnotationsPage extends StatefulWidget {
  const AnnotationsPage({super.key});

  @override
  State<AnnotationsPage> createState() => _AnnotationsPageState();
}

class _AnnotationsPageState extends State<AnnotationsPage> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  late AnnotationsProvider _provider;
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _provider = AnnotationsProvider();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dataStore = context.read<DataStore>();
    _provider.attach(dataStore);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _provider.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: _provider,
      child: Consumer<AnnotationsProvider>(
        builder: (context, provider, _) {
          final screenWidth = MediaQuery.of(context).size.width;
          final isDesktop = screenWidth >= Breakpoints.desktopSmall;

          if (isDesktop) {
            return _buildDesktopLayout(context, provider);
          }

          return _buildMobileLayout(context, provider);
        },
      ),
    );
  }

  Widget _buildMobileLayout(BuildContext context, AnnotationsProvider provider) {
    return Scaffold(
      key: _scaffoldKey,
      drawerEnableOpenDragGesture: !AppMotion.disabled(context),
      drawer: AppDrawerScope.maybeOf(context) == null ? const LibraryDrawer(currentPath: '/library/annotations') : null,
      body: SafeArea(
        child: Column(
          children: [
            LibraryMobileToolbar(
              onMenuPressed: () => openAppDrawer(context, _scaffoldKey.currentState),
              search: _buildSearchField(provider),
              actions: [_buildSortButton(provider)],
            ),

            // Color filter chips
            if (provider.hasAnnotations) _buildColorFilterChips(provider),

            const SizedBox(height: Spacing.sm),

            // Content
            Expanded(child: _buildContent(context, provider)),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopLayout(BuildContext context, AnnotationsProvider provider) {
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Collection controls
          Container(
            padding: EdgeInsets.only(
              top: Spacing.lg,
              left: libraryPageHorizontalPadding(context),
              right: libraryPageHorizontalPadding(context),
            ),
            child: LibraryToolbar(search: _buildSearchField(provider), actions: [_buildSortButton(provider)]),
          ),
          const SizedBox(height: Spacing.md),

          // Color filter chips
          if (provider.hasAnnotations) _buildColorFilterChips(provider),

          // Content
          Expanded(child: _buildContent(context, provider)),
        ],
      ),
    );
  }

  Widget _buildSearchField(AnnotationsProvider provider) {
    return SearchField(
      controller: _searchController,
      hintText: 'Search annotations...',
      onChanged: provider.setSearchQuery,
    );
  }

  Widget _buildSortButton(AnnotationsProvider provider) {
    return PopupMenuButton<AnnotationSortOption>(
      popUpAnimationStyle: AppMotion.animationStyle(context),
      icon: const Icon(Icons.sort),
      tooltip: 'Sort annotations',
      onSelected: provider.setSortOption,
      itemBuilder: (context) => [
        _buildSortMenuItem(AnnotationSortOption.dateNewest, 'Newest first', provider.sortOption),
        _buildSortMenuItem(AnnotationSortOption.dateOldest, 'Oldest first', provider.sortOption),
        _buildSortMenuItem(AnnotationSortOption.bookTitle, 'By book title', provider.sortOption),
        _buildSortMenuItem(AnnotationSortOption.position, 'By position', provider.sortOption),
      ],
    );
  }

  PopupMenuItem<AnnotationSortOption> _buildSortMenuItem(
    AnnotationSortOption option,
    String label,
    AnnotationSortOption current,
  ) {
    return PopupMenuItem(
      value: option,
      child: Row(
        children: [
          Expanded(child: Text(label)),
          if (option == current) Icon(Icons.check, size: IconSizes.small, color: Theme.of(context).colorScheme.primary),
        ],
      ),
    );
  }

  Widget _buildColorFilterChips(AnnotationsProvider provider) {
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: libraryPageHorizontalPadding(context)),
        children: [
          // Clear chip (shown when filters are active)
          if (provider.activeColors.isNotEmpty) ...[
            AppMotionControl(
              value: null,
              builder: (focusNode) => ActionChip(
                focusNode: focusNode,
                chipAnimationStyle: appChipAnimationStyle(context),
                label: const Text('Clear'),
                onPressed: provider.clearColorFilters,
                avatar: const Icon(Icons.clear, size: 16),
              ),
            ),
            const SizedBox(width: Spacing.sm),
          ],
          // Color chips
          ...HighlightColor.values.map((highlightColor) {
            final isSelected = provider.activeColors.contains(highlightColor);

            return Padding(
              padding: const EdgeInsets.only(right: Spacing.sm),
              child: AppMotionControl(
                value: null,
                builder: (focusNode) => FilterChip(
                  focusNode: focusNode,
                  chipAnimationStyle: appChipAnimationStyle(context),
                  selected: isSelected,
                  label: Text(highlightColor.displayName),
                  avatar: Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(color: highlightColor.accentColor, shape: BoxShape.circle),
                  ),
                  onSelected: (_) => provider.toggleColorFilter(highlightColor),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildContent(BuildContext context, AnnotationsProvider provider) {
    if (!provider.hasAnnotations) {
      return const EmptyState(
        icon: Icons.highlight_outlined,
        title: 'No annotations yet',
        subtitle: 'Annotations you create while reading will appear here',
      );
    }

    final isDesktop = MediaQuery.sizeOf(context).width >= Breakpoints.desktopSmall;

    return BookGroupList<Annotation>(
      groups: provider.annotationsByBook,
      itemLabel: 'annotation',
      onClearFilters: () {
        _searchController.clear();
        provider.clearAllFilters();
      },
      itemBuilder: (annotation) => AnnotationCard(
        annotation: annotation,
        showActionMenu: isDesktop,
        onTap: () => openSavedReadingLocation(
          context,
          bookId: annotation.bookId,
          anchor: annotation.location.readerLocator,
          pageNumber: annotation.location.pageNumber,
        ),
        onLongPress: () => _onAnnotationActions(context, provider, annotation),
      ),
    );
  }

  void _onAnnotationActions(BuildContext context, AnnotationsProvider provider, Annotation annotation) async {
    final repository = context.read<DataStore>().libraryRepository?.annotations;
    final action = await AnnotationActionSheet.show(context, annotation: annotation);

    if (action == null || !mounted) {
      return;
    }

    switch (action) {
      case AnnotationAction.edit:
        _onEditAnnotation(annotation, repository);
      case AnnotationAction.delete:
        _onDeleteAnnotation(provider, annotation, repository);
    }
  }

  void _onEditAnnotation(Annotation annotation, EntityRepository<Annotation>? repository) async {
    final store = context.read<DataStore>();

    await AnnotationDialog.show(
      context,
      bookId: annotation.bookId,
      existingAnnotation: annotation,
      onSave: (updated) => store.updateAnnotation(updated, previous: annotation, repository: repository),
    );

    if (!mounted) {
      return;
    }
  }

  void _onDeleteAnnotation(
    AnnotationsProvider provider,
    Annotation annotation,
    EntityRepository<Annotation>? repository,
  ) async {
    final bookTitle = provider.getBookTitle(annotation.bookId);
    final confirmed = await DeleteAnnotationDialog.show(context, annotation: annotation, bookTitle: bookTitle);

    if (confirmed && mounted) {
      try {
        await provider.deleteAnnotation(annotation.id, repository: repository);
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            snackBarAnimationStyle: AppMotion.animationStyle(context),
            const SnackBar(content: Text('Could not delete. Please try again.')),
          );
        }

        return;
      }
    }
  }
}
