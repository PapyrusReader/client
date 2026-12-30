@TestOn('browser')
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/models/book_shelf_relation.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/pages/library_page.dart';
import 'package:papyrus/pages/shelf_contents_page.dart';
import 'package:papyrus/pages/shelves_page.dart';
import 'package:papyrus/widgets/opds/opds_feed_view.dart';
import 'package:papyrus/widgets/opds/opds_publication_tile.dart';
import 'package:papyrus/widgets/shared/collection_scroll_view.dart';
import 'package:papyrus/widgets/shelves/shelf_card.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/library/book_card.dart';
import 'package:papyrus/widgets/library/book_list_item.dart';

import '../helpers/test_helpers.dart';

void main() {
  testWidgets('shelves, shelf contents and catalog feeds share incremental scrolling', _checkCollections);

  for (final mode in LibraryViewMode.values) {
    testWidgets(
      '$mode applies a new snapshot mid-scroll without blocking book actions',
      (tester) => _checkSyncWhileScrolling(tester, mode),
    );
    testWidgets(
      '$mode spreads batched trackpad input over frames without adding inertia',
      (tester) => _checkTrackpad(tester, mode),
    );
  }
}

Future<void> _checkCollections(WidgetTester tester) async {
  const size = Size(1280, 800);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final books = List.generate(2000, (index) => buildTestBook(id: 'book-$index'));
  final shelves = List.generate(2000, (index) => buildTestShelf(id: 'shelf-$index'));
  final store = createTestDataStore(books: books, shelves: shelves);
  final added = DateTime.utc(2025);

  store.loadData(
    bookShelfRelations: [
      for (final book in books) BookShelfRelation(bookId: book.id, shelfId: shelves.first.id, addedAt: added),
    ],
  );

  final controller = CollectionScrollController();
  final catalog = OpdsCatalog(id: 'source', name: 'Books', uri: Uri.parse('https://books.test/feed'));

  final feed = OpdsFeed(
    uri: catalog.uri,
    title: 'Books',
    publications: [for (final book in books) OpdsPublication(id: book.id, title: book.title)],
  );

  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    store.dispose();
  });

  Future<void> check(Widget page, Type type) async {
    await tester.pumpWidget(createTestPage(screenSize: size, page: page, dataStore: store));
    await tester.pumpAndSettle();
    final cards = find.byType(type, skipOffstage: false);
    final scroll = Scrollable.of(tester.element(cards.first));
    final before = tester.widgetList(cards).toSet();
    expect(before.length, lessThan(80));

    await tester.sendEventToBinding(
      PointerScrollEvent(
        kind: PointerDeviceKind.trackpad,
        position: tester.getCenter(find.byWidget(scroll.widget)),
        scrollDelta: const Offset(0, 80),
      ),
    );

    await tester.pump(const Duration(milliseconds: 16));
    expect(scroll.position.pixels, 40, reason: '$type');
    expect(tester.widgetList(cards).toSet().difference(before).length, lessThanOrEqualTo(2));
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, 80);
  }

  await check(const ShelvesPage(), ShelfCard);
  await check(ShelfContentsPage(shelfId: shelves.first.id), BookCard);

  for (final grid in [true, false]) {
    await check(
      Scaffold(
        body: OpdsFeedView(
          scrollController: controller,
          catalog: catalog,
          feed: feed,
          httpClient: OpdsHttpClient(),
          onNavigate: (_, _) {},
          onOpenPublication: (_) {},
          isGridView: grid,
          onPage: (_, _) {},
        ),
      ),
      OpdsPublicationTile,
    );

    expect(controller.offset, 80);
    controller.jumpTo(0);
  }
}

