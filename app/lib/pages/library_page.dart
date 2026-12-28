import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:papyrus/widgets/shared/app_drawer.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/acquisition/acquisition_models.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/folders/watched_folders.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/library_filter_options.dart';
import 'package:papyrus/models/shelf.dart';
import 'package:papyrus/providers/acquisition_downloads_provider.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/utils/bulk_book_actions.dart';
import 'package:papyrus/utils/book_actions.dart';
import 'package:papyrus/widgets/library/acquisition_confirmation_dialog.dart';
import 'package:papyrus/widgets/library/book_device_status_builder.dart';
import 'package:papyrus/widgets/library/book_grid.dart';
import 'package:papyrus/widgets/library/book_list_item.dart';
import 'package:papyrus/widgets/library/collection_book_row.dart';
import 'package:papyrus/widgets/shared/collection_scroll_view.dart';
import 'package:papyrus/widgets/library/acquisition_job_sheets.dart';
import 'package:papyrus/widgets/library/acquisition_job_visibility.dart';
import 'package:papyrus/widgets/library/acquisition_placeholder_list_item.dart';
import 'package:papyrus/widgets/library/library_drawer.dart';
import 'package:papyrus/widgets/library/library_advanced_filter_sheet.dart';
import 'package:papyrus/widgets/library/library_filter_chips.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/library/online_books_header.dart';
import 'package:papyrus/widgets/library/online_results_view.dart';
import 'package:papyrus/widgets/library/selection_header.dart';
import 'package:papyrus/widgets/search/library_search_bar.dart';
import 'package:papyrus/widgets/add_book/add_book_choice_sheet.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/widgets/shared/app_page_bar.dart';
import 'package:papyrus/widgets/shelves/shelf_info_sheet.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// Main library page with responsive layouts for all platforms.
/// - Mobile: Menu and search toolbar, filter chips, 2-column grid, FAB
/// - Desktop: Search and actions toolbar, filter chips, grid or list view
class LibraryPage extends StatefulWidget {
  final Shelf? shelf;
  final VoidCallback? onBack;
  final VoidCallback? onEditShelf;
  final bool selectBooksForShelf;

  const LibraryPage({
    super.key,
    this.shelf,
    this.onBack,
    this.onEditShelf,
    this.selectBooksForShelf = false,
  }) : assert(!selectBooksForShelf || shelf != null);

  bool get isShelfView => shelf != null;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

enum _BooksPresentationMode { local, online }

class _AcquisitionLibraryView {
  const _AcquisitionLibraryView({
    required this.books,
    required this.placeholderJobs,
    required this.selectableJobs,
    required this.linkedJobsByBookId,
  });

  final List<Book> books;
  final List<AcquisitionJob> placeholderJobs;
  final List<AcquisitionJob> selectableJobs;
  final Map<String, AcquisitionJob> linkedJobsByBookId;

  Iterable<String> get selectableBookIds =>
      books.map((book) => book.id).where((id) => !linkedJobsByBookId.containsKey(id));
}

class _LibraryPageState extends State<LibraryPage> {
  int _presentationGeneration = 0;
  bool _showDownloadingOnly = false;
  bool _isAddingToShelf = false;
  List<Book>? _shelfBooksBeforeSave;
  Set<String> _pendingShelfBookIds = const {};
  bool _shelfAdditionCommitted = false;
  bool _shelfReturnScheduled = false;
  bool _isRemovingFromShelf = false;
  AcquisitionDownloadsProvider? _visibleDownloadsProvider;
  late final TextEditingController _onlineSearchController;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  _BooksPresentationMode _presentationMode = _BooksPresentationMode.local;

  @override
  void initState() {
    super.initState();
    _onlineSearchController = TextEditingController();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final provider = widget.isShelfView ? null : context.read<AcquisitionDownloadsProvider?>();
    _updateVisibleDownloadsProvider(provider);
  }

  @override
  void didUpdateWidget(LibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.isShelfView == widget.isShelfView) {
      return;
    }

    final provider = widget.isShelfView ? null : context.read<AcquisitionDownloadsProvider?>();
    _updateVisibleDownloadsProvider(provider);

    if (widget.isShelfView) {
      _presentationMode = _BooksPresentationMode.local;
      _showDownloadingOnly = false;
    }
  }

  void _updateVisibleDownloadsProvider(AcquisitionDownloadsProvider? provider) {
    if (!identical(provider, _visibleDownloadsProvider)) {
      _presentationGeneration += 1;
      _visibleDownloadsProvider?.setLibraryVisible(false);
      _visibleDownloadsProvider = provider;
      provider?.setLibraryVisible(true);
    }
  }

