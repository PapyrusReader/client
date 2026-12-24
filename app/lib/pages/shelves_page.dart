import 'package:papyrus/widgets/shared/collection_scroll_view.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:papyrus/widgets/shared/app_drawer.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/widgets/input/search_field.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/shelf.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/providers/shelves_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/widgets/library/collection_grid.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/widgets/library/library_drawer.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/widgets/shelves/add_shelf_sheet.dart';
import 'package:papyrus/widgets/shelves/shelf_card.dart';
import 'package:papyrus/widgets/shelves/shelves_filter_chips.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// Shelves page for managing book collections.
///
/// Features responsive layouts for mobile and desktop.
/// Allows users to view, create, edit, and delete shelves,
/// as well as manage books within shelves.
class ShelvesPage extends StatelessWidget {
  const ShelvesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final scope = context.select<LibraryProvider?, String?>((library) => library?.viewScope);
    return _ShelvesBody(key: ValueKey(scope));
  }
}

class _ShelvesBody extends StatefulWidget {
  const _ShelvesBody({super.key});

  @override
  State<_ShelvesBody> createState() => _ShelvesPageState();
}

class _ShelvesPageState extends State<_ShelvesBody> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TextEditingController _searchController = TextEditingController();
  late ShelvesProvider _provider;

  @override
  void initState() {
    super.initState();
    final library = context.read<LibraryProvider?>();

    _provider = ShelvesProvider(
      preferences: context.read<PreferencesProvider?>(),
      viewStore: library?.viewStore,
    )..setViewScope(library?.viewScope);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Connect to DataStore for persistent storage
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
      child: Consumer<ShelvesProvider>(
        builder: (context, provider, _) {
          final screenWidth = MediaQuery.of(context).size.width;
          final isDesktop = screenWidth >= Breakpoints.desktopSmall;

          if (provider.isLoading) {
            return _buildLoadingState(context);
          }

          if (isDesktop) {
            return _buildDesktopLayout(context, provider);
          }

          return _buildMobileLayout(context, provider);
        },
      ),
    );
  }

  Widget _buildLoadingState(BuildContext context) {
    return const Scaffold(body: Center(child: AppCircularProgressIndicator()));
  }

  Widget _buildMobileLayout(BuildContext context, ShelvesProvider provider) {
    final shelves = provider.shelves;

    return Scaffold(
      key: _scaffoldKey,
      drawerEnableOpenDragGesture: !AppMotion.disabled(context),
      drawer: AppDrawerScope.maybeOf(context) == null ? const LibraryDrawer(currentPath: '/library/shelves') : null,
      body: SafeArea(
        child: Column(
          children: [
            LibraryMobileToolbar(
              onMenuPressed: () => openAppDrawer(context, _scaffoldKey.currentState),
              search: _buildSearchField(provider),
            ),
            const ShelvesFilterChips(),
            Expanded(child: _buildShelfResults(context, provider, shelves)),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showAddShelfSheet(context),
        tooltip: 'Add shelf',
        child: const Icon(Icons.add),
      ),
    );
  }

  Widget _buildDesktopLayout(BuildContext context, ShelvesProvider provider) {
    final shelves = provider.shelves;

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: EdgeInsets.only(
                top: Spacing.lg,
                left: libraryPageHorizontalPadding(context),
                right: libraryPageHorizontalPadding(context),
              ),
              child: LibraryToolbar(
                search: _buildSearchField(provider),
                actions: [LibraryAddButton(label: 'Add shelf', onPressed: () => _showAddShelfSheet(context))],
              ),
            ),
            const SizedBox(height: Spacing.sm),
            const ShelvesFilterChips(horizontalPadding: Spacing.lg),
            Expanded(child: _buildShelfResults(context, provider, shelves)),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchField(ShelvesProvider provider) {
    return SearchField(
      controller: _searchController,
      hintText: 'Search shelves...',
      onChanged: provider.setSearchQuery,
    );
  }

  Widget _buildShelfResults(BuildContext context, ShelvesProvider provider, List<Shelf> shelves) {
    if (!provider.hasAnyShelves) {
      return _buildEmptyState(context);
    }

    if (shelves.isEmpty) {
      return _buildNoResultsState(context);
    }

    return CollectionScrollView(
      child: provider.viewMode == LibraryViewMode.list
          ? _buildShelfList(context, shelves)
          : _buildShelfGrid(context, shelves, provider.gridDensity.width),
    );
  }

  double _bottomClearance(BuildContext context) =>
      MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall ? Spacing.fabClearance : 0;

  Widget _buildShelfGrid(BuildContext context, List<Shelf> shelves, double itemWidth) {
    final horizontalPadding = libraryPageHorizontalPadding(context);

    return CollectionGrid(
      maxTitleLines: 1,
      preferredWidth: itemWidth,
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        Spacing.sm,
        horizontalPadding,
        Spacing.md + _bottomClearance(context),
      ),
      itemCount: shelves.length,
      itemBuilder: (context, index, metrics) {
        final shelf = shelves[index];

        return ShelfCard(
          shelf: shelf,
          compact: metrics.compact,
          onTap: () => _showShelfDetail(context, shelf),
          onMoreTap: () => _showShelfOptions(context, shelf),
          onLongPress: () => _showShelfOptions(context, shelf),
        );
      },
    );
  }

  Widget _buildShelfList(BuildContext context, List<Shelf> shelves) {
    return ListView.builder(
      itemExtent: ShelfCard.listExtent(context),
      padding: EdgeInsets.only(
        left: libraryPageHorizontalPadding(context),
        right: libraryPageHorizontalPadding(context),
        bottom: _bottomClearance(context),
      ),
      itemCount: shelves.length,
      itemBuilder: (context, index) {
        final shelf = shelves[index];

        return ShelfCard(
          shelf: shelf,
          isListItem: true,
          onTap: () => _showShelfDetail(context, shelf),
          onMoreTap: () => _showShelfOptions(context, shelf),
          onLongPress: () => _showShelfOptions(context, shelf),
        );
      },
    );
  }

  Widget _buildNoResultsState(BuildContext context) {
    return const EmptyState(
      icon: Icons.search_off,
      title: 'No shelves found',
      subtitle: 'Try changing your search or filters',
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return EmptyState(
      icon: Icons.shelves,
      title: 'No shelves yet',
      subtitle: 'Create shelves to organize your books into collections',
      action: EmptyStateAction(onPressed: () => _showAddShelfSheet(context), icon: Icons.add, label: 'Create shelf'),
    );
  }

  void _showAddShelfSheet(BuildContext context) {
    final repository = context.read<DataStore>().libraryRepository?.shelves;

    AddShelfSheet.show(
      context,
      onSave: (name, description, colorHex, icon) async {
        await _provider.createShelf(
          name: name,
          description: description,
          colorHex: colorHex,
          icon: icon,
          repository: repository,
        );
      },
    );
  }

  void _showEditShelfSheet(BuildContext context, Shelf shelf) {
    final repository = context.read<DataStore>().libraryRepository?.shelves;

    AddShelfSheet.show(
      context,
      shelf: shelf,
      onSave: (name, description, colorHex, icon) async {
        await _provider.updateShelf(
          previous: shelf,
          repository: repository,
          shelfId: shelf.id,
          name: name,
          description: description,
          clearDescription: description == null,
          colorHex: colorHex,
          icon: icon,
        );
      },
    );
  }

  void _showShelfDetail(BuildContext context, Shelf shelf) {
    context.pushNamed('SHELF_CONTENTS', pathParameters: {'shelfId': shelf.id});
  }

  void _showShelfOptions(BuildContext context, Shelf shelf) {
    final colorScheme = Theme.of(context).colorScheme;

    showModalBottomSheet(
      sheetAnimationStyle: AppMotion.animationStyle(context),
      context: context,
      useRootNavigator: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => AppBottomSheet(
        header: Text(
          shelf.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Options
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Edit'),
              onTap: () {
                Navigator.of(context).pop();
                _showEditShelfSheet(context, shelf);
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_outlined, color: colorScheme.error),
              title: Text('Delete shelf', style: TextStyle(color: colorScheme.error)),
              onTap: () {
                Navigator.of(context).pop();
                _confirmDeleteShelf(context, shelf);
              },
            ),
          ],
        ),
      ),
    );
  }

  void _confirmDeleteShelf(BuildContext context, Shelf shelf) {
    final repository = context.read<DataStore>().libraryRepository?.shelves;
    final colorScheme = Theme.of(context).colorScheme;

    showDialog(
      animationStyle: AppMotion.animationStyle(context),
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete shelf'),
        content: Text('Delete "${shelf.name}"? Books will not be deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              try {
                await _provider.deleteShelf(shelf.id, repository: repository);

                if (context.mounted) {
                  Navigator.of(context).pop();
                }
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    snackBarAnimationStyle: AppMotion.animationStyle(context),
                    const SnackBar(content: Text('Could not delete shelf. Please try again.')),
                  );
                }
              }
            },
            style: FilledButton.styleFrom(backgroundColor: colorScheme.error),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }
}