Future<void> _checkSyncWhileScrolling(WidgetTester tester, LibraryViewMode mode) async {
  final library = LibraryProvider()..setViewMode(mode);
  final books = List.generate(200, (index) => buildTestBook(id: 'book-$index'));
  final store = createTestDataStore(books: books);

  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    library.dispose();
    store.dispose();
  });

  await tester.pumpWidget(
    createTestPage(page: const LibraryPage(), libraryProvider: library, dataStore: store),
  );

  await tester.pumpAndSettle();
  final items = find.byType(mode == LibraryViewMode.grid ? BookCard : BookListItem);
  final scroll = Scrollable.of(tester.element(items.first));
  final center = tester.getCenter(find.byWidget(scroll.widget));

  Future<void> scrollBy(double dy) => tester.sendEventToBinding(
    PointerScrollEvent(kind: PointerDeviceKind.trackpad, position: center, scrollDelta: Offset(0, dy)),
  );

  const frame = Duration(milliseconds: 16);
  await scrollBy(120);
  await tester.pump(frame);
  expect(scroll.position.pixels, 60);
  store.replaceBooksFromSync([for (final book in books) book.copyWith(title: 'Updated remotely')]);
  await tester.pump(frame);
  expect(scroll.position.pixels, 120);
  expect(scroll.position.isScrollingNotifier.value, isTrue);
  expect(find.text('Updated remotely').hitTestable(), findsWidgets);
  expect(find.text('Test Book'), findsNothing);

  // A bulk delete may move the end of the library above the pending target.
  await scrollBy(240);
  store.replaceBooksFromSync([books.first]);
  await tester.pumpAndSettle();
  expect(scroll.position.pixels, 0);
  expect(scroll.position.isScrollingNotifier.value, isFalse);
  expect(items, findsOneWidget);
}

Future<void> _checkTrackpad(WidgetTester tester, LibraryViewMode mode) async {
  final library = LibraryProvider()..setViewMode(mode);
  final books = List.generate(2000, (index) => buildTestBook(id: 'book-$index'));
  addTearDown(library.dispose);
  const size = Size(1280, 800);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final store = createTestDataStore(books: books);

  Widget page({bool reduceMotion = false}) {
    return createTestPage(
      screenSize: size,
      page: AppMotionScope(reduceAnimations: reduceMotion, child: const LibraryPage()),
      libraryProvider: library,
      dataStore: store,
    );
  }

  await tester.pumpWidget(page());
  await tester.pumpAndSettle();
  final items = find.byType(mode == LibraryViewMode.grid ? BookCard : BookListItem, skipOffstage: false);
  final scroll = Scrollable.of(tester.element(items.first));
  final position = scroll.position;
  final center = tester.getCenter(find.byWidget(scroll.widget));

  Future<void> signal(double delta, {PointerDeviceKind kind = PointerDeviceKind.trackpad}) async {
    await tester.sendEventToBinding(
      PointerScrollEvent(kind: kind, position: center, scrollDelta: Offset(0, delta)),
    );
  }

  const frame = Duration(milliseconds: 16);
  await _checkBatchedInput(tester, items, position, signal);
  await tester.pumpAndSettle();
  expect(position.pixels, 640);
  await signal(-30);
  await tester.pump(frame);
  await signal(10);
  await tester.pumpAndSettle();
  expect(position.pixels, 620);
  await signal(-1000);
  await tester.pumpAndSettle();
  expect(position.pixels, 0);

  final end = position.maxScrollExtent;
  position.jumpTo(end - 50);
  await tester.pumpAndSettle();
  await signal(200);
  await tester.pumpAndSettle();
  expect(position.pixels, end);
  expect(position.maxScrollExtent, end);
  await signal(-100);
  await tester.pumpAndSettle();
  expect(position.pixels, end - 100);
  position.jumpTo(0);
  await tester.pumpAndSettle();

  await signal(120, kind: PointerDeviceKind.mouse);
  expect(position.pixels, 120);
  await tester.pumpWidget(page(reduceMotion: true));
  await tester.pumpAndSettle();
  await signal(80);
  expect(position.pixels, 200);
}

Future<void> _checkBatchedInput(
  WidgetTester tester,
  Finder items,
  ScrollPosition position,
  Future<void> Function(double) signal,
) async {
  var previous = tester.widgetList(items).toSet();

  for (var i = 0; i < 16; i++) {
    if (i.isEven) {
      await signal(40);
      await signal(40);
    }

    await tester.pump(const Duration(milliseconds: 16));
    expect(position.pixels, 40.0 * (i + 1));
    final current = tester.widgetList(items).toSet();
    expect(current.difference(previous).length, lessThanOrEqualTo(2));
    previous = current;
  }
}
