import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/library_view_store.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/models/library_filters.dart';
import 'package:papyrus/models/library_view.dart';
import 'package:papyrus/providers/collection_grid_density.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/providers/enums/library_sort_option.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/utils/book_language.dart';

class LibraryProvider extends ChangeNotifier implements CollectionViewControls {
  static const defaultSortOption = LibrarySortOption.lastRead;

  final bool selectionOnly;
  final LibraryProvider? _favoriteDelegate;
  final DataStore? _dataStore;
  final bool _ownsGridDensity;
  final LibraryViewStore? _viewStore;
  final double _initialCoverWidth;
  String? _viewScope;
  String? _activeViewName;
  Map<String, LibraryView> _savedViews = {};
  bool _restoringView = false;
  int _revision = 0;

  String? get viewScope => _viewScope;
  String? get activeViewName => _activeViewName;
  Iterable<String> get savedViewNames => _savedViews.keys;

  @override
  final CollectionGridDensity gridDensity;
  @override
  final gridAvailableWidth = ValueNotifier(0.0);

  LibraryProvider({
    LibraryProvider? favoriteDelegate,
    DataStore? dataStore,
    PreferencesProvider? preferences,
    LibraryViewStore? viewStore,
    this.selectionOnly = false,
  }) : _favoriteDelegate = favoriteDelegate,
       _dataStore = dataStore,
       _viewStore = viewStore,
       _initialCoverWidth = preferences?.gridItemWidth(CollectionGridSection.books) ?? CollectionGridSize.defaultWidth,
       _ownsGridDensity = preferences != null || favoriteDelegate == null,
       gridDensity = preferences == null && favoriteDelegate != null
           ? favoriteDelegate.gridDensity
           : CollectionGridDensity(
               section: CollectionGridSection.books,
               preferences: viewStore == null ? preferences : null,
             ) {
    _favoriteDelegate?.addListener(_onFavoriteDelegateChanged);
    _dataStore?.addListener(_onFavoriteDelegateChanged);

    if (_ownsGridDensity) {
      gridDensity.addListener(_viewChanged);
    }
  }

  String _searchQuery = '';
  LibraryFilters _filters = LibraryFilters();
  LibraryViewMode _viewMode = LibraryViewMode.grid;
  LibrarySortOption _sortOption = defaultSortOption;

  // Selection mode state
  bool _isSelectionMode = false;
  final Set<String> _selectedBookIds = {};

  /// Track favorite status overrides for books.
  /// Key is book ID, value is the overridden favorite status.
  final Map<String, bool> _favoriteOverrides = {};

  /// Whether selection mode is active.
  bool get isSelectionMode => selectionOnly || _isSelectionMode;

  /// Currently selected book IDs.
  Set<String> get selectedBookIds => Set.unmodifiable(_selectedBookIds);

  /// Number of selected books.
  int get selectedCount => _selectedBookIds.length;

  /// Current view mode (grid or list).
  @override
  LibraryViewMode get viewMode => _viewMode;

  /// Current sort option.
  LibrarySortOption get sortOption => _sortOption;

  /// Current search query.
  String get searchQuery => _searchQuery;

  LibraryFilters get filters => _filters;

  int get activeFilterCount => _filters.activeCategoryCount;

  Set<String> get selectedAuthors => _filters.authors;

  Set<String> get selectedLanguages => _filters.languages;

  Set<String> get selectedFormats => _filters.formats;

  Set<String> get selectedShelfIds => _filters.shelfIds;

  Set<String> get selectedTopicIds => _filters.topicIds;

  Set<LibraryReadingStatus> get selectedStatuses => _filters.statuses;

  FavoriteFilter get favoriteFilter => _filters.favoriteFilter;

  void setViewScope(String? scope) {
    if (_viewScope == scope) {
      return;
    }

    _revision++;
    _viewScope = scope;
    final session = scope == null ? null : _viewStore?.read(scope);
    _searchQuery = '';
    _selectedBookIds.clear();
    _isSelectionMode = false;
    _restoreSession(session);
    notifyListeners();
  }

  void _restoreSession(LibraryViewSession? session) {
    _savedViews = session?.saved ?? {};
    _activeViewName = session?.activeName;
    _restoreView(
      session?.current ??
          LibraryView(
            filters: LibraryFilters(),
            sort: defaultSortOption,
            mode: LibraryViewMode.grid,
            coverWidth: _initialCoverWidth,
          ),
    );
  }

  LibraryView _captureView() => LibraryView(
    filters: _filters,
    sort: _sortOption,
    mode: _viewMode,
    coverWidth: gridDensity.width,
  );

  void _restoreView(LibraryView view) {
    _filters = view.filters;
    _sortOption = view.sort;
    _viewMode = view.mode;
    _restoringView = true;
    gridDensity.width = view.coverWidth;
    _restoringView = false;
  }

