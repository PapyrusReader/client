import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/library_view_store.dart';
import 'package:papyrus/models/book_shelf_relation.dart';
import 'package:papyrus/pages/library_page.dart';
import 'package:papyrus/pages/shelf_contents_page.dart';
import 'package:papyrus/pages/shelves_page.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/providers/shelves_provider.dart';
import 'package:papyrus/widgets/library/book_list_item.dart';
import 'package:papyrus/widgets/shelves/shelves_filter_chips.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_helpers.dart';

void main() {
  testWidgets('Shelves restores its filters, sort and layout separately from Books', _restoreShelvesView);
  testWidgets(
    'a shelf omits the Shelf filter and ignores shelf restrictions from older views',
    _ignoreLegacyShelfFilter,
  );
  testWidgets('shelf book views follow the shelf ID and stay out of the add-books picker', _isolateShelfBookViews);
}

class _ShelfLibrary {
  _ShelfLibrary(this.views);

  final LibraryViewStore views;
  late final books = LibraryProvider(viewStore: views)..setViewScope('alice');
  final store = createTestDataStore();

  static Future<_ShelfLibrary> prepare() async {
    SharedPreferences.setMockInitialValues({});
    final library = _ShelfLibrary(LibraryViewStore(await SharedPreferences.getInstance()));
    addTearDown(library.books.dispose);
    addTearDown(library.store.dispose);
    return library;
  }

  Future<void> open(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(createTestPage(page: page, dataStore: store, libraryProvider: books));
    await tester.pumpAndSettle();
  }
}

Future<void> _createView(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Switch view'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Create new'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextFormField), 'Reading');
  await tester.tap(find.widgetWithText(FilledButton, 'Create'));
  await tester.pumpAndSettle();
}

Future<void> _restoreShelvesView(WidgetTester tester) async {
  ShelvesProvider shelves() => tester.element(find.byType(ShelvesFilterChips)).read<ShelvesProvider>();

  final library = await _ShelfLibrary.prepare();
  await library.books.saveView('Reading');
  await library.open(tester, const ShelvesPage());
  await _createView(tester);
  shelves()
    ..setContentsFilter(ShelfContentsFilter.empty)
    ..setTypeFilter(ShelfTypeFilter.regular)
    ..setShelfSortOption(ShelfSortOption.bookCount, ascending: false)
    ..setSearchQuery('fiction');
  shelves().gridDensity.width = 220;
  shelves().setViewMode(LibraryViewMode.list);
  await tester.pumpAndSettle();
  expect(find.text('Reading'), findsOneWidget);
  expect(library.books.viewMode, LibraryViewMode.grid);
  library.books.setViewScope('bob');
  await tester.pumpAndSettle();
  expect(shelves().savedViewNames, isEmpty);
  expect(shelves().hasActiveShelfControls, isFalse);
  library.books.setViewScope('alice');
  await tester.pumpAndSettle();
  expect(shelves().activeViewName, 'Reading');
  expect(shelves().contentsFilter, ShelfContentsFilter.empty);
  expect(shelves().typeFilter, ShelfTypeFilter.regular);
  expect(shelves().shelfSortOption, ShelfSortOption.bookCount);
  expect(shelves().shelfSortAscending, isFalse);
  expect(shelves().isListView, isTrue);
  expect(shelves().gridDensity.width, 220);
  expect(shelves().searchQuery, isEmpty);
  await tester.tap(find.text('Clear all'));
  await tester.pumpAndSettle();
  expect(shelves().hasActiveShelfControls, isFalse);
  expect(shelves().viewMode, LibraryViewMode.grid);
  expect(library.books.activeViewName, 'Reading');
  await shelves().renameView('Reading', 'Empty shelves');
  await shelves().selectView('Empty shelves');
  expect(shelves().contentsFilter, ShelfContentsFilter.empty);
  await shelves().deleteView('Empty shelves');
  expect(shelves().savedViewNames, isEmpty);
  expect(library.books.savedViewNames, ['Reading']);
}

Future<void> _ignoreLegacyShelfFilter(WidgetTester tester) async {
  final library = await _ShelfLibrary.prepare();
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1800, 900);
  addTearDown(tester.view.reset);
  await library.store.addBookToShelf('book-1', 'shelf-1');
  final previous = LibraryProvider(viewStore: library.views.forShelf('shelf-1'))
    ..setViewScope('alice')
    ..setShelfFilters({'shelf-2'});
  addTearDown(previous.dispose);
  await previous.saveView('Reading');

  await library.open(tester, const ShelfContentsPage(shelfId: 'shelf-1'));
  expect(find.text('Reading'), findsOneWidget);
  expect(find.text('Topic'), findsOneWidget);
  expect(find.text('Shelf'), findsNothing);
  await tester.tap(find.byTooltip('Advanced filters'));
  await tester.pumpAndSettle();
  expect(find.text('Formats'), findsOneWidget);
  expect(find.text('Shelves'), findsNothing);
}

Future<void> _isolateShelfBookViews(WidgetTester tester) async {
  LibraryProvider shelf() => tester.element(find.byType(LibraryPage)).read<LibraryProvider>();
  const first = ShelfContentsPage(shelfId: 'shelf-1');

  final library = await _ShelfLibrary.prepare();

  library.store.loadData(
    bookShelfRelations: [
      for (final id in ['book-1', 'book-2']) BookShelfRelation(bookId: id, shelfId: 'shelf-1', addedAt: DateTime(2026)),
    ],
  );

  await library.open(tester, first);
  await _createView(tester);
  shelf()
    ..setFormatFilters({'pdf'})
    ..setViewMode(LibraryViewMode.list);
  await tester.pumpAndSettle();
  expect(find.byType(BookListItem), findsOneWidget);
  expect(find.text('Dune'), findsOneWidget);
  expect(library.books.viewMode, LibraryViewMode.grid);
  expect(library.books.savedViewNames, isEmpty);
  await library.open(tester, const ShelfContentsPage(shelfId: 'shelf-2'));
  expect(shelf().savedViewNames, isEmpty);
  await _createView(tester);
  shelf().setFormatFilters({'epub'});
  await library.open(tester, const ShelfContentsPage(shelfId: 'shelf-1', selectBooks: true));
  expect(find.byTooltip('Switch view'), findsNothing);
  expect(shelf().filters.isEmpty, isTrue);
  await library.open(tester, first);
  expect(shelf().activeViewName, 'Reading');
  expect(shelf().selectedFormats, {'pdf'});
  expect(find.byType(BookListItem), findsOneWidget);
  library.books.setViewScope('bob');
  await tester.pumpAndSettle();
  expect(shelf().savedViewNames, isEmpty);
  expect(shelf().filters.isEmpty, isTrue);
  expect(library.views.forShelf('shelf-2').read('alice').saved['Reading']!.filters.formats, {'epub'});
}
