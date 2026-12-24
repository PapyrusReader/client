import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/library_view_store.dart';
import 'package:papyrus/models/library_filters.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/providers/enums/library_sort_option.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/providers/shelves_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  LibraryProvider openLibrary(String scope) {
    final library = LibraryProvider(viewStore: LibraryViewStore(prefs))..setViewScope(scope);
    addTearDown(library.dispose);
    return library;
  }

  test('auto-saves filters and display changes to the selected view while keeping search temporary', () async {
    final library = openLibrary('local--guest');
    final dates = LibraryDateRange(DateTime(2023, 5, 1), DateTime(2024, 12, 31));

    final filters = LibraryFilters(
      authors: {'one', 'two'},
      languages: {'lt'},
      formats: {'epub'},
      topicIds: {'topic'},
      shelfIds: {'shelf'},
      folderIds: {'folder'},
      publishers: {'publisher'},
      seriesNames: {'series'},
      statuses: {LibraryReadingStatus.paused},
      favoriteFilter: FavoriteFilter.favorites,
      progressRange: const LibraryProgressRange(.1, .9),
      ratings: {3, 4},
      includeUnrated: true,
      publicationDateRange: dates,
      dateAddedRange: dates,
      lastReadDateRange: dates,
    );

    library.setSortOption(LibrarySortOption.ratingDesc);
    library.setViewMode(LibraryViewMode.list);
    library.gridDensity.width = 220;
    library.setSearchQuery('local search');
    library.applyFilters(filters);
    await library.saveView('Paused');
    await prefs.reload();

    final restored = openLibrary('local--guest');
    expect(restored.activeViewName, 'Paused');
    expect(restored.filters, filters);
    expect(restored.sortOption, LibrarySortOption.ratingDesc);
    expect(restored.viewMode, LibraryViewMode.list);
    expect(restored.gridDensity.width, 220);
    expect(restored.searchQuery, isEmpty);

    restored.setSearchQuery('keep me');
    restored.setLanguageFilters({'en'});
    restored.setSortOption(LibrarySortOption.titleAZ);
    restored.setViewMode(LibraryViewMode.grid);
    restored.gridDensity.width = 180;
    restored.gridDensity.width = 200;
    expect(restored.activeViewName, 'Paused');
    final custom = restored.filters;
    await restored.selectView('Paused');
    expect(restored.searchQuery, 'keep me');
    await prefs.reload();

    final reopened = openLibrary('local--guest');
    expect(reopened.activeViewName, 'Paused');
    expect(reopened.filters, custom);
    expect(reopened.sortOption, LibrarySortOption.titleAZ);
    expect(reopened.viewMode, LibraryViewMode.grid);
    expect(reopened.gridDensity.width, 200);
    expect(reopened.searchQuery, isEmpty);
  });

  test('clearing saved views restores the original grid and cover size across a restart', () async {
    final library = openLibrary('guest');
    library.gridDensity.width = 100;
    await library.saveView('Small covers');
    library.resetQuickFilters();
    library.setViewMode(LibraryViewMode.list);
    library.setFormatFilters({'pdf'});
    await library.saveView('PDFs');
    library.resetQuickFilters();
    library.setViewMode(LibraryViewMode.grid);
    library.gridDensity.width = 220;
    await library.selectView('Small covers');
    expect(library.gridDensity.width, 100);
    expect(library.viewMode, LibraryViewMode.grid);
    expect(library.filters.isEmpty, isTrue);
    await library.selectView('PDFs');
    await prefs.reload();

    final restored = openLibrary('guest');
    expect(restored.viewMode, LibraryViewMode.list);
    expect(restored.selectedFormats, {'pdf'});
    restored.resetQuickFilters();
    expect(restored.viewMode, LibraryViewMode.grid);
    expect(restored.gridDensity.width, 220);
    expect(restored.canResetQuickFilters, isFalse);
    await restored.selectView('PDFs');
    expect(restored.viewMode, LibraryViewMode.list);
    expect(restored.gridDensity.width, 100);
  });

  test('Clear all restores List and retains the edited grid in the saved view', () async {
    final library = openLibrary('guest');
    await library.saveView('Grid');
    library.resetQuickFilters();
    library.setViewMode(LibraryViewMode.list);
    await library.selectView('Grid');
    expect(library.viewMode, LibraryViewMode.grid);
    library.resetQuickFilters();
    expect(library.viewMode, LibraryViewMode.list);

    await library.selectView('Grid');
    library.gridDensity.width = 240;
    library.setFormatFilters({'epub'});
    library.resetQuickFilters();
    expect(library.viewMode, LibraryViewMode.list);
    expect(library.gridDensity.width, 160);
    await library.selectView('Grid');
    expect(library.viewMode, LibraryViewMode.grid);
    expect(library.gridDensity.width, 240);
    expect(library.selectedFormats, {'epub'});
  });

  test('shelf views survive restart and are cleared only with their shelf or profile', () async {
    final views = LibraryViewStore(prefs);
    final store = createTestDataStore();
    final shelves = ShelvesProvider(viewStore: views)
      ..setViewScope('alice')
      ..attach(store);
    final first = LibraryProvider(viewStore: views.forShelf('shelf-1'))..setViewScope('alice');
    final second = LibraryProvider(viewStore: views.forShelf('shelf-2'))..setViewScope('alice');
    addTearDown(store.dispose);
    addTearDown(shelves.dispose);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await shelves.saveView('Reading');
    shelves.setTypeFilter(ShelfTypeFilter.smart);
    shelves.setShelfSortOption(ShelfSortOption.dateModified, ascending: false);
    await first.saveView('Reading');
    first.setFormatFilters({'pdf'});
    await second.saveView('Reading');
    second.setViewScope('bob');
    await second.saveView('Reading');
    await prefs.reload();

    final reopened = LibraryViewStore(prefs);
    final saved = reopened.shelves.read('alice').saved['Reading']!;
    expect((saved.type, saved.sort, saved.ascending), (ShelfTypeFilter.smart, ShelfSortOption.dateModified, false));
    expect(reopened.forShelf('shelf-1').read('alice').saved['Reading']!.filters.formats, {'pdf'});
    await shelves.deleteShelf('shelf-1');
    expect(reopened.forShelf('shelf-1').read('alice').saved, isEmpty);
    expect(reopened.forShelf('shelf-2').read('alice').activeName, 'Reading');
    expect(reopened.shelves.read('alice').activeName, 'Reading');
    await views.clear('alice');
    expect(reopened.shelves.read('alice').saved, isEmpty);
    expect(reopened.forShelf('shelf-2').read('alice').saved, isEmpty);
    expect(reopened.forShelf('shelf-2').read('bob').activeName, 'Reading');
  });

  test('rapid profile changes isolate guest, accounts, servers and pending writes', () async {
    final library = openLibrary('serverA--alice');
    library.setAuthorFilters({'alice'});
    final save = library.saveView('Mine');
    library.setViewScope('serverB--alice');
    expect(library.savedViewNames, isEmpty);
    expect(library.filters.isEmpty, isTrue);
    library.setViewScope('serverA--bob');
    library.setSortOption(LibrarySortOption.titleZA);
    library.setViewScope('local--guest');
    library.gridDensity.width = 80;
    library.setViewScope('serverA--alice');
    expect(library.activeViewName, 'Mine');
    await save;
    await Future<void>.delayed(Duration.zero);
    await prefs.reload();
    expect(openLibrary('serverB--alice').savedViewNames, isEmpty);
    expect(openLibrary('serverA--bob').sortOption, LibrarySortOption.titleZA);
    expect(openLibrary('local--guest').gridDensity.width, 80);
    expect(openLibrary('serverA--alice').selectedAuthors, {'alice'});
  });

  test('independent tabs preserve named views across auto-save, rename and deletion', () async {
    final first = openLibrary('guest');
    final second = openLibrary('guest');

    first.setFormatFilters({'pdf'});
    await first.saveView('PDFs');
    second.setViewMode(LibraryViewMode.list);
    await Future<void>.delayed(Duration.zero);
    expect(openLibrary('guest').savedViewNames, contains('PDFs'));

    await second.saveView('List');
    final stale = openLibrary('guest');
    await first.renameView('PDFs', 'Documents');
    await second.deleteView('List');
    await stale.selectView('PDFs');
    await prefs.reload();

    final restored = openLibrary('guest');
    expect(restored.savedViewNames, ['Documents']);
    expect(restored.activeViewName, isNull);
    await restored.selectView('Documents');
    expect(restored.selectedFormats, {'pdf'});
  });

  test('stale tabs cannot replace another named view on create, rename or update', () async {
    final first = openLibrary('guest');
    final second = openLibrary('guest');
    await second.saveView('Other');
    final third = openLibrary('guest');
    first.setFormatFilters({'pdf'});
    await first.saveView('Reading');
    await expectLater(second.saveView('reading'), throwsStateError);
    await expectLater(third.renameView('Other', 'READING'), throwsStateError);
    final stale = openLibrary('guest');
    first.setFormatFilters({'epub'});
    await first.selectView('Reading');
    await expectLater(stale.deleteView('Reading'), throwsStateError);
    final restored = openLibrary('guest');
    expect(restored.savedViewNames, unorderedEquals(['Reading', 'Other']));
    await restored.selectView('Reading');
    expect(restored.selectedFormats, {'epub'});
  });

  test('older saved views survive edits and are cleared only for their own library', () async {
    final store = LibraryViewStore(prefs);
    final library = openLibrary('source');
    library.setFormatFilters({'epub'});
    await library.saveView('Original');
    final snapshot = store.read('source').current!.toJson();
    await prefs.setString(
      'papyrus.books.views.v1.guest',
      jsonEncode({
        'current': snapshot,
        'activeName': 'Original',
        'saved': {'Original': snapshot},
      }),
    );

    final guest = openLibrary('guest');
    expect(guest.activeViewName, 'Original');
    guest.setViewMode(LibraryViewMode.list);
    await guest.renameView('Original', 'EPUBs');
    final reopened = openLibrary('guest');
    expect(reopened.savedViewNames, ['EPUBs']);
    expect(reopened.viewMode, LibraryViewMode.list);
    reopened.resetQuickFilters();
    expect(reopened.viewMode, LibraryViewMode.grid);
    await reopened.deleteView('EPUBs');
    expect(openLibrary('guest').savedViewNames, isEmpty);
    await reopened.saveView('Original');
    await reopened.renameView('Original', 'ORIGINAL');
    expect(openLibrary('guest').activeViewName, 'ORIGINAL');
    await store.clear('guest');
    expect(store.read('guest').current, isNull);
    expect(store.read('guest').saved, isEmpty);
    expect(openLibrary('source').activeViewName, 'Original');
  });

  test('update, rename, clear and delete preserve the intended views on restart', () async {
    final library = openLibrary('local--guest');
    await library.saveView('My books');
    library.setFormatFilters({'pdf'});
    await library.renameView('My books', 'PDFs');
    expect(library.nameAvailable(' pdfs '), isFalse);
    library.resetQuickFilters();
    expect(library.activeViewName, isNull);
    await library.selectView('PDFs');
    expect(library.selectedFormats, {'pdf'});
    await library.deleteView('PDFs');
    final restored = openLibrary('local--guest');
    expect(restored.savedViewNames, isEmpty);
    expect(restored.activeViewName, isNull);
    expect(restored.selectedFormats, {'pdf'});
  });
}