  void _viewChanged() {
    if (_restoringView) {
      return;
    }

    _activeViewName = null;
    unawaited(
      _persistView().catchError((Object error, StackTrace stack) {
        FlutterError.reportError(
          FlutterErrorDetails(exception: error, stack: stack, library: 'Books view preferences'),
        );
      }),
    );
    notifyListeners();
  }

  Future<void> _persistView({MapEntry<String, LibraryView>? saved, MapEntry<String, LibraryView>? previous}) async {
    _revision++;
    final scope = _viewScope;

    if (scope != null) {
      await _viewStore?.write(
        scope,
        current: _captureView(),
        activeName: _activeViewName,
        saved: saved,
        previous: previous,
      );
    }
  }

  bool nameAvailable(String name, {String? except}) =>
      name.trim().isNotEmpty &&
      !_savedViews.keys.any((key) => key != except && key.toLowerCase() == name.trim().toLowerCase());

  Future<void> saveView(String name) {
    name = name.trim();

    if (!nameAvailable(name) || _viewScope == null) {
      throw StateError('Choose an available view name.');
    }

    return _saveCurrentAs(name);
  }

  Future<void> updateView(String name) {
    if (!_savedViews.containsKey(name)) {
      throw StateError('This view no longer exists.');
    }

    return _saveCurrentAs(name);
  }

  Future<void> _saveCurrentAs(String name) {
    final oldView = _savedViews[name];
    final view = _captureView();
    _savedViews[name] = view;
    _activeViewName = name;
    return _saveAndNotify(saved: MapEntry(name, view), previous: oldView == null ? null : MapEntry(name, oldView));
  }

  Future<void> selectView(String name) {
    _restoreView(_savedViews[name]!);
    _activeViewName = name;
    return _saveAndNotify();
  }

  Future<void> renameView(String name, String newName) {
    newName = newName.trim();

    if (!nameAvailable(newName, except: name)) {
      throw StateError('Choose an available view name.');
    }

    final view = _savedViews.remove(name)!;
    _savedViews[newName] = view;

    if (_activeViewName == name) {
      _activeViewName = newName;
    }

    return _saveAndNotify(saved: MapEntry(newName, view), previous: MapEntry(name, view));
  }

  Future<void> deleteView(String name) {
    final view = _savedViews.remove(name)!;

    if (_activeViewName == name) {
      _activeViewName = null;
    }

    return _saveAndNotify(previous: MapEntry(name, view));
  }

  Future<void> _saveAndNotify({MapEntry<String, LibraryView>? saved, MapEntry<String, LibraryView>? previous}) async {
    final scope = _viewScope!;
    final write = _persistView(saved: saved, previous: previous);
    final revision = _revision;
    notifyListeners();

    try {
      await write;
    } catch (_) {
      if (_revision == revision) {
        _restoreSession(_viewStore?.read(scope));
        notifyListeners();
      }

      rethrow;
    }
  }

  @override
  void setViewMode(LibraryViewMode mode) {
    if (_viewMode == mode) {
      return;
    }

    _viewMode = mode;
    _viewChanged();
  }

  void setSortOption(LibrarySortOption option) {
    if (_sortOption == option) {
      return;
    }

    _sortOption = option;
    _viewChanged();
  }

  void setStatusFilters(Set<LibraryReadingStatus> statuses) {
    applyFilters(_filters.copyWith(statuses: statuses));
  }

  void setFavoriteFilter(FavoriteFilter favoriteFilter) {
    applyFilters(_filters.copyWith(favoriteFilter: favoriteFilter));
  }

  void setAuthorFilters(Set<String> authors) {
    applyFilters(_filters.copyWith(authors: _normalizeFilterValues(authors)));
  }

  void setLanguageFilters(Set<String> languages) {
    applyFilters(_filters.copyWith(languages: languages.map(normalizeBookLanguage).whereType<String>().toSet()));
  }

  void setFormatFilters(Set<String> formats) {
    applyFilters(_filters.copyWith(formats: _normalizeFilterValues(formats)));
  }

  void setShelfFilters(Set<String> shelfIds) {
    applyFilters(_filters.copyWith(shelfIds: shelfIds));
  }

  void setTopicFilters(Set<String> topicIds) {
    applyFilters(_filters.copyWith(topicIds: topicIds));
  }

  void applyFilters(LibraryFilters filters) {
    if (_filters == filters) {
      return;
    }

    _filters = filters;
    _viewChanged();
  }

  void clearFilters() {
    applyFilters(LibraryFilters());
  }

  bool get canResetQuickFilters =>
      _activeViewName != null ||
      !_filters.isEmpty ||
      _sortOption != defaultSortOption ||
      _viewMode != LibraryViewMode.grid;

