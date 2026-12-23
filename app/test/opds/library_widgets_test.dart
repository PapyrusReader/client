import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/opds/opds_downloads.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_library.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:papyrus/widgets/opds/opds_feed_view.dart';
import 'package:papyrus/widgets/opds/opds_publication_details.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final catalog = OpdsCatalog(id: 'c', name: 'Catalog', uri: Uri.parse('https://books.test/feed'));

  final epub = OpdsLink(
    uri: Uri.parse('https://books.test/book.epub'),
    type: 'application/epub+zip',
    title: 'EPUB (no images, older E-readers)',
    rels: ['download'],
  );

  final pdf = OpdsLink(uri: Uri.parse('https://books.test/book.pdf'), type: 'application/pdf', rels: ['download']);
  final publication = OpdsPublication(id: 'one', title: 'A book', links: [epub, pdf]);
  final book = Book(id: 'local', title: 'A book', author: 'Author', addedAt: DateTime(2026));
  late DataStore store;
  late OpdsLibrary library;
  late OpdsDownloads downloads;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    store = DataStore();
    await store.waitUntilLoaded();
    await store.addBookAndWait(book);
    library = OpdsLibrary(prefs, dataStore: store)..setScope('guest');
    await library.record(library.capture(catalog, publication, epub)!, book.id);
    library.dispose();
    library = OpdsLibrary(prefs, dataStore: store)..setScope('guest');
    downloads = OpdsDownloads(library: library, captureImport: () => throw StateError('Must not import'));
  });

  tearDown(() {
    downloads.dispose();
    library.dispose();
    store.dispose();
  });

  for (final (width, scale) in [(360.0, 1.0), (424.0, 1.0), (360.0, 2.0)]) {
    testWidgets('restored ownership opens local book and updates details/options after deletion at $width / $scale', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final router = GoRouter(
        initialLocation: '/catalog',
        routes: [
          GoRoute(
            path: '/catalog',
            builder: (_, _) => Scaffold(
              body: OpdsPublicationDetails(
                catalog: catalog,
                publication: publication,
                httpClient: OpdsHttpClient(),
                downloads: downloads,
                onDownload: (_) => throw StateError('Already imported'),
                onNavigate: (_) {},
              ),
            ),
          ),
          GoRoute(
            name: 'BOOK_READER',
            path: '/library/read/:bookId',
            builder: (_, state) => Scaffold(body: Text('Local ${state.pathParameters['bookId']}')),
          ),
        ],
      );

      addTearDown(router.dispose);

      await tester.pumpWidget(
        MaterialApp.router(
          theme: AppTheme.eink,
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(find.text('In library'), findsNothing);
      expect(find.text('Open book'), findsOneWidget);
      expect(find.text('Add to library'), findsNothing);
      await tester.tap(find.byTooltip('Choose format'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      final owned = find.widgetWithText(MenuItemButton, 'EPUB');
      expect(find.descendant(of: owned, matching: find.textContaining('Open book')), findsNothing);
      expect(find.descendant(of: owned, matching: find.byIcon(Icons.menu_book_outlined)), findsOneWidget);
      expect(find.descendant(of: owned, matching: find.textContaining(epub.title!)), findsOneWidget);
      expect(find.widgetWithText(MenuItemButton, 'PDF'), findsOneWidget);
      await tester.tap(owned);
      await tester.pumpAndSettle();
      expect(find.text('Local local'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open book'));
      await tester.pumpAndSettle();
      expect(find.text('Local local'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      // A completed job must not override a later deletion from the real library.
      await downloads.start(catalog, publication, epub);
      await tester.tap(find.byTooltip('Choose format'));
      await tester.pumpAndSettle();
      final openFormat = tester.widget<MenuItemButton>(owned).onPressed!;
      final openPrimary = tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Open book')).onPressed!;
      await store.deleteBookAndWait(book.id);
      openFormat();
      openPrimary();
      await tester.pumpAndSettle();
      expect(find.text('Local local'), findsNothing);
      expect(find.text('In library'), findsNothing);
      expect(find.text('Add to library'), findsOneWidget);
      expect(find.byType(MenuItemButton), findsNWidgets(2));
      expect(find.descendant(of: owned, matching: find.byIcon(Icons.add)), findsOneWidget);
      expect(find.text('Open book'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final grid in [true, false]) {
    testWidgets(grid ? 'grid omits ownership labels' : 'list distinguishes owned and other editions', (tester) async {
      final feed = OpdsFeed(
        uri: catalog.uri,
        title: 'Books',
        publications: [
          publication,
          OpdsPublication(id: 'another-edition', title: 'A book', links: [epub]),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.eink,
          home: Scaffold(
            body: AnimatedBuilder(
              animation: downloads,
              builder: (_, _) => OpdsFeedView(
                catalog: catalog,
                feed: feed,
                httpClient: OpdsHttpClient(),
                onNavigate: (_, _) {},
                onOpenPublication: (_) {},
                isGridView: grid,
                onPage: (_, _) {},
                libraryBookId: (entry) => downloads.libraryBookId(catalog, entry),
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(find.textContaining('In library'), grid ? findsNothing : findsOneWidget);
      store.replaceBooksFromSync([]);
      await tester.pumpAndSettle();
      expect(find.textContaining('In library'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
