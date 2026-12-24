import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/models/library_filters.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/providers/enums/library_sort_option.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/providers/shelves_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_helpers.dart';

void main() {
  group('LibraryProvider', () {
    late LibraryProvider provider;

    setUp(() {
      provider = LibraryProvider();
    });

    tearDown(() {
      provider.dispose();
    });

    test('selection-only library stays selectable after the last book is deselected', () {
      final picker = LibraryProvider(selectionOnly: true);
      addTearDown(picker.dispose);
      expect(picker.isSelectionMode, isTrue);
      picker.toggleBookSelection('book');
      expect(picker.selectedCount, 1);
      picker.toggleBookSelection('book');
      expect(picker.selectedCount, 0);
      expect(picker.isSelectionMode, isTrue);
      picker.selectAll(['book']);
      picker.exitSelectionMode();
      expect(picker.selectedCount, 0);
      expect(picker.isSelectionMode, isTrue);
    });

    test('folder facets use a union within the category and intersect with other filters', () {
      final store = createTestDataStore();
      addTearDown(store.dispose);
      final first = buildTestBook(id: 'first', author: 'Ada');
      final second = buildTestBook(id: 'second', author: 'Ada');
      final third = buildTestBook(id: 'third', author: 'Other');
      final books = [first, second, third];
      final memberships = {
        'one': {'first', 'third'},
        'two': {'first', 'second'},
      };
      provider.applyFilters(LibraryFilters(folderIds: {'one', 'two'}, authors: {'ada'}));
      expect(provider.activeFilterCount, 2);
      expect(
        provider.filterBooks(books, dataStore: store, folderBookIds: memberships).map((book) => book.id),
        ['first', 'second'],
      );
      expect(provider.filterBooks(books, dataStore: store), isEmpty);
      provider.applyFilters(provider.filters.copyWith(folderIds: {'disconnected'}));
      expect(provider.filterBooks(books, dataStore: store, folderBookIds: memberships), isEmpty);
      provider.resetQuickFilters();
      expect(provider.filterBooks(books, dataStore: store), books);
    });

    group('initial state', () {
      test('uses the default view, sort, search, and filters', () {
        expect(provider.viewMode, LibraryViewMode.grid);
        expect(provider.sortOption, LibrarySortOption.lastRead);
        expect(provider.searchQuery, isEmpty);
        expect(provider.filters.isEmpty, isTrue);
        expect(provider.activeFilterCount, 0);
      });
    });

    test('sorts by most recently read by default, with unread books last', () {
      final unread = buildTestBook(id: 'a-unread').copyWith(clearLastReadAt: true);
      final earlier = unread.copyWith(id: 'b-earlier', lastReadAt: DateTime(2026, 1));
      final latest = unread.copyWith(id: 'c-latest', lastReadAt: DateTime(2026, 2));
      expect(provider.sortBooks([unread, earlier, latest]), [latest, earlier, unread]);
    });

    group('sorting ties', () {
      for (final option in LibrarySortOption.values) {
        test('$option keeps equal values ordered after a favorite refresh', () {
          provider.setSortOption(option);
          final first = buildTestBook(id: 'a', title: 'Same title', author: 'Same author');
          final second = first.copyWith(id: 'b');
          final original = [first, second];
          final refreshed = [second.copyWith(isFavorite: true), first];
          expect(provider.sortBooks(original).map((book) => book.id), ['a', 'b']);
          expect(provider.sortBooks(refreshed).map((book) => book.id), ['a', 'b']);
          expect(refreshed.first.id, 'b');
        });
      }

      test('date added remains the primary key in both directions', () {
        final oldest = buildTestBook(id: 'z').copyWith(addedAt: DateTime(2026, 1));
        final first = oldest.copyWith(id: 'a', addedAt: DateTime(2026, 2));
        final second = first.copyWith(id: 'b', isFavorite: true);
        final books = [second, oldest, first];
        provider.setSortOption(LibrarySortOption.dateAddedNewest);
        expect(provider.sortBooks(books).map((book) => book.id), ['a', 'b', 'z']);
        provider.setSortOption(LibrarySortOption.dateAddedOldest);
        expect(provider.sortBooks(books).map((book) => book.id), ['z', 'a', 'b']);
      });
    });

    group('view mode', () {
      test('saves independent layouts for Books and Shelves', () async {
        SharedPreferences.setMockInitialValues({'library_grid_item_width': 200.0});
        final prefs = await SharedPreferences.getInstance();
        final preferences = PreferencesProvider(prefs);
        final library = LibraryProvider(preferences: preferences);
        final shelves = ShelvesProvider(preferences: preferences);
        final shelf = LibraryProvider(favoriteDelegate: library);
        addTearDown(preferences.dispose);
        addTearDown(library.dispose);
        addTearDown(shelves.dispose);
        addTearDown(shelf.dispose);

        expect(library.gridDensity.width, 200);
        expect(shelf.gridDensity.width, 200);
        expect(shelves.gridDensity.width, 160);

        shelves.gridDensity.width = 80;
        expect(library.gridDensity.width, 200);
        expect(shelf.gridDensity.width, 200);
        shelf.gridDensity.width = 240;
        expect(library.gridDensity.width, 240);
        expect(shelves.gridDensity.width, 80);
        shelves.setViewMode(LibraryViewMode.list);
        expect(library.viewMode, LibraryViewMode.grid);
        expect(shelves.hasActiveShelfControls, isFalse);
        shelves.setTypeFilter(ShelfTypeFilter.smart);
        shelves.clearShelfControls();
        expect(shelves.viewMode, LibraryViewMode.list);
        shelf.setViewMode(LibraryViewMode.list);
        expect(library.viewMode, LibraryViewMode.list);
        expect(library.canResetQuickFilters, isFalse);
        library.resetQuickFilters();
        expect(library.gridDensity.width, 240);

        await prefs.reload();
        final restoredPreferences = PreferencesProvider(prefs);
        final restoredBooks = LibraryProvider(preferences: restoredPreferences);
        final restoredShelves = ShelvesProvider(preferences: restoredPreferences);
        addTearDown(restoredPreferences.dispose);
        addTearDown(restoredBooks.dispose);
        addTearDown(restoredShelves.dispose);
        expect(restoredBooks.gridDensity.width, 240);
        expect(restoredShelves.gridDensity.width, 80);
        expect(restoredShelves.viewMode, LibraryViewMode.list);
        restoredShelves.setViewMode(LibraryViewMode.grid);
        final reopened = ShelvesProvider(preferences: restoredPreferences);
        addTearDown(reopened.dispose);
        expect(reopened.viewMode, LibraryViewMode.grid);
      });

      test('bounds and snaps grid size, ignoring unchanged values', () {
        var notifications = 0;
        provider.addListener(() => notifications++);
        provider.gridDensity.width = 160;
        expect(notifications, 0);
        provider.gridDensity.width = 173;
        expect(provider.gridDensity.width, 180);
        provider.gridDensity.width = -1;
        expect(provider.gridDensity.width, 60);
        provider.gridDensity.width = 1000;
        expect(provider.gridDensity.width, 320);
        provider.gridDensity.width = double.nan;
        expect(provider.gridDensity.width, 160);
      });

      test('sets each view mode explicitly', () {
        provider.setViewMode(LibraryViewMode.list);
        expect(provider.viewMode, LibraryViewMode.list);
        provider.setViewMode(LibraryViewMode.grid);
        expect(provider.viewMode, LibraryViewMode.grid);
      });

      test('does not notify when the view mode is unchanged', () {
        var notifications = 0;
        provider.addListener(() => notifications++);
        provider.setViewMode(LibraryViewMode.grid);
        expect(notifications, 0);
      });
    });

    group('structured filters', () {
      test('category setters update the shared filter model', () {
        provider.setStatusFilters({LibraryReadingStatus.inProgress, LibraryReadingStatus.completed});
        provider.setFavoriteFilter(FavoriteFilter.favorites);
        provider.setAuthorFilters({' J.R.R. Tolkien '});
        provider.setLanguageFilters({'EN'});
        provider.setFormatFilters({' EPUB '});
        provider.setShelfFilters({'shelf-1'});
        provider.setTopicFilters({'topic-1'});
        expect(provider.selectedStatuses, {LibraryReadingStatus.inProgress, LibraryReadingStatus.completed});
        expect(provider.favoriteFilter, FavoriteFilter.favorites);
        expect(provider.selectedAuthors, {'j.r.r. tolkien'});
        expect(provider.selectedLanguages, {'en'});
        expect(provider.selectedFormats, {'epub'});
        expect(provider.selectedShelfIds, {'shelf-1'});
        expect(provider.selectedTopicIds, {'topic-1'});
        expect(provider.activeFilterCount, 7);
      });

      test('applyFilters replaces the entire filter draft with one notification', () {
        var notifications = 0;
        provider.addListener(() => notifications++);

        final filters = LibraryFilters(
          authors: {'frank herbert'},
          statuses: {LibraryReadingStatus.completed},
          ratings: {5},
        );

        provider.applyFilters(filters);
        expect(provider.filters, filters);
        expect(provider.activeFilterCount, 3);
        expect(notifications, 1);
      });

      test('clearFilters clears structured filters without clearing search', () {
        provider.setSearchQuery('dune');
        provider.setStatusFilters({LibraryReadingStatus.completed});
        provider.setFavoriteFilter(FavoriteFilter.notFavorites);
        provider.clearFilters();
        expect(provider.filters.isEmpty, isTrue);
        expect(provider.searchQuery, 'dune');
      });

      test('resetQuickFilters resets filters and sort while preserving the layout', () {
        provider.setStatusFilters({LibraryReadingStatus.inProgress});
        provider.setSortOption(LibrarySortOption.titleAZ);
        provider.setViewMode(LibraryViewMode.list);
        provider.resetQuickFilters();
        expect(provider.filters.isEmpty, isTrue);
        expect(provider.sortOption, LibrarySortOption.lastRead);
        expect(provider.viewMode, LibraryViewMode.list);
        expect(provider.canResetQuickFilters, isFalse);
      });
    });

    group('search query', () {
      test('sets and clears plain text search independently', () {
        provider.setStatusFilters({LibraryReadingStatus.inProgress});
        provider.setSearchQuery('tolkien');
        provider.clearSearch();
        expect(provider.searchQuery, isEmpty);
        expect(provider.selectedStatuses, {LibraryReadingStatus.inProgress});
      });

      test('does not notify when the search query is unchanged', () {
        provider.setSearchQuery('test');
        var notifications = 0;
        provider.addListener(() => notifications++);
        provider.setSearchQuery('test');
        expect(notifications, 0);
      });
    });

    group('filterBooks', () {
      test('combines text and structured categories with AND logic', () {
        final books = createTestBooks();
        final dataStore = createTestDataStore(books: books);
        provider.setSearchQuery('tolkien');
        provider.setStatusFilters({LibraryReadingStatus.inProgress});
        provider.setFavoriteFilter(FavoriteFilter.favorites);
        final filtered = provider.filterBooks(books, dataStore: dataStore);
        expect(filtered.map((book) => book.id), ['book-1']);
      });

      test('uses OR logic within the reading-status category', () {
        final books = createTestBooks();
        final dataStore = createTestDataStore(books: books);
        provider.setStatusFilters({LibraryReadingStatus.inProgress, LibraryReadingStatus.completed});
        final filtered = provider.filterBooks(books, dataStore: dataStore);
        expect(filtered.map((book) => book.id), ['book-1', 'book-2', 'book-5']);
      });

      test('can preview a draft without replacing applied filters', () {
        final books = createTestBooks();
        final dataStore = createTestDataStore(books: books);
        provider.setStatusFilters({LibraryReadingStatus.unread});
        final draft = LibraryFilters(favoriteFilter: FavoriteFilter.favorites);
        final preview = provider.filterBooks(books, dataStore: dataStore, filters: draft);
        expect(preview.map((book) => book.id), ['book-1', 'book-4']);
        expect(provider.selectedStatuses, {LibraryReadingStatus.unread});
      });
    });
  });
}
