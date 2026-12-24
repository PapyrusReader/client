import 'package:uuid/uuid.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/library_view_store.dart';
import 'package:papyrus/data/repositories/library_repository.dart';
import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/models/shelf.dart';
import 'package:papyrus/models/shelves_view.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/providers/saved_views_provider.dart';

export 'package:papyrus/models/shelves_view.dart' show ShelfContentsFilter, ShelfSortOption, ShelfTypeFilter;

/// Provider for shelves page state management.
class ShelvesProvider extends SavedViewsProvider<ShelvesView> {
  ShelvesProvider({super.preferences, LibraryViewStore? viewStore})
    : _views = viewStore,
      _preferences = viewStore == null ? preferences : null,
      super(
        section: CollectionGridSection.shelves,
        store: viewStore?.shelves,
        initialMode: preferences?.shelvesViewMode ?? LibraryViewMode.grid,
      );

  final LibraryViewStore? _views;
  final PreferencesProvider? _preferences;
  DataStore? _dataStore;

  // Loading state
  bool _isLoading = false;
  String? _error;

  // Shelf collection controls
  ShelfContentsFilter _contentsFilter = ShelfContentsFilter.all;
  ShelfTypeFilter _typeFilter = ShelfTypeFilter.all;

  // Selected shelf for detail view
  Shelf? _selectedShelf;

  // Sorting state for shelves
  ShelfSortOption _shelfSortOption = ShelfSortOption.name;
  bool _shelfSortAscending = true;

  // Search
  String _searchQuery = '';

  /// Attach to a DataStore instance.
  void attach(DataStore dataStore) {
    if (_dataStore != dataStore) {
      _dataStore?.removeListener(_onDataStoreChanged);
      _dataStore = dataStore;
      _dataStore!.addListener(_onDataStoreChanged);
      notifyListeners();
    }
  }

  void _onDataStoreChanged() {
    // Update selected shelf if it was modified
    if (_selectedShelf != null) {
      _selectedShelf = _dataStore?.getShelf(_selectedShelf!.id);
    }

    notifyListeners();
  }

  @override
  void dispose() {
    _dataStore?.removeListener(_onDataStoreChanged);
    super.dispose();
  }

  bool get isLoading => _isLoading;
  String? get error => _error;

  ShelfContentsFilter get contentsFilter => _contentsFilter;
  ShelfTypeFilter get typeFilter => _typeFilter;

  bool get isListView => viewMode == LibraryViewMode.list;

  bool get hasActiveShelfControls =>
      activeViewName != null ||
      _contentsFilter != ShelfContentsFilter.all ||
      _typeFilter != ShelfTypeFilter.all ||
      _shelfSortOption != ShelfSortOption.name ||
      !_shelfSortAscending;

  /// Get all shelves, filtered and sorted according to current settings.
  List<Shelf> get shelves {
    if (_dataStore == null) {
      return [];
    }

    var list = List<Shelf>.from(_dataStore!.shelves);

    if (_searchQuery.isNotEmpty) {
      final query = _searchQuery.toLowerCase();

      list = list.where((shelf) {
        return shelf.name.toLowerCase().contains(query) || (shelf.description?.toLowerCase().contains(query) ?? false);
      }).toList();
    }

    switch (_contentsFilter) {
      case ShelfContentsFilter.all:
        break;
      case ShelfContentsFilter.withBooks:
        list = list.where((shelf) => _dataStore!.getBookCountForShelf(shelf.id) > 0).toList();
      case ShelfContentsFilter.empty:
        list = list.where((shelf) => _dataStore!.getBookCountForShelf(shelf.id) == 0).toList();
    }

    switch (_typeFilter) {
      case ShelfTypeFilter.all:
        break;
      case ShelfTypeFilter.regular:
        list = list.where((shelf) => !shelf.isSmart).toList();
      case ShelfTypeFilter.smart:
        list = list.where((shelf) => shelf.isSmart).toList();
    }

    _applySorting(list);
    return list;
  }

  bool get hasShelves => shelves.isNotEmpty;
  bool get hasAnyShelves => _dataStore?.shelves.isNotEmpty ?? false;

  Shelf? get selectedShelf => _selectedShelf;

  String get searchQuery => _searchQuery;

  ShelfSortOption get shelfSortOption => _shelfSortOption;
  bool get shelfSortAscending => _shelfSortAscending;