  void resetQuickFilters() {
    if (!canResetQuickFilters) {
      return;
    }

    _filters = LibraryFilters();
    _sortOption = defaultSortOption;
    _viewMode = LibraryViewMode.grid;
    _viewChanged();
  }

  List<Book> filterBooks(
    List<Book> books, {
    required DataStore dataStore,
    LibraryFilters? filters,
    Map<String, Set<String>> folderBookIds = const {},
  }) {
    final searchQuery = _searchQuery.trim().toLowerCase();
    final appliedFilters = filters ?? _filters;

    final folderMatches = {
      for (final id in appliedFilters.folderIds) ...?folderBookIds[id],
    };

    return books.where((book) {
      if (appliedFilters.folderIds.isNotEmpty && !folderMatches.contains(book.id)) {
        return false;
      }

      if (searchQuery.isNotEmpty &&
          !book.title.toLowerCase().contains(searchQuery) &&
          !book.allAuthors.toLowerCase().contains(searchQuery)) {
        return false;
      }

      if (appliedFilters.statuses.isNotEmpty && !appliedFilters.statuses.contains(book.readingStatus)) {
        return false;
      }

      final isFavorite = isBookFavorite(book.id, book.isFavorite);

      if (appliedFilters.favoriteFilter == FavoriteFilter.favorites && !isFavorite) {
        return false;
      }

      if (appliedFilters.favoriteFilter == FavoriteFilter.notFavorites && isFavorite) {
        return false;
      }

      if (appliedFilters.authors.isNotEmpty &&
          ![
            book.author,
            ...book.coAuthors,
          ].any((author) => appliedFilters.authors.contains(_normalizeFilterValue(author)))) {
        return false;
      }

      if (appliedFilters.languages.isNotEmpty &&
          !appliedFilters.languages.contains(normalizeBookLanguage(book.language))) {
        return false;
      }

      if (appliedFilters.formats.isNotEmpty &&
          !appliedFilters.formats.contains(_normalizeFilterValue(book.formatLabel))) {
        return false;
      }

      if (appliedFilters.shelfIds.isNotEmpty &&
          !dataStore.getShelfIdsForBook(book.id).any(appliedFilters.shelfIds.contains)) {
        return false;
      }

      if (appliedFilters.topicIds.isNotEmpty &&
          !dataStore.getTagIdsForBook(book.id).any(appliedFilters.topicIds.contains)) {
        return false;
      }

      if (appliedFilters.publishers.isNotEmpty &&
          !appliedFilters.publishers.contains(_normalizeFilterValue(book.publisher))) {
        return false;
      }

      if (appliedFilters.seriesNames.isNotEmpty &&
          !appliedFilters.seriesNames.contains(_normalizeFilterValue(book.seriesName))) {
        return false;
      }

      if (appliedFilters.progressRange case final range? when !range.contains(book.currentPosition)) {
        return false;
      }

      if (appliedFilters.ratings.isNotEmpty || appliedFilters.includeUnrated) {
        final rating = book.rating;

        if (rating == null ? !appliedFilters.includeUnrated : !appliedFilters.ratings.contains(rating)) {
          return false;
        }
      }

      if (appliedFilters.publicationDateRange case final range? when !range.contains(book.publicationDate)) {
        return false;
      }

      if (appliedFilters.dateAddedRange case final range? when !range.contains(book.addedAt)) {
        return false;
      }

      if (appliedFilters.lastReadDateRange case final range? when !range.contains(book.lastReadAt)) {
        return false;
      }

      return true;
    }).toList();
  }

  List<Book> sortBooks(List<Book> books) {
    final sorted = List<Book>.of(books);

    sorted.sort((left, right) {
      final comparison = _compareBooks(left, right);
      return comparison != 0 ? comparison : left.id.compareTo(right.id);
    });

    return sorted;
  }

  int _compareBooks(Book left, Book right) {
    switch (_sortOption) {
      case LibrarySortOption.dateAddedNewest:
        return right.addedAt.compareTo(left.addedAt);
      case LibrarySortOption.dateAddedOldest:
        return left.addedAt.compareTo(right.addedAt);
      case LibrarySortOption.titleAZ:
        return left.title.toLowerCase().compareTo(right.title.toLowerCase());
      case LibrarySortOption.titleZA:
        return right.title.toLowerCase().compareTo(left.title.toLowerCase());
      case LibrarySortOption.authorAZ:
        return left.author.toLowerCase().compareTo(right.author.toLowerCase());
      case LibrarySortOption.authorZA:
        return right.author.toLowerCase().compareTo(left.author.toLowerCase());
      case LibrarySortOption.lastRead:
        if (left.lastReadAt == null && right.lastReadAt == null) {
          return 0;
        }

        if (left.lastReadAt == null) {
          return 1;
        }

        if (right.lastReadAt == null) {
          return -1;
        }

        return right.lastReadAt!.compareTo(left.lastReadAt!);
      case LibrarySortOption.ratingAsc:
        if (left.rating == null && right.rating == null) {
          return 0;
        }

        if (left.rating == null) {
          return 1;
        }

        if (right.rating == null) {
          return -1;
        }

        return left.rating!.compareTo(right.rating!);
      case LibrarySortOption.ratingDesc:
        if (left.rating == null && right.rating == null) {
          return 0;
        }

        if (left.rating == null) {
          return 1;
        }

        if (right.rating == null) {
          return -1;
        }

        return right.rating!.compareTo(left.rating!);
      case LibrarySortOption.progressAsc:
        return left.currentPosition.compareTo(right.currentPosition);
      case LibrarySortOption.progressDesc:
        return right.currentPosition.compareTo(left.currentPosition);
    }
  }