  @override
  void dispose() {
    _visibleDownloadsProvider?.setLibraryVisible(false);
    _onlineSearchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.watch<WatchedFolders?>();

    final libraryProvider = context.watch<LibraryProvider>();
    final downloadsProvider = _watchDownloads();
    final dataStore = context.watch<DataStore>();
    _returnToShelfWhenReady(dataStore);
    final screenWidth = MediaQuery.of(context).size.width;
    final isDesktop = screenWidth >= Breakpoints.desktopSmall;
    final sourceBooks = _sourceBooks(dataStore);
    final filterOptions = _filterOptions(dataStore, sourceBooks);
    final books = _getFilteredBooks(libraryProvider, dataStore, sourceBooks);
    final isLoading = !dataStore.isLoaded;

    final savingShelf = _isAddingToShelf || _isRemovingFromShelf;
    final dismissMode = _dismissMode(libraryProvider, downloadsProvider);
    final onEscape = widget.selectBooksForShelf ? widget.onBack : dismissMode;

    final layout = isDesktop
        ? _buildDesktopLayout(
            context,
            books,
            sourceBooks,
            filterOptions,
            libraryProvider,
            downloadsProvider,
            isLoading,
            savingShelf ? null : onEscape,
          )
        : _buildMobileLayout(
            context,
            books,
            sourceBooks,
            filterOptions,
            libraryProvider,
            downloadsProvider,
            isLoading,
          );

    return PopScope(
      canPop: !savingShelf && dismissMode == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !savingShelf) {
          dismissMode?.call();
        }
      },
      child: AbsorbPointer(absorbing: savingShelf, child: layout),
    );
  }

  AcquisitionDownloadsProvider? _watchDownloads() {
    if (widget.isShelfView) {
      return null;
    }

    if (_presentationMode == _BooksPresentationMode.online) {
      return context.watch<AcquisitionDownloadsProvider?>();
    }

    // Polling starts and finishes every few seconds, even with no visible downloads.
    context.select<AcquisitionDownloadsProvider?, Set<String>?>((provider) => provider?.selectedJobIds);

    context.select<AcquisitionDownloadsProvider?, List<AcquisitionJob>>((provider) {
      final jobs = provider?.jobs ?? const <AcquisitionJob>[];
      return jobs.every((job) => job.status == AcquisitionJobStatus.completed) ? const [] : jobs;
    });

    final (provider, _, _) = context.select(
      (AcquisitionDownloadsProvider? provider) =>
          (provider, provider?.isManagedAcquisitionReady, provider?.isMutatingJobs),
    );

    return provider;
  }

  VoidCallback? _dismissMode(LibraryProvider library, AcquisitionDownloadsProvider? downloads) {
    if (_presentationMode == _BooksPresentationMode.online && downloads != null) {
      return downloads.selectedReleaseTokens.isEmpty
          ? () => _leaveOnlineMode(downloads)
          : downloads.clearReleaseSelection;
    }

    if (downloads != null && downloads.selectedJobIds.isNotEmpty) {
      return downloads.clearJobSelection;
    }

    return library.isSelectionMode && !widget.selectBooksForShelf ? library.exitSelectionMode : null;
  }

  List<Book> _sourceBooks(DataStore dataStore) {
    if (_shelfBooksBeforeSave case final books?) {
      return books;
    }

    final shelf = widget.shelf;

    if (shelf == null) {
      return dataStore.books;
    }

    final shelfBooks = dataStore.getBooksInShelf(shelf.id);

    if (widget.selectBooksForShelf) {
      final shelfBookIds = shelfBooks.map((book) => book.id).toSet();
      return dataStore.books.where((book) => !shelfBookIds.contains(book.id)).toList();
    }

    return shelfBooks;
  }

  Map<String, Set<String>> _folderBookIds() {
    final folders = context.read<WatchedFolders?>();

    return {
      for (final folder in folders?.folders ?? []) folder.id: folders!.bookIds(folder.id),
    };
  }

  LibraryFilterOptions _filterOptions(DataStore dataStore, List<Book> sourceBooks) {
    return widget.isShelfView
        ? LibraryFilterOptions.fromDataStore(dataStore, books: sourceBooks, includeShelves: widget.selectBooksForShelf)
        : LibraryFilterOptions.fromDataStore(dataStore);
  }

  List<Book> _getFilteredBooks(LibraryProvider provider, DataStore dataStore, List<Book> sourceBooks) {
    if (provider.filters.isEmpty && provider.searchQuery.trim().isEmpty) {
      return provider.sortBooks(sourceBooks);
    }

    final books = provider.filterBooks(
      sourceBooks,
      dataStore: dataStore,
      folderBookIds: provider.filters.folderIds.isEmpty ? const {} : _folderBookIds(),
    );

    return provider.sortBooks(books);
  }

  Widget _buildMobileLayout(
    BuildContext context,
    List<Book> books,
    List<Book> sourceBooks,
    LibraryFilterOptions filterOptions,
    LibraryProvider libraryProvider,
    AcquisitionDownloadsProvider? downloadsProvider,
    bool isLoading,
  ) {
    final isOnline =
        !widget.isShelfView && _presentationMode == _BooksPresentationMode.online && downloadsProvider != null;

    final localItems = buildAcquisitionLibraryItems(
      books: sourceBooks,
      jobs: widget.isShelfView ? const [] : downloadsProvider?.jobs ?? const [],
    );

    final showDownloadingOnly = _showDownloadingOnly && localItems.hasDownloadingItems;

    final acquisitionView = _buildAcquisitionLibraryView(
      books: books,
      items: localItems,
      libraryProvider: libraryProvider,
      showDownloadingOnly: showDownloadingOnly,
    );

    final selectedJobs = _visibleSelectedJobs(downloadsProvider, acquisitionView.selectableJobs);
    final hasJobSelection = selectedJobs.isNotEmpty;
    final hideLocalControls = widget.selectBooksForShelf || isOnline || hasJobSelection;
    _pruneHiddenJobSelection(downloadsProvider, acquisitionView.selectableJobs);
    _clearUnavailableDownloadingFilter(localItems);

    return Scaffold(
      key: _scaffoldKey,
      drawerEnableOpenDragGesture: !AppMotion.disabled(context),
      drawer: widget.isShelfView || AppDrawerScope.maybeOf(context) != null ? null : const LibraryDrawer(),
      body: SafeArea(
        child: Column(
          children: [
            switch (downloadsProvider) {
              final provider? when isOnline => _buildOnlineHeader(provider),
              _ when hasJobSelection => _buildJobSelectionHeader(
                downloadsProvider!,
                selectableJobs: acquisitionView.selectableJobs,
                includeActions: false,
              ),
              _ when widget.isShelfView => _buildShelfPageHeader(libraryProvider, books),
              _ => _buildMobileLocalHeader(libraryProvider),
            },

            if (!isOnline)
              Column(
                children: [
                  if (widget.isShelfView) const SizedBox(height: Spacing.sm),
                  LibraryFilterChips(
                    key: ValueKey(libraryProvider.viewScope),
                    filterOptions: filterOptions,
                    showDownloading: !widget.isShelfView && localItems.hasDownloadingItems,
                    isDownloadingSelected: showDownloadingOnly,
                    onDownloadingTapped: () => setState(() => _showDownloadingOnly = !_showDownloadingOnly),
                    onLibraryFilterTapped: () {
                      if (_showDownloadingOnly) {
                        setState(() => _showDownloadingOnly = false);
                      }
                    },
                  ),
                ],
              ),

            Expanded(
              child: _buildBookContent(
                context,
                libraryProvider,
                downloadsProvider,
                isLoading,
                acquisitionView,
                sourceBooks.length,
                bottomClearance: hideLocalControls ? 0 : Spacing.fabClearance,
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: hideLocalControls
          ? null
          : FloatingActionButton(
              onPressed: widget.isShelfView ? _openShelfBookSelection : () => _showAddBook(downloadsProvider),
              tooltip: widget.isShelfView ? 'Add to shelf' : 'Add book',
              child: const Icon(Icons.add),
            ),
      bottomNavigationBar: switch (downloadsProvider) {
        final provider? when isOnline =>
          provider.selectedReleaseTokens.isEmpty ? null : _buildMobileOnlineAction(provider),
        _ when hasJobSelection => _buildMobileJobActions(downloadsProvider!, selectedJobs),
        _ => _buildLocalSelectionBar(libraryProvider, acquisitionView),
      },
    );
  }

  Future<void> _removeBooksFromShelf(LibraryProvider provider, {Set<String>? selectedBookIds}) async {
    if (_isRemovingFromShelf) {
      return;
    }

    final store = context.read<DataStore>();
    final bookIds = store
        .getBooksInShelf(widget.shelf!.id)
        .where((book) => (selectedBookIds ?? provider.selectedBookIds).contains(book.id))
        .map((book) => book.id)
        .toSet();

    if (bookIds.isEmpty) {
      return;
    }

    setState(() => _isRemovingFromShelf = true);

    try {
      await bulkRemoveFromShelf(store, bookIds, widget.shelf!.id, repository: store.libraryRepository?.memberships);

      if (mounted) {
        provider.exitSelectionMode();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          snackBarAnimationStyle: AppMotion.animationStyle(context),
          const SnackBar(content: Text('Could not remove books from the shelf. Please try again.')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isRemovingFromShelf = false);
      }
    }
  }

  void _openShelfBookSelection() {
    context.push('/library/shelves/${widget.shelf!.id}/add-books');
  }

  Widget? _buildLocalSelectionBar(LibraryProvider provider, _AcquisitionLibraryView view) {
    if (widget.selectBooksForShelf) {
      return _buildShelfSelectionAction(provider);
    }

    if (!provider.isSelectionMode && provider.deletion == null) {
      return null;
    }

    return buildBookSelectionBar(
      context,
      provider,
      selectionToggle: _buildBookSelectionToggle(provider, view.selectableBookIds),
      onRemoveFromShelf: widget.isShelfView ? () => _removeBooksFromShelf(provider) : null,
    );
  }

  Widget _buildBookSelectionToggle(LibraryProvider provider, Iterable<String> bookIds) {
    final allVisibleSelected = bookIds.isNotEmpty && bookIds.every(provider.isBookSelected);

    return IconButton(
      tooltip: allVisibleSelected ? 'Deselect all' : 'Select all',
      icon: Icon(allVisibleSelected ? Icons.deselect : Icons.select_all),
      onPressed: bookIds.isEmpty || _isAddingToShelf || _isRemovingFromShelf
          ? null
          : () {
              if (allVisibleSelected) {
                provider.deselectBooks(bookIds);
              } else {
                provider.selectAll(bookIds);
              }
            },
    );
  }

  Widget _buildShelfPageHeader(LibraryProvider provider, List<Book> books) {
    final compact = MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.selectBooksForShelf)
          _buildShelfHeader(
            title: 'Add to ${widget.shelf!.name}',
            backTooltip: 'Back to shelf',
            compact: compact,
            onBack: _isAddingToShelf ? null : widget.onBack,
            actions: [_buildBookSelectionToggle(provider, books.map((book) => book.id))],
          )
        else
          _buildShelfIdentity(context, compact: compact, provider: provider),

        Padding(
          padding: compact
              ? EdgeInsets.fromLTRB(
                  libraryPageHorizontalPadding(context),
                  Spacing.sm,
                  libraryPageHorizontalPadding(context),
                  0,
                )
              : const EdgeInsets.only(top: Spacing.md),
          child: LibraryToolbar(
            search: _buildSearchBar(provider),
            actions: [
              if (!compact && !widget.selectBooksForShelf)
                LibraryAddButton(label: 'Add to shelf', onPressed: _openShelfBookSelection),
            ],
          ),
        ),
      ],
    );
  }

  Set<String> _selectedShelfBookIds(LibraryProvider provider) {
    final store = context.read<DataStore>();
    return _sourceBooks(store).where((book) => provider.isBookSelected(book.id)).map((book) => book.id).toSet();
  }

  Widget _buildShelfSelectionAction(LibraryProvider provider) {
    final count = _selectedShelfBookIds(provider).length;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: libraryPageHorizontalPadding(context), vertical: Spacing.md),
        child: FilledButton.icon(
          onPressed: count == 0 || _isAddingToShelf ? null : () => _addSelectedBooksToShelf(provider),
          icon: const Icon(Icons.playlist_add),
          label: Text(_isAddingToShelf ? 'Adding…' : 'Add $count ${count == 1 ? 'book' : 'books'}'),
        ),
      ),
    );
  }

  Future<void> _addSelectedBooksToShelf(LibraryProvider provider) async {
    if (_isAddingToShelf) {
      return;
    }

    final store = context.read<DataStore>();
    final bookIds = _selectedShelfBookIds(provider);

    if (bookIds.isEmpty || store.getShelf(widget.shelf!.id) == null) {
      return;
    }

    final booksBeforeSave = _sourceBooks(store);

    setState(() {
      _shelfBooksBeforeSave = booksBeforeSave;
      _pendingShelfBookIds = bookIds;
      _isAddingToShelf = true;
    });

    try {
      await bulkAddToShelves(store, bookIds, [widget.shelf!.id], repository: store.libraryRepository?.memberships);

      if (mounted) {
        setState(() => _shelfAdditionCommitted = true);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isAddingToShelf = false;
          _shelfBooksBeforeSave = null;
          _pendingShelfBookIds = const {};
        });

        ScaffoldMessenger.of(context).showSnackBar(
          snackBarAnimationStyle: AppMotion.animationStyle(context),
          const SnackBar(content: Text('Could not add books to the shelf. Please try again.')),
        );
      }
    }
  }

  void _returnToShelfWhenReady(DataStore store) {
    if (!_shelfAdditionCommitted || _shelfReturnScheduled || !store.isLoaded) {
      return;
    }

    final shelfBookIds = store.getBooksInShelf(widget.shelf!.id).map((book) => book.id).toSet();

    if (!_pendingShelfBookIds.every(shelfBookIds.contains)) {
      return;
    }

    _shelfReturnScheduled = true;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.onBack?.call();
      }
    });
  }

  Widget _buildMobileLocalHeader(LibraryProvider libraryProvider) {
    return LibraryMobileToolbar(
      leading: _exitBookSelectionButton(libraryProvider),
      onMenuPressed: () => openAppDrawer(context, _scaffoldKey.currentState),
      search: _buildSearchBar(libraryProvider),
    );
  }

  Widget? _exitBookSelectionButton(LibraryProvider provider) => provider.isSelectionMode
      ? IconButton(icon: const Icon(Icons.close), tooltip: 'Exit selection', onPressed: provider.exitSelectionMode)
      : null;

  Widget _buildSearchBar(LibraryProvider libraryProvider) {
    return LibrarySearchBar(
      key: ValueKey(libraryProvider.viewScope),
      initialQuery: libraryProvider.searchQuery,
      activeFilterCount: libraryProvider.activeFilterCount,
      onFilterTap: _showAdvancedFilters,
      onQueryChanged: (query) {
        if (query.isEmpty) {
          libraryProvider.clearSearch();
        } else {
          libraryProvider.setSearchQuery(query);
        }
      },
    );
  }

  Future<void> _showAdvancedFilters() async {
    final libraryProvider = context.read<LibraryProvider>();
    final dataStore = context.read<DataStore>();
    final sourceBooks = _sourceBooks(dataStore);

    final folders = context.read<WatchedFolders?>();
    final scope = folders?.scope;

    final viewScope = libraryProvider.viewScope;
    final filters = await LibraryAdvancedFilterSheet.show(
      context,
      libraryProvider: libraryProvider,
      dataStore: dataStore,
      sourceBooks: sourceBooks,
      filterOptions: _filterOptions(dataStore, sourceBooks),
      folderOptions: [
        for (final folder in folders?.folders ?? []) LibraryFilterOption(value: folder.id, label: folder.name),
      ],
      folderBookIds: _folderBookIds(),
    );

    if (filters != null && mounted && scope == folders?.scope && viewScope == libraryProvider.viewScope) {
      libraryProvider.applyFilters(filters);
    }
  }

  void _enterOnlineMode(
    AcquisitionDownloadsProvider provider, {
    String initialQuery = '',
    bool submitImmediately = false,
  }) {
    _presentationGeneration += 1;
    _onlineSearchController.text = initialQuery;
    setState(() => _presentationMode = _BooksPresentationMode.online);

    if (submitImmediately && initialQuery.trim().isNotEmpty) {
      unawaited(provider.searchRemote(initialQuery));
    }
  }

  void _leaveOnlineMode(AcquisitionDownloadsProvider provider) {
    _presentationGeneration += 1;
    provider.clearRemoteResults();
    setState(() => _presentationMode = _BooksPresentationMode.local);
  }

  void _showAddBook(AcquisitionDownloadsProvider? provider) {
    AddBookChoiceSheet.show(
      context,
      onFindOnline: provider?.isManagedAcquisitionReady == true ? () => _enterOnlineMode(provider!) : null,
    );
  }

  Widget _buildOnlineHeader(AcquisitionDownloadsProvider provider) {
    if (provider.selectedReleaseTokens.isNotEmpty) {
      final isDesktop = MediaQuery.of(context).size.width >= Breakpoints.desktopSmall;

      return SelectionHeader(
        compact: !isDesktop,
        selectedCount: provider.selectedReleaseTokens.length,
        totalCount: provider.remoteResults.length,
        onClose: provider.clearReleaseSelection,
        onSelectAll: provider.selectAllRemoteReleases,
        onDeselectAll: provider.clearReleaseSelection,
        actions: isDesktop
            ? FilledButton.icon(
                onPressed: provider.isSubmitting ? null : () => _submitSelected(provider),
                icon: const Icon(Icons.download_outlined),
                label: const Text('Download'),
              )
            : null,
      );
    }

    return OnlineBooksHeader(
      compact: MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall,
      controller: _onlineSearchController,
      autofocus: provider.remoteQuery == null && _onlineSearchController.text.isEmpty,
      isSearching: provider.isSearching,
      onBack: () => _leaveOnlineMode(provider),
      onSearch: provider.searchRemote,
    );
  }

  Widget _buildMobileOnlineAction(AcquisitionDownloadsProvider provider) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: FilledButton.icon(
          onPressed: provider.isSubmitting ? null : () => _submitSelected(provider),
          icon: const Icon(Icons.download_outlined),
          label: const Text('Download'),
        ),
      ),
    );
  }

  Future<void> _submitSelected(AcquisitionDownloadsProvider provider) async {
    final presentationGeneration = _presentationGeneration;
    final libraryProvider = context.read<LibraryProvider>();
    final clients = provider.downloadClients;
    final client = clients.length == 1 ? clients.single : await _chooseDownloadClient(clients);

    if (client == null || !_isCurrentOnlinePresentation(provider, presentationGeneration)) {
      return;
    }

    final outcome = await provider.submitSelectedReleases(client.id);

    if (!_isCurrentOnlinePresentation(provider, presentationGeneration)) {
      return;
    }

    if (outcome.allSucceeded) {
      libraryProvider.clearSearch();
      _leaveOnlineMode(provider);
    }
  }

  bool _isCurrentOnlinePresentation(AcquisitionDownloadsProvider provider, int presentationGeneration) {
    return mounted &&
        presentationGeneration == _presentationGeneration &&
        _presentationMode == _BooksPresentationMode.online &&
        identical(provider, _visibleDownloadsProvider);
  }

  Future<AcquisitionEndpoint?> _chooseDownloadClient(List<AcquisitionEndpoint> clients) {
    if (clients.isEmpty) {
      return Future.value();
    }

    return showModalBottomSheet<AcquisitionEndpoint>(
      sheetAnimationStyle: AppMotion.animationStyle(context),
      context: context,
      useSafeArea: true,
      showDragHandle: false,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl))),
      isScrollControlled: true,
      builder: (sheetContext) => AppBottomSheet(
        header: Text(
          'Download with',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final client in clients)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.download_outlined),
                title: Text(client.name),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(sheetContext).pop(client),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildJobSelectionHeader(
    AcquisitionDownloadsProvider provider, {
    required List<AcquisitionJob> selectableJobs,
    required bool includeActions,
  }) {
    final selectedJobs = _visibleSelectedJobs(provider, selectableJobs);

    return SelectionHeader(
      compact: MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall,
      selectedCount: selectedJobs.length,
      totalCount: selectableJobs.length,
      onClose: provider.clearJobSelection,
      onSelectAll: () => provider.selectJobs(selectableJobs.map((job) => job.id)),
      onDeselectAll: provider.clearJobSelection,
      actions: includeActions ? _buildJobActions(provider, selectedJobs) : null,
    );
  }

  Widget _buildJobActions(AcquisitionDownloadsProvider provider, List<AcquisitionJob> selectedJobs) {
    final canCancel = selectedJobs.isNotEmpty && selectedJobs.every((job) => job.canCancel);
    final canRetry = selectedJobs.isNotEmpty && selectedJobs.every((job) => job.canRetryImport);

    final canRemove =
        selectedJobs.isNotEmpty &&
        selectedJobs.every(
          (job) => job.status == AcquisitionJobStatus.cancelled || job.status == AcquisitionJobStatus.failed,
        );

    return Wrap(
      spacing: Spacing.sm,
      children: [
        if (canCancel)
          FilledButton.icon(
            onPressed: provider.isMutatingJobs ? null : () => _cancelSelectedJobs(provider, selectedJobs),
            icon: const Icon(Icons.stop_circle_outlined),
            label: const Text('Cancel'),
          ),
        if (canRetry)
          FilledButton.icon(
            onPressed: provider.isMutatingJobs ? null : () => _retrySelectedJobs(provider, selectedJobs),
            icon: const Icon(Icons.refresh),
            label: const Text('Try again'),
          ),
        if (canRemove)
          FilledButton.icon(
            onPressed: provider.isMutatingJobs ? null : () => _removeSelectedJobs(provider, selectedJobs),
            icon: const Icon(Icons.delete_outline),
            label: const Text('Remove'),
          ),
      ],
    );
  }

  Widget _buildMobileJobActions(AcquisitionDownloadsProvider provider, List<AcquisitionJob> selectedJobs) {
    return SafeArea(
      top: false,
      child: Padding(padding: const EdgeInsets.all(Spacing.md), child: _buildJobActions(provider, selectedJobs)),
    );
  }

  Future<void> _cancelSelectedJobs(AcquisitionDownloadsProvider provider, List<AcquisitionJob> selectedJobs) async {
    final presentationGeneration = _presentationGeneration;

    final confirmed = await showAcquisitionConfirmationDialog(
      context: context,
      title: 'Cancel downloads',
      message: 'Cancel ${selectedJobs.length} selected ${selectedJobs.length == 1 ? 'download' : 'downloads'}?',
      actionLabel: 'Cancel downloads',
    );

    if (confirmed && _isCurrentLocalPresentation(provider, presentationGeneration)) {
      final outcome = await provider.cancelSelectedJobs();
      _showJobActionFailure(provider, presentationGeneration, outcome);
    }
  }

  Future<void> _retrySelectedJobs(AcquisitionDownloadsProvider provider, List<AcquisitionJob> selectedJobs) async {
    final presentationGeneration = _presentationGeneration;
    provider.retainJobSelection(selectedJobs.map((job) => job.id).toSet());
    final outcome = await provider.retrySelectedJobs();
    _showJobActionFailure(provider, presentationGeneration, outcome);
  }

  Future<void> _removeSelectedJobs(AcquisitionDownloadsProvider provider, List<AcquisitionJob> selectedJobs) async {
    final presentationGeneration = _presentationGeneration;

    final confirmed = await showAcquisitionConfirmationDialog(
      context: context,
      title: 'Remove downloads',
      message: 'Remove ${selectedJobs.length} selected ${selectedJobs.length == 1 ? 'download' : 'downloads'}?',
      actionLabel: 'Remove',
    );

    if (confirmed && _isCurrentLocalPresentation(provider, presentationGeneration)) {
      final outcome = await provider.removeSelectedJobs();
      _showJobActionFailure(provider, presentationGeneration, outcome);
    }
  }

  bool _isCurrentLocalPresentation(AcquisitionDownloadsProvider provider, int presentationGeneration) {
    return mounted &&
        presentationGeneration == _presentationGeneration &&
        _presentationMode == _BooksPresentationMode.local &&
        identical(provider, _visibleDownloadsProvider);
  }

  void _showJobActionFailure(
    AcquisitionDownloadsProvider provider,
    int presentationGeneration,
    AcquisitionJobActionOutcome outcome,
  ) {
    final message = outcome.error;

    if (message == null || !_isCurrentLocalPresentation(provider, presentationGeneration)) {
      return;
    }

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(snackBarAnimationStyle: AppMotion.animationStyle(context), SnackBar(content: Text(message)));
  }

  Widget _buildDesktopLayout(
    BuildContext context,
    List<Book> books,
    List<Book> sourceBooks,
    LibraryFilterOptions filterOptions,
    LibraryProvider libraryProvider,
    AcquisitionDownloadsProvider? downloadsProvider,
    bool isLoading,
    VoidCallback? onEscape,
  ) {
    final isOnline =
        !widget.isShelfView && _presentationMode == _BooksPresentationMode.online && downloadsProvider != null;

    final localItems = buildAcquisitionLibraryItems(
      books: sourceBooks,
      jobs: widget.isShelfView ? const [] : downloadsProvider?.jobs ?? const [],
    );

    final showDownloadingOnly = _showDownloadingOnly && localItems.hasDownloadingItems;

    final acquisitionView = _buildAcquisitionLibraryView(
      books: books,
      items: localItems,
      libraryProvider: libraryProvider,
      showDownloadingOnly: showDownloadingOnly,
    );

    final selectedJobs = _visibleSelectedJobs(downloadsProvider, acquisitionView.selectableJobs);
    final hasJobSelection = selectedJobs.isNotEmpty;
    _pruneHiddenJobSelection(downloadsProvider, acquisitionView.selectableJobs);
    _clearUnavailableDownloadingFilter(localItems);

    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): ?onEscape},
      child: Focus(
        autofocus: true,
        child: Scaffold(
          bottomNavigationBar: isOnline || hasJobSelection
              ? null
              : _buildLocalSelectionBar(libraryProvider, acquisitionView),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: EdgeInsets.only(
                  top: Spacing.lg,
                  left: libraryPageHorizontalPadding(context),
                  right: libraryPageHorizontalPadding(context),
                ),
                child: switch (downloadsProvider) {
                  final provider? when isOnline => _buildOnlineHeader(provider),
                  _ when hasJobSelection => _buildJobSelectionHeader(
                    downloadsProvider!,
                    selectableJobs: acquisitionView.selectableJobs,
                    includeActions: true,
                  ),
                  _ when widget.isShelfView => _buildShelfPageHeader(libraryProvider, books),
                  _ => _buildDesktopLocalHeader(libraryProvider, downloadsProvider),
                },
              ),
              if (!isOnline)
                Column(
                  children: [
                    SizedBox(height: Spacing.sm),
                    LibraryFilterChips(
                      key: ValueKey(libraryProvider.viewScope),
                      horizontalPadding: Spacing.lg,
                      filterOptions: filterOptions,
                      showDownloading: !widget.isShelfView && localItems.hasDownloadingItems,
                      isDownloadingSelected: showDownloadingOnly,
                      onDownloadingTapped: () => setState(() => _showDownloadingOnly = !_showDownloadingOnly),
                      onLibraryFilterTapped: () {
                        if (_showDownloadingOnly) {
                          setState(() => _showDownloadingOnly = false);
                        }
                      },
                    ),
                  ],
                ),

              // Book grid or list
              Expanded(
                child: _buildBookContent(
                  context,
                  libraryProvider,
                  downloadsProvider,
                  isLoading,
                  acquisitionView,
                  sourceBooks.length,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopLocalHeader(LibraryProvider libraryProvider, AcquisitionDownloadsProvider? downloadsProvider) {
    return LibraryToolbar(
      leading: _exitBookSelectionButton(libraryProvider),
      search: _buildSearchBar(libraryProvider),
      actions: [
        LibraryAddButton(label: 'Add book', onPressed: () => _showAddBook(downloadsProvider)),
      ],
    );
  }

  Widget _buildShelfHeader({
    required String title,
    required String backTooltip,
    required bool compact,
    required VoidCallback? onBack,
    required List<Widget> actions,
    bool isSelectionMode = false,
  }) {
    final textTheme = Theme.of(context).textTheme;
    final titleStyle = compact ? textTheme.titleLarge : textTheme.headlineSmall;
    final backButton = IconButton(
      onPressed: onBack,
      icon: Icon(isSelectionMode ? Icons.close : Icons.arrow_back),
      tooltip: backTooltip,
    );

    final heading = Semantics(
      header: true,
      child: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: titleStyle?.copyWith(fontWeight: FontWeight.w600),
      ),
    );

    if (compact) {
      return AppPageToolbar(leading: backButton, content: heading, actions: actions);
    }

    return Row(
      children: [
        backButton,
        const SizedBox(width: Spacing.sm),
        Expanded(child: heading),
        const SizedBox(width: Spacing.sm),
        ...actions,
      ],
    );
  }

  Widget _buildShelfIdentity(
    BuildContext context, {
    required bool compact,
    required LibraryProvider provider,
  }) {
    return _buildShelfHeader(
      title: widget.shelf!.name,
      backTooltip: provider.isSelectionMode ? 'Exit selection' : 'Back',
      compact: compact,
      onBack: provider.isSelectionMode ? provider.exitSelectionMode : widget.onBack,
      isSelectionMode: provider.isSelectionMode,
      actions: [
        if (compact)
          PopupMenuButton<String>(
            popUpAnimationStyle: AppMotion.animationStyle(context),
            icon: const Icon(Icons.more_vert),
            tooltip: 'Shelf options',
            onSelected: (action) {
              if (action == 'details') {
                ShelfInfoSheet.show(context, shelfId: widget.shelf!.id);
              } else if (action == 'edit') {
                widget.onEditShelf?.call();
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'details', child: Text('Details')),
              if (widget.onEditShelf != null) const PopupMenuItem(value: 'edit', child: Text('Edit')),
            ],
          )
        else ...[
          const SizedBox(width: Spacing.sm),
          TextButton.icon(
            onPressed: () => ShelfInfoSheet.show(context, shelfId: widget.shelf!.id),
            icon: const Icon(Icons.info_outline, size: IconSizes.small),
            label: const Text('Details'),
          ),

          if (widget.onEditShelf != null) ...[
            const SizedBox(width: Spacing.sm),
            TextButton.icon(
              onPressed: widget.onEditShelf,
              icon: const Icon(Icons.edit_outlined, size: IconSizes.small),
              label: const Text('Edit'),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildBookContent(
    BuildContext context,
    LibraryProvider libraryProvider,
    AcquisitionDownloadsProvider? downloadsProvider,
    bool isLoading,
    _AcquisitionLibraryView acquisitionView,
    int sourceBookCount, {
    double bottomClearance = 0,
  }) {
    if (!widget.isShelfView && _presentationMode == _BooksPresentationMode.online && downloadsProvider != null) {
      return OnlineResultsView(
        hasSearched: downloadsProvider.remoteQuery != null,
        isSearching: downloadsProvider.isSearching,
        query: downloadsProvider.remoteQuery ?? _onlineSearchController.text,
        error: downloadsProvider.searchError,
        releases: downloadsProvider.remoteResults,
        selectedReleaseTokens: downloadsProvider.selectedReleaseTokens,
        errorsByReleaseToken: downloadsProvider.submissionErrorsByReleaseToken,
        onRetry: () => downloadsProvider.searchRemote(downloadsProvider.remoteQuery ?? _onlineSearchController.text),
        onToggleSelection: downloadsProvider.toggleReleaseSelection,
      );
    }

    if (isLoading) {
      if (context.watch<DataStore>().libraryLoadError != null) {
        return const EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Waiting for your library',
          subtitle: 'Your books will appear when the connection is restored.',
        );
      }

      return const Center(child: AppCircularProgressIndicator());
    }

    final visibleBooks = acquisitionView.books;
    final visiblePlaceholderJobs = acquisitionView.placeholderJobs;

    if (visibleBooks.isEmpty && visiblePlaceholderJobs.isEmpty) {
      return _buildEmptyState(libraryProvider, downloadsProvider, sourceBookCount);
    }

    void showJob(AcquisitionJob job) {
      if (downloadsProvider != null) {
        showAcquisitionJobDetailsSheet(context: context, provider: downloadsProvider, job: job);
      }
    }

    void toggleJob(AcquisitionJob job) {
      downloadsProvider?.toggleJobSelection(job.id);
    }

    if (libraryProvider.viewMode == LibraryViewMode.list) {
      return CollectionScrollView(
        child: _buildBookList(
          context,
          visibleBooks,
          bottomClearance: bottomClearance,
          linkedJobsByBookId: acquisitionView.linkedJobsByBookId,
          placeholderJobs: visiblePlaceholderJobs,
          downloadsProvider: downloadsProvider,
          onAcquisitionTap: showJob,
          onAcquisitionSelectionToggle: toggleJob,
        ),
      );
    }

    final horizontalPadding = libraryPageHorizontalPadding(context);

    return CollectionScrollView(
      child: BookGrid(
        padding: EdgeInsets.fromLTRB(horizontalPadding, Spacing.sm, horizontalPadding, Spacing.md + bottomClearance),
        books: visibleBooks,
        libraryViewMode: libraryProvider.viewMode,
        acquisitionJobsByBookId: acquisitionView.linkedJobsByBookId,
        placeholderJobs: visiblePlaceholderJobs,
        selectedAcquisitionJobIds: downloadsProvider?.selectedJobIds ?? const {},
        onAcquisitionTap: showJob,
        onAcquisitionSelectionToggle: toggleJob,
        onBookTap: (book) => _navigateToBookDetails(context, book),
        onRemoveFromShelf: widget.isShelfView
            ? (book) => _removeBooksFromShelf(libraryProvider, selectedBookIds: {book.id})
            : null,
      ),
    );
  }

  _AcquisitionLibraryView _buildAcquisitionLibraryView({
    required List<Book> books,
    required AcquisitionLibraryItems items,
    required LibraryProvider libraryProvider,
    required bool showDownloadingOnly,
  }) {
    if (items.linkedJobsByBookId.isEmpty && items.orphanJobs.isEmpty) {
      return _AcquisitionLibraryView(
        books: books,
        placeholderJobs: const [],
        selectableJobs: const [],
        linkedJobsByBookId: const {},
      );
    }

    final visibleBooks = showDownloadingOnly
        ? books.where((book) => items.downloadingBookIds.contains(book.id)).toList()
        : books;

    final List<AcquisitionJob> candidatePlaceholders;

    if (libraryProvider.filters.folderIds.isNotEmpty) {
      candidatePlaceholders = const [];
    } else {
      candidatePlaceholders = showDownloadingOnly ? items.downloadingOrphanJobs : items.orphanJobs;
    }

    final normalizedQuery = libraryProvider.searchQuery.trim().toLowerCase();

    final visiblePlaceholderJobs = normalizedQuery.isEmpty
        ? candidatePlaceholders
        : candidatePlaceholders.where((job) => job.title.toLowerCase().contains(normalizedQuery)).toList();

    final selectableJobs = <AcquisitionJob>[];
    final seenJobIds = <String>{};

    for (final book in visibleBooks) {
      final job = items.linkedJobsByBookId[book.id];

      if (job != null && seenJobIds.add(job.id)) {
        selectableJobs.add(job);
      }
    }

    for (final job in visiblePlaceholderJobs) {
      if (job.status != AcquisitionJobStatus.completed && seenJobIds.add(job.id)) {
        selectableJobs.add(job);
      }
    }

    return _AcquisitionLibraryView(
      books: List.unmodifiable(visibleBooks),
      placeholderJobs: List.unmodifiable(visiblePlaceholderJobs),
      selectableJobs: List.unmodifiable(selectableJobs),
      linkedJobsByBookId: items.linkedJobsByBookId,
    );
  }

  List<AcquisitionJob> _visibleSelectedJobs(
    AcquisitionDownloadsProvider? provider,
    List<AcquisitionJob> selectableJobs,
  ) {
    if (provider == null) {
      return const [];
    }

    return selectableJobs.where((job) => provider.selectedJobIds.contains(job.id)).toList();
  }

  void _pruneHiddenJobSelection(AcquisitionDownloadsProvider? provider, List<AcquisitionJob> selectableJobs) {
    if (provider == null || provider.selectedJobIds.isEmpty) {
      return;
    }

    final selectableJobIds = selectableJobs.map((job) => job.id).toSet();

    if (provider.selectedJobIds.every(selectableJobIds.contains)) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(context.read<AcquisitionDownloadsProvider?>(), provider)) {
        return;
      }

      provider.retainJobSelection(selectableJobIds);
    });
  }

  void _clearUnavailableDownloadingFilter(AcquisitionLibraryItems items) {
    if (!_showDownloadingOnly || items.hasDownloadingItems) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _showDownloadingOnly) {
        setState(() => _showDownloadingOnly = false);
      }
    });
  }

  Widget _buildBookList(
    BuildContext context,
    List<Book> books, {
    required double bottomClearance,
    required Map<String, AcquisitionJob> linkedJobsByBookId,
    required List<AcquisitionJob> placeholderJobs,
    required AcquisitionDownloadsProvider? downloadsProvider,
    required ValueChanged<AcquisitionJob> onAcquisitionTap,
    required ValueChanged<AcquisitionJob> onAcquisitionSelectionToggle,
  }) {
    final libraryProvider = context.watch<LibraryProvider>();
    final isSelectionMode = libraryProvider.isSelectionMode;

    return ListView.builder(
      itemExtent: CollectionBookRow.extent(context),
      padding: EdgeInsets.only(
        left: libraryPageHorizontalPadding(context),
        right: libraryPageHorizontalPadding(context),
        bottom: bottomClearance,
      ),
      itemCount: books.length + placeholderJobs.length,
      itemBuilder: (context, index) {
        if (index >= books.length) {
          final job = placeholderJobs[index - books.length];
          final canSelect = job.status != AcquisitionJobStatus.completed;

          return AcquisitionPlaceholderListItem(
            job: job,
            onTap: () => onAcquisitionTap(job),
            isSelectionMode: canSelect && downloadsProvider?.selectedJobIds.isNotEmpty == true,
            isSelected: downloadsProvider?.selectedJobIds.contains(job.id) == true,
            onSelectToggle: canSelect ? () => onAcquisitionSelectionToggle(job) : null,
            onEnterSelectionMode: canSelect ? () => onAcquisitionSelectionToggle(job) : null,
          );
        }

        final book = books[index];
        final acquisitionJob = linkedJobsByBookId[book.id];
        final isFavorite = libraryProvider.isBookFavorite(book.id, book.isFavorite);

        return BookDeviceStatusBuilder(
          book: acquisitionJob == null ? book : null,
          builder: (deviceStatus) => BookListItem(
            book: book,
            isFavorite: isFavorite,
            onToggleFavorite: acquisitionJob == null
                ? (current) => toggleBookFavorite(context, book.id, current)
                : null,
            onTap: () => _navigateToBookDetails(context, book),
            onRemoveFromShelf: widget.isShelfView
                ? () => _removeBooksFromShelf(libraryProvider, selectedBookIds: {book.id})
                : null,
            isSelectionMode: isSelectionMode,
            isSelected: libraryProvider.isBookSelected(book.id),
            onSelectToggle: () => libraryProvider.toggleBookSelection(book.id),
            acquisitionJob: acquisitionJob,
            onAcquisitionTap: acquisitionJob == null ? null : () => onAcquisitionTap(acquisitionJob),
            isAcquisitionSelectionMode: downloadsProvider?.selectedJobIds.isNotEmpty == true,
            isAcquisitionSelected:
                acquisitionJob != null && downloadsProvider?.selectedJobIds.contains(acquisitionJob.id) == true,
            onAcquisitionSelectionToggle: acquisitionJob == null
                ? null
                : () => onAcquisitionSelectionToggle(acquisitionJob),
            deviceStatus: deviceStatus,
          ),
        );
      },
    );
  }

  void _navigateToBookDetails(BuildContext context, Book book) {
    context.pushNamed('BOOK_DETAILS', pathParameters: {'bookId': book.id});
  }

  Widget _buildEmptyState(
    LibraryProvider libraryProvider,
    AcquisitionDownloadsProvider? downloadsProvider,
    int sourceBookCount,
  ) {
    final query = libraryProvider.searchQuery.trim();

    if (widget.selectBooksForShelf) {
      return EmptyState(
        icon: sourceBookCount == 0 ? Icons.library_books_outlined : Icons.search_off,
        title: sourceBookCount == 0 ? 'No books to add' : 'No books found',
        subtitle: sourceBookCount == 0
            ? 'Books in your library that are not already on this shelf will appear here.'
            : 'Try adjusting your search or filters',
      );
    }

    if (widget.isShelfView) {
      if (sourceBookCount == 0) {
        return EmptyState(
          icon: Icons.menu_book_outlined,
          title: 'No books in this shelf',
          subtitle: 'Add books from your library to organize them here',
          action: EmptyStateAction(onPressed: _openShelfBookSelection, label: 'Add to shelf'),
        );
      }

      return const EmptyState(
        icon: Icons.search_off,
        title: 'No books found',
        subtitle: 'Try adjusting your search or filters',
      );
    }

    if (query.isNotEmpty) {
      return EmptyState(
        icon: Icons.search_off,
        title: 'No books found',
        subtitle: 'No books in your library match “$query”.',
        action: downloadsProvider?.isManagedAcquisitionReady == true
            ? EmptyStateAction(
                onPressed: () => _enterOnlineMode(downloadsProvider!, initialQuery: query, submitImmediately: true),
                label: 'Search online for “$query”',
              )
            : null,
      );
    }

    return EmptyState(
      icon: Icons.library_books_outlined,
      title: 'No books found',
      subtitle: 'Try adjusting your filters or add some books',
      action: EmptyStateAction(label: 'Add book', icon: Icons.add, onPressed: () => _showAddBook(downloadsProvider)),
    );
  }
}