  /// Get total book count across all shelves.
  int get totalBookCount {
    if (_dataStore == null) {
      return 0;
    }

    return _dataStore!.shelves.fold(0, (sum, shelf) => sum + _dataStore!.getBookCountForShelf(shelf.id));
  }

  /// Loads all shelves data. With DataStore, this is instant since data is already loaded.
  Future<void> loadShelves() async {
    _isLoading = true;
    _error = null;
    notifyListeners();

    try {
      // Simulate network delay for realistic UX
      await Future.delayed(const Duration(milliseconds: 100));
      _isLoading = false;
      notifyListeners();
    } catch (error) {
      _error = 'Failed to load shelves: $error';
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Sets the search query and filters shelves.
  void setSearchQuery(String query) {
    if (_searchQuery != query) {
      _searchQuery = query;
      notifyListeners();
    }
  }

  /// Clears the search query.
  void clearSearch() {
    if (_searchQuery.isNotEmpty) {
      _searchQuery = '';
      notifyListeners();
    }
  }

  @override
  void resetTransientState() {
    _searchQuery = '';
    _selectedShelf = null;
  }

  @override
  ShelvesView captureView() => ShelvesView(
    contents: _contentsFilter,
    type: _typeFilter,
    sort: _shelfSortOption,
    ascending: _shelfSortAscending,
    mode: viewMode,
    coverWidth: gridDensity.width,
  );

  @override
  void applyViewControls(ShelvesView? view) {
    _contentsFilter = view?.contents ?? ShelfContentsFilter.all;
    _typeFilter = view?.type ?? ShelfTypeFilter.all;
    _shelfSortOption = view?.sort ?? ShelfSortOption.name;
    _shelfSortAscending = view?.ascending ?? true;
  }

  @override
  void setViewMode(LibraryViewMode mode) {
    _preferences?.shelvesViewMode = mode;
    super.setViewMode(mode);
  }

  /// Sets the shelf occupancy filter.
  void setContentsFilter(ShelfContentsFilter filter) {
    if (_contentsFilter != filter) {
      _contentsFilter = filter;
      viewChanged();
    }
  }

  /// Sets the shelf type filter.
  void setTypeFilter(ShelfTypeFilter filter) {
    if (_typeFilter != filter) {
      _typeFilter = filter;
      viewChanged();
    }
  }

  /// Sets the shelf sort option and its explicit direction.
  void setShelfSortOption(ShelfSortOption option, {required bool ascending}) {
    if (_shelfSortOption == option && _shelfSortAscending == ascending) {
      return;
    }

    _shelfSortOption = option;
    _shelfSortAscending = ascending;
    viewChanged();
  }

  void clearShelfControls() => resetView();

  /// Applies the current sorting to a shelves list.
  void _applySorting(List<Shelf> list) {
    list.sort((left, right) {
      int result;

      switch (_shelfSortOption) {
        case ShelfSortOption.name:
          result = left.name.toLowerCase().compareTo(right.name.toLowerCase());
        case ShelfSortOption.bookCount:
          final aCount = _dataStore?.getBookCountForShelf(left.id) ?? 0;
          final bCount = _dataStore?.getBookCountForShelf(right.id) ?? 0;
          result = aCount.compareTo(bCount);
        case ShelfSortOption.dateCreated:
          result = left.createdAt.compareTo(right.createdAt);
        case ShelfSortOption.dateModified:
          result = left.updatedAt.compareTo(right.updatedAt);
      }

      return _shelfSortAscending ? result : -result;
    });
  }

  /// Gets child shelves of a parent shelf.
  List<Shelf> getChildShelves(String parentShelfId) {
    if (_dataStore == null) {
      return [];
    }

    return _dataStore!.getChildShelves(parentShelfId);
  }

  /// Selects a shelf for detail view.
  void selectShelf(Shelf? shelf) {
    _selectedShelf = shelf;
    notifyListeners();
  }

  /// Creates a new shelf.
  Future<Shelf> createShelf({
    required String name,
    String? description,
    String? colorHex,
    IconData? icon,
    EntityRepository<Shelf>? repository,
  }) async {
    if (_dataStore == null) {
      throw Exception('DataStore not attached');
    }

    final now = DateTime.now();

    final newShelf = Shelf(
      id: const Uuid().v4(),
      name: name,
      description: description,
      colorHex: colorHex,
      icon: icon,
      sortOrder: _dataStore!.shelves.length,
      createdAt: now,
      updatedAt: now,
    );

    await _dataStore!.addShelf(newShelf, repository: repository);
    return newShelf;
  }

  /// Updates an existing shelf.
  Future<void> updateShelf({
    required String shelfId,
    Shelf? previous,
    EntityRepository<Shelf>? repository,
    String? name,
    String? description,
    bool clearDescription = false,
    String? colorHex,
    IconData? icon,
  }) async {
    if (_dataStore == null) {
      throw Exception('DataStore not attached');
    }

    final shelf = previous ?? _dataStore!.getShelf(shelfId);

    if (shelf == null) {
      throw Exception('Shelf not found');
    }

    final updatedShelf = shelf.copyWith(
      name: name,
      description: description,
      clearDescription: clearDescription,
      colorHex: colorHex,
      icon: icon,
      updatedAt: DateTime.now(),
    );

    await _dataStore!.updateShelf(updatedShelf, previous: shelf, repository: repository);

    // Update selected shelf if it's the one being edited
    if (_selectedShelf?.id == shelfId) {
      _selectedShelf = updatedShelf;
    }
  }

  /// Deletes a shelf by ID.
  Future<void> deleteShelf(String shelfId, {EntityRepository<Shelf>? repository}) async {
    if (_dataStore == null) {
      throw Exception('DataStore not attached');
    }

    final shelf = _dataStore!.getShelf(shelfId);

    if (shelf == null) {
      throw Exception('Shelf not found');
    }

    final scope = viewScope;
    await _dataStore!.deleteShelf(shelfId, repository: repository);

    // Clear selected shelf if it was deleted
    if (_selectedShelf?.id == shelfId) {
      _selectedShelf = null;
    }

    if (scope != null) {
      // The shelf is already gone even if its local preferences cannot be removed.
      try {
        await _views?.forShelf(shelfId).clear(scope);
      } catch (error, stack) {
        FlutterError.reportError(
          FlutterErrorDetails(exception: error, stack: stack, library: 'Shelf view preferences'),
        );
      }
    }
  }

  /// Adds a book to a shelf.
  Future<void> addBookToShelf({required String shelfId, required String bookId}) async {
    if (_dataStore == null) {
      throw Exception('DataStore not attached');
    }

    await _dataStore!.addBookToShelf(bookId, shelfId);

    // Update the shelf's updatedAt timestamp
    final shelf = _dataStore!.getShelf(shelfId);

    if (shelf != null) {
      await _dataStore!.updateShelf(shelf.copyWith(updatedAt: DateTime.now()), previous: shelf);
    }
  }

  /// Removes a book from a shelf.
  Future<void> removeBookFromShelf({required String shelfId, required String bookId}) async {
    if (_dataStore == null) {
      throw Exception('DataStore not attached');
    }

    await _dataStore!.removeBookFromShelf(bookId, shelfId);

    // Update the shelf's updatedAt timestamp
    final shelf = _dataStore!.getShelf(shelfId);

    if (shelf != null) {
      await _dataStore!.updateShelf(shelf.copyWith(updatedAt: DateTime.now()), previous: shelf);
    }
  }

  /// Reorders shelves (drag and drop).
  Future<void> reorderShelves(int oldIndex, int newIndex) async {
    if (_dataStore == null) {
      return;
    }

    final shelfList = List<Shelf>.from(_dataStore!.shelves);
    shelfList.sort((left, right) => left.sortOrder.compareTo(right.sortOrder));

    if (oldIndex < newIndex) {
      newIndex -= 1;
    }

    final shelf = shelfList.removeAt(oldIndex);
    shelfList.insert(newIndex, shelf);

    // Update sort orders in DataStore
    for (var i = 0; i < shelfList.length; i++) {
      await _dataStore!.updateShelf(shelfList[i].copyWith(sortOrder: i), previous: shelfList[i]);
    }
  }

  /// Get book count for a specific shelf.
  int getBookCountForShelf(String shelfId) {
    if (_dataStore == null) {
      return 0;
    }

    return _dataStore!.getBookCountForShelf(shelfId);
  }

  /// Get cover previews for a shelf.
  List<CoverPreview> getCoverPreviewsForShelf(String shelfId) {
    if (_dataStore == null) {
      return [];
    }

    return _dataStore!.getCoverPreviewsForShelf(shelfId);
  }

  /// Refreshes shelves data.
  Future<void> refresh() async {
    await loadShelves();
  }
}
