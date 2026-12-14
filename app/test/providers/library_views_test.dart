import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/library_view_store.dart';
import 'package:papyrus/models/library_filters.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/providers/enums/library_sort_option.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  test('restores every facet and display control, independently of search and later edits', () async {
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
    final custom = restored.filters;
    expect(restored.activeViewName, isNull);
    await Future<void>.delayed(Duration.zero);
    await prefs.reload();
    final reopened = openLibrary('local--guest');
    expect(reopened.filters, custom);
    expect(reopened.activeViewName, isNull);
    await restored.selectView('Paused');
    expect(restored.filters, filters);
    expect(restored.searchQuery, 'keep me');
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
    await first.updateView('Reading');
    await expectLater(stale.deleteView('Reading'), throwsStateError);
    final restored = openLibrary('guest');
    expect(restored.savedViewNames, unorderedEquals(['Reading', 'Other']));
    await restored.selectView('Reading');
    expect(restored.selectedFormats, {'epub'});
  });

  test('browser serializes simultaneous creates with the same name', () async {
    final first = openLibrary('guest')..setFormatFilters({'pdf'});
    final second = openLibrary('guest')..setFormatFilters({'epub'});

    Future<bool> create(LibraryProvider library, String name) async {
      try {
        await library.saveView(name);
        return true;
      } catch (_) {
        return false;
      }
    }

    final results = await Future.wait([create(first, 'Reading'), create(second, 'reading')]);
    expect(results, unorderedEquals([true, false]));
    final restored = openLibrary('guest');
    expect(restored.savedViewNames, hasLength(1));
    expect(restored.selectedFormats, results.first ? {'pdf'} : {'epub'});
  }, testOn: 'browser');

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
    await guest.renameView('Original', 'EPUBs');
    expect(openLibrary('guest').savedViewNames, ['EPUBs']);
    await guest.deleteView('EPUBs');
    expect(openLibrary('guest').savedViewNames, isEmpty);
    await guest.saveView('Original');
    await guest.renameView('Original', 'ORIGINAL');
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
    await library.updateView('My books');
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