  /// Set the search query.
  void setSearchQuery(String query) {
    if (_searchQuery != query) {
      _searchQuery = query;
      notifyListeners();
    }
  }

  /// Clear only the text search query.
  void clearSearch() {
    if (_searchQuery.isEmpty) {
      return;
    }

    _searchQuery = '';
    notifyListeners();
  }

  /// Check if a book is favorited (considering overrides).
  bool isBookFavorite(String bookId, bool originalFavorite) {
    final favoriteDelegate = _favoriteDelegate;

    if (favoriteDelegate != null) {
      return favoriteDelegate.isBookFavorite(bookId, originalFavorite);
    }

    if (_dataStore != null) {
      return _dataStore.getBook(bookId)?.isFavorite ?? originalFavorite;
    }

    return _favoriteOverrides[bookId] ?? originalFavorite;
  }

  /// Toggle the favorite status of a book.
  Future<void> toggleFavorite(String bookId, bool currentFavorite) async {
    final favoriteDelegate = _favoriteDelegate;

    if (favoriteDelegate != null) {
      await favoriteDelegate.toggleFavorite(bookId, currentFavorite);
      return;
    }

    final store = _dataStore;

    if (store != null) {
      final book = store.getBook(bookId);

      if (book == null) {
        return;
      }

      await store.updateBookAndWait(book.copyWith(isFavorite: !currentFavorite), previous: book);
      return;
    }

    _favoriteOverrides[bookId] = !currentFavorite;
    notifyListeners();
  }

  /// Get the effective favorite status for a book.
  bool? getFavoriteOverride(String bookId) {
    final favoriteDelegate = _favoriteDelegate;

    if (favoriteDelegate != null) {
      return favoriteDelegate.getFavoriteOverride(bookId);
    }

    return _favoriteOverrides[bookId];
  }

  /// Enter selection mode, optionally pre-selecting a book.
  void enterSelectionMode([String? initialBookId]) {
    _isSelectionMode = true;
    _selectedBookIds.clear();

    if (initialBookId != null) {
      _selectedBookIds.add(initialBookId);
    }

    notifyListeners();
  }

  /// Exit selection mode and clear selection.
  void exitSelectionMode() {
    _isSelectionMode = false;
    _selectedBookIds.clear();
    notifyListeners();
  }

  /// Toggle selection of a single book.
  void toggleBookSelection(String bookId) {
    if (_selectedBookIds.contains(bookId)) {
      _selectedBookIds.remove(bookId);

      if (_selectedBookIds.isEmpty) {
        exitSelectionMode();
      }
    } else {
      _selectedBookIds.add(bookId);
    }

    notifyListeners();
  }

  /// Whether a specific book is selected.
  bool isBookSelected(String bookId) => _selectedBookIds.contains(bookId);

  /// Select all given book IDs.
  void selectAll(Iterable<String> bookIds) {
    _selectedBookIds.addAll(bookIds);
    notifyListeners();
  }

  void deselectBooks(Iterable<String> bookIds) {
    _selectedBookIds.removeAll(bookIds);
    notifyListeners();
  }

  /// Deselect all books (stays in selection mode).
  void deselectAll() {
    _selectedBookIds.clear();
    notifyListeners();
  }

  static String? _normalizeFilterValue(String? value) {
    final normalized = value?.trim().toLowerCase();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }

  static Set<String> _normalizeFilterValues(Set<String> values) {
    return values.map(_normalizeFilterValue).whereType<String>().toSet();
  }

  void _onFavoriteDelegateChanged() {
    notifyListeners();
  }

  @override
  void dispose() {
    _revision++;
    gridAvailableWidth.dispose();
    _favoriteDelegate?.removeListener(_onFavoriteDelegateChanged);
    _dataStore?.removeListener(_onFavoriteDelegateChanged);

    if (_ownsGridDensity) {
      gridDensity.dispose();
    }

    super.dispose();
  }
}
