import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/opds/opds_catalog_store.dart';
import 'package:papyrus/opds/opds_catalogs.dart';
import 'package:papyrus/opds/opds_downloads.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/opds/opds_resource_cache.dart';
import 'package:papyrus/pages/catalogs_page.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:papyrus/widgets/library/collection_filter_row.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/opds/catalog_source_tile.dart';
import 'package:papyrus/widgets/opds/opds_publication_tile.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalog_store_test.dart' show MemorySecrets;
import 'relay_fixture_client.dart';

import 'catalog_page_harness.dart';

void main() {
  final defaultCount = BuiltInCatalog.defaults.length;

  testWidgets('back arrows retrace catalog, editions, and publication pages without skipping', (tester) async {
    final harness = await CatalogPageHarness.mount(
      tester,
      (uri) => uri.path == '/editions'
          ? feedResponse('Available editions', publications: [catalogBook()])
          : feedResponse(
              'Gutenberg books',
              navigation: [
                {'title': 'Choose an edition', 'href': '/editions'},
              ],
            ),
      initialLocation: '/library/catalogs',
    );

    await tester.tap(find.text('My catalog'));
    await settleNetwork(tester);
    await tester.tap(find.text('Choose an edition'));
    await settleNetwork(tester);
    expect(find.text('Available editions'), findsOneWidget);
    await tester.tap(find.text('A book'));
    await settleNetwork(tester);
    expect(find.text('Information'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await settleNetwork(tester);
    expect(find.text('Available editions'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await settleNetwork(tester);
    expect(find.text('Gutenberg books'), findsOneWidget);
    expect(find.byTooltip('Catalog options'), findsNothing);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await settleNetwork(tester);
    expect(harness.router.routeInformationProvider.value.uri.path, '/library/catalogs');
    expect(find.byTooltip('Catalog options'), findsNWidgets(defaultCount + 1));
  });

  testWidgets('catalog mode and columns are independent of Books on a phone', (tester) async {
    final harness = await CatalogPageHarness.mount(tester, (_) => feedResponse('Books', publications: [catalogBook()]));
    var downloadResets = 0;
    harness.catalogs.addListener(() => downloadResets++);
    tester.view.physicalSize = const Size(375, 760);
    final books = tester.element(find.byType(CatalogsPage)).read<LibraryProvider>();
    books.setViewMode(LibraryViewMode.list);
    books.gridDensity.width = CollectionGridSize.minimum;
    await tester.pumpAndSettle();

    int columns() {
      final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      return (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount).crossAxisCount;
    }

    await chooseView(tester, 'Grid');
    expect(columns(), 2);
    expect(find.text('EPUB'), findsOneWidget);
    expect(books.viewMode, LibraryViewMode.list);
    books.gridDensity.width = CollectionGridSize.maximum;
    await tester.pumpAndSettle();
    expect(columns(), 2);

    await tester.tap(find.byTooltip('Change view mode'));
    await tester.pumpAndSettle();
    final slider = find.byType(Slider);
    await tester.drag(slider, Offset(tester.getRect(slider).width / 2 - 8, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(columns(), 4);
    expect(find.text('EPUB'), findsOneWidget);
    expect(books.gridDensity.width, CollectionGridSize.maximum);
    final saved = PreferencesProvider(await SharedPreferences.getInstance());
    addTearDown(saved.dispose);
    expect(saved.gridItemWidth(CollectionGridSection.catalogs), harness.catalogs.gridDensity.width);

    books.setViewMode(LibraryViewMode.grid);
    await chooseView(tester, 'List');
    expect(find.byType(SliverGrid), findsNothing);
    expect(books.viewMode, LibraryViewMode.grid);
    await tester.tap(find.text('Clear all'));
    await tester.pumpAndSettle();
    expect(columns(), 4);
    expect(find.text('Clear all'), findsNothing);
    expect(harness.requests, hasLength(1));
    expect(downloadResets, 0);
  });

  testWidgets('subsection back restores scroll and explicit grid mode without reloading the parent', (tester) async {
    final harness = await CatalogPageHarness.mount(
      tester,
      (uri) => uri.path == '/editions'
          ? feedResponse('Available editions', publications: [catalogBook()])
          : feedResponse(
              'Gutenberg books',
              publications: [catalogBook()],
              navigation: List.generate(30, (index) => {'title': 'Edition group $index', 'href': '/editions'}),
            ),
    );

    expect(find.byType(SliverGrid), findsNothing);
    await chooseView(tester, 'Grid');
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -450));
    await tester.pumpAndSettle();
    final group = find.text('Edition group 10');
    await tester.ensureVisible(group);
    await tester.pumpAndSettle();
    final scroll = tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    final offset = scroll.offset;
    expect(offset, greaterThan(0));
    await tester.tap(group);
    await settleNetwork(tester);
    expect(find.text('Available editions'), findsOneWidget);
    expect(find.widgetWithText(CollectionFilterChip, 'Grid'), findsOneWidget);
    final requests = harness.requests.length;
    // System Back uses the same route stack as the header arrow.
    await tester.binding.handlePopRoute();
    await settleNetwork(tester);
    expect(find.text('Gutenberg books'), findsOneWidget);
    expect(find.widgetWithText(CollectionFilterChip, 'Grid'), findsOneWidget);
    expect(scroll.offset, offset);
    expect(harness.requests.length, requests);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a shared subsection falls back to its catalog before all catalogs', (tester) async {
    final harness = await CatalogPageHarness.mount(
      tester,
      (uri) => feedResponse(uri.path == '/editions' ? 'Available editions' : 'Gutenberg books'),
      initialLocation: Uri(
        path: '/library/catalogs/one',
        queryParameters: {'feed': 'https://books.test/editions', 'q': 'Austen'},
      ).toString(),
    );

    expect(find.text('Available editions'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await settleNetwork(tester);
    expect(find.text('Gutenberg books'), findsOneWidget);
    expect(harness.router.routeInformationProvider.value.uri.queryParameters, isEmpty);
    await tester.tap(find.byTooltip('Back'));
    await settleNetwork(tester);
    expect(find.byTooltip('Catalog options'), findsNWidgets(defaultCount + 1));
  });

  testWidgets('web route restoration preserves search and one-step header back', (tester) async {
    const query = 'tea & coffee/ž';

    final harness = await CatalogPageHarness.mount(
      tester,
      (uri) => uri.path == '/search'
          ? feedResponse(
              'Search results',
              navigation: [
                {'title': 'Editions', 'href': '/editions'},
              ],
            )
          : uri.path == '/editions'
          ? feedResponse('Available editions', publications: [catalogBook()])
          : feedResponse(
              'Gutenberg books',
              links: [
                {'rel': 'search', 'href': 'https://books.test/search{?query}', 'templated': true},
              ],
            ),
    );

    await tester.enterText(find.byType(TextField), query);
    await tester.tap(find.byTooltip('Search catalog'));
    await settleNetwork(tester);
    final parser = harness.router.routeInformationParser;
    final searchHistory = parser.restoreRouteInformation(harness.router.routerDelegate.currentConfiguration)!;
    expect(searchHistory.uri.queryParameters['q'], query);
    expect(Uri.parse(searchHistory.uri.queryParameters['feed']!).path, '/search');
    await tester.tap(find.text('Editions'));
    await settleNetwork(tester);
    final editionsHistory = parser.restoreRouteInformation(harness.router.routerDelegate.currentConfiguration)!;
    expect(Uri.parse(editionsHistory.uri.queryParameters['feed']!).path, '/editions');
    // A browser Back/Forward event includes the router's serialized history state.
    await harness.router.routeInformationProvider.didPushRouteInformation(searchHistory);
    await settleNetwork(tester);
    expect(find.text('Search results'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, query);
    await harness.router.routeInformationProvider.didPushRouteInformation(editionsHistory);
    await settleNetwork(tester);
    expect(find.text('Available editions'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await settleNetwork(tester);
    expect(find.text('Search results'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, query);
    await tester.tap(find.byTooltip('Back'));
    await settleNetwork(tester);
    expect(find.text('Gutenberg books'), findsOneWidget);
  });

  Future<void> seedCache(OpdsResourceCache cache, OpdsCatalog catalog) async {
    final response = feedResponse('Saved books', publications: [catalogBook()]);

    await cache.write(
      cache.capture(catalog, catalog.uri)!,
      OpdsResponse(uri: catalog.uri, bytes: response.bodyBytes, headers: response.headers),
    );
  }

  testWidgets('saved feed appears during refresh and stays usable after network failure', (tester) async {
    final response = Completer<http.Response>();
    await CatalogPageHarness.mount(tester, (_) => response.future, prepareCache: seedCache);
    expect(find.text('Saved books'), findsOneWidget);
    expect(find.text('A book'), findsOneWidget);
    response.completeError(http.ClientException('Offline'));
    await settleNetwork(tester);
    expect(find.text('A book'), findsOneWidget);
    expect(find.text('Showing saved content. Could not refresh this catalog.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Could not open this catalog'), findsNothing);
  });

  for (final width in [424.0, 1100.0]) {
    for (final listView in [false, true]) {
      testWidgets('refresh keeps ${listView ? 'list' : 'grid'} content in place at $width', (tester) async {
        final initial = Completer<http.Response>();
        final refreshed = Completer<http.Response>();
        var requests = 0;

        await CatalogPageHarness.mount(
          tester,
          (_) => ++requests == 1 ? initial.future : refreshed.future,
          prepareCache: seedCache,
        );

        tester.view.physicalSize = Size(width, 1000);
        await tester.pumpAndSettle();

        if (!listView) {
          await chooseView(tester, 'Grid');
        }

        final bookPosition = tester.getTopLeft(find.text('A book'));
        final contentPosition = tester.getTopLeft(find.byType(CustomScrollView));
        initial.complete(feedResponse('Saved books', publications: [catalogBook()]));
        await settleNetwork(tester);
        expect(tester.getTopLeft(find.text('A book')), bookPosition);
        expect(tester.getTopLeft(find.byType(CustomScrollView)), contentPosition);
        final refresh = find.byKey(const Key('opds-refresh'));
        final cover = tester.getTopLeft(find.byType(OpdsCover).first);
        expect(cover.dy - tester.getBottomLeft(find.byType(CollectionFilterRow)).dy, 8);
        await tester.tap(refresh);
        await settleNetwork(tester);
        expect(requests, 2);
        expect(tester.getTopLeft(find.text('A book')), bookPosition);
        expect(tester.getTopLeft(find.byType(CustomScrollView)), contentPosition);
        expect(find.byType(AppLinearProgressIndicator), findsNothing);
        expect(find.descendant(of: refresh, matching: find.byType(AppCircularProgressIndicator)), findsOneWidget);
        expect(tester.widget<IconButton>(refresh).onPressed, isNull);
        refreshed.complete(feedResponse('Saved books', publications: [catalogBook()]));
        await settleNetwork(tester);
        expect(tester.getTopLeft(find.text('A book')), bookPosition);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('details deep link renders cached publication before refresh and survives offline', (tester) async {
    final response = Completer<http.Response>();

    await CatalogPageHarness.mount(
      tester,
      (_) => response.future,
      prepareCache: seedCache,
      initialLocation: Uri(
        path: '/library/catalogs/one/book',
        queryParameters: {'feed': 'https://books.test/feed', 'publication': 'book-one'},
      ).toString(),
    );

    expect(find.text('A book'), findsOneWidget);
    expect(find.text('Information'), findsOneWidget);
    response.completeError(http.ClientException('Offline'));
    await settleNetwork(tester);
    expect(find.text('A book'), findsOneWidget);
    expect(find.textContaining('Showing saved content.'), findsOneWidget);
    expect(find.text('Book unavailable'), findsNothing);
  });

  testWidgets('authorization rejection removes cached details', (tester) async {
    final response = Completer<http.Response>();

    await CatalogPageHarness.mount(
      tester,
      (_) => response.future,
      prepareCache: seedCache,
      initialLocation: Uri(
        path: '/library/catalogs/one/book',
        queryParameters: {'feed': 'https://books.test/feed', 'publication': 'book-one'},
      ).toString(),
    );

    expect(find.text('A book'), findsOneWidget);
    response.complete(http.Response('Unauthorized', 401));
    await settleNetwork(tester);
    expect(find.text('A book'), findsNothing);
    expect(find.text('Book unavailable'), findsOneWidget);
  });

  testWidgets('cached standalone metadata appears before the source refresh completes', (tester) async {
    final response = Completer<http.Response>();
    final detailUri = Uri.parse('https://books.test/detail');

    await CatalogPageHarness.mount(
      tester,
      (_) => response.future,
      prepareCache: (cache, catalog) async {
        final source = feedResponse(
          'Saved books',
          publications: [
            {
              ...catalogBook(),
              'links': [
                {'rel': 'alternate', 'href': '/detail', 'type': 'application/opds-publication+json'},
              ],
            },
          ],
        );

        await cache.write(
          cache.capture(catalog, catalog.uri)!,
          OpdsResponse(uri: catalog.uri, bytes: source.bodyBytes, headers: source.headers),
        );

        await cache.write(
          cache.capture(catalog, detailUri)!,
          OpdsResponse(
            uri: detailUri,
            bytes: http.Response(
              jsonEncode({
                ...catalogBook(),
                'metadata': {'identifier': 'book-one', 'title': 'Complete title', 'description': 'Cached description'},
              }),
              200,
            ).bodyBytes,
            headers: {'content-type': 'application/opds-publication+json'},
          ),
        );
      },
      initialLocation: Uri(
        path: '/library/catalogs/one/book',
        queryParameters: {'feed': 'https://books.test/feed', 'publication': 'book-one'},
      ).toString(),
    );

    expect(find.text('Complete title'), findsOneWidget);
    expect(find.text('Cached description'), findsOneWidget);
    response.completeError(http.ClientException('Offline'));
    await settleNetwork(tester);
    expect(find.text('Complete title'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('details authorization failure clears the retained parent feed on back', (tester) async {
    await CatalogPageHarness.mount(
      tester,
      (uri) => uri.path == '/detail'
          ? http.Response('Unauthorized', 401)
          : feedResponse(
              'Protected books',
              publications: [
                {
                  ...catalogBook(),
                  'links': [
                    {'rel': 'alternate', 'href': '/detail', 'type': 'application/opds-publication+json'},
                  ],
                },
              ],
            ),
      prepareCache: (_, _) async {},
    );

    await tester.tap(find.text('A book'));
    await settleNetwork(tester);
    expect(find.text('Book unavailable'), findsOneWidget);
    await tester.tap(find.byTooltip('Back to catalog'));
    await settleNetwork(tester);
    expect(find.text('A book'), findsNothing);
    expect(find.text('Could not open this catalog'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('late parent authorization failure clears already-resolved book details', (tester) async {
    final parentResponse = Completer<http.Response>();
    var requests = 0;

    await CatalogPageHarness.mount(
      tester,
      (_) => ++requests == 1 ? parentResponse.future : feedResponse('Books', publications: [catalogBook()]),
      prepareCache: seedCache,
      initialLocation: Uri(
        path: '/library/catalogs/one/book',
        queryParameters: {'feed': 'https://books.test/feed', 'publication': 'book-one'},
      ).toString(),
    );

    expect(find.text('A book'), findsOneWidget);
    expect(find.text('Add to library'), findsOneWidget);
    parentResponse.complete(http.Response('Unauthorized', 401));
    await settleNetwork(tester);
    expect(find.text('A book'), findsNothing);
    expect(find.text('Add to library'), findsNothing);
    expect(find.text('Book unavailable'), findsOneWidget);
  });

  testWidgets('catalog heading waits for the actual feed title', (tester) async {
    final response = Completer<http.Response>();
    await CatalogPageHarness.mount(tester, (_) => response.future);
    expect(find.text('Browse catalog'), findsNothing);
    expect(find.byTooltip('Refresh catalog'), findsNothing);
    response.complete(feedResponse('All books'));
    await settleNetwork(tester);
    expect(find.text('All books'), findsOneWidget);
    expect(find.text('Browse catalog'), findsNothing);
  });

  testWidgets(
    'filter row starts one small gap below the visible search border at all widths',
    (tester) async {
      await CatalogPageHarness.mount(
        tester,
        (uri) => uri.path == '/feed'
            ? feedResponse(
                'Browse',
                navigation: [
                  {'title': 'Section', 'href': '/section'},
                ],
              )
            : feedResponse(
                'Section',
                publications: [catalogBook()],
                links: [
                  {'rel': 'search', 'href': '/search{?query}', 'templated': true},
                ],
              ),
      );

      void checkGap() {
        final field = InputDecorator.containerOf(tester.element(find.byType(EditableText)))!;
        final bottom = field.localToGlobal(Offset(0, field.size.height)).dy;
        expect(tester.getTopLeft(find.byType(CollectionFilterRow)).dy - bottom, 8);
      }

      Future<void> checkWidths() async {
        for (final width in [1100.0, 370.0]) {
          tester.view.physicalSize = Size(width, 660);
          await tester.pumpAndSettle();
          checkGap();
        }
      }

      await checkWidths();
      await tester.tap(find.text('Section'));
      await settleNetwork(tester);
      await checkWidths();
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.android, TargetPlatform.iOS}),
  );

  testWidgets('a generic feed keeps its selected section across pagination, refresh and book details', (tester) async {
    const section = 'Popular & new / ž';
    final harness = await CatalogPageHarness.mount(tester, (uri) {
      if (uri.path == '/feed') {
        return feedResponse(
          'Browse',
          navigation: [
            {'title': section, 'href': '/books?sort_order=downloads'},
          ],
        );
      }

      return feedResponse(
        'All Books',
        publications: [catalogBook()],
        links: [
          if (uri.queryParameters.containsKey('start_index'))
            {'rel': 'previous', 'href': '/books?sort_order=downloads'}
          else
            {'rel': 'next', 'href': '/books?sort_order=downloads&start_index=26'},
          {'rel': 'search', 'href': '/search{?query}', 'templated': true},
        ],
      );
    });

    expect(find.text('Browse'), findsNothing);
    expect(find.text('Search this page'), findsOneWidget);
    expect(tester.getCenter(find.byTooltip('Refresh catalog')).dy, tester.getCenter(find.byType(TextField)).dy);
    await tester.tap(find.text(section));
    await settleNetwork(tester);
    expect(find.widgetWithText(LibraryPageHeader, section), findsOneWidget);
    final titleStyle = AppTheme.eink.textTheme.headlineSmall!;
    for (final label in ['My catalog', '/', section]) {
      final style = tester.widget<Text>(find.text(label)).style!;
      expect(style.fontSize, titleStyle.fontSize);
      expect(style.fontWeight, titleStyle.fontWeight);
      expect(style.color, titleStyle.color);
    }
    final search = tester.getRect(find.byType(TextField));
    expect(search.top - tester.getBottomLeft(find.byType(LibraryPageHeader)).dy, 16);
    expect(tester.getCenter(find.byTooltip('Refresh catalog')).dy, closeTo(search.center.dy, 1));
    expect(find.widgetWithText(CollectionFilterChip, 'List'), findsOneWidget);
    final pills = tester.getRect(find.byType(CollectionFilterRow));
    expect(pills.top - search.bottom, 8);
    expect(tester.getTopLeft(find.byType(OpdsCover).first).dy - pills.bottom, 8);
    expect(find.text('All Books'), findsNothing);
    expect(harness.requests.last.queryParameters, {'sort_order': 'downloads'});

    expect(find.text('Page 1'), findsOneWidget);
    expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.chevron_left)).onPressed, isNull);
    await tester.tap(find.byTooltip('Next page'));
    await settleNetwork(tester);
    expect(find.text(section), findsOneWidget);
    expect(harness.requests.last.queryParameters, {'sort_order': 'downloads', 'start_index': '26'});
    expect(find.text('Page 2'), findsOneWidget);
    expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.chevron_right)).onPressed, isNull);
    await tester.tap(find.byTooltip('Refresh catalog'));
    await settleNetwork(tester);
    expect(find.text(section), findsOneWidget);

    expect(find.text('Page 2'), findsOneWidget);
    await tester.tap(find.text('A book'));
    await settleNetwork(tester);
    expect(harness.router.routeInformationProvider.value.uri.queryParameters['section'], section);
    await tester.tap(find.byTooltip('Back to catalog'));
    await settleNetwork(tester);
    expect(find.text(section), findsOneWidget);

    expect(find.text('Page 2'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'dobay');
    await tester.tap(find.byTooltip('Search catalog'));
    await settleNetwork(tester);
    expect(find.text(section), findsNothing);
    expect(find.text('Results for “dobay”'), findsOneWidget);
  });

  testWidgets('navigation does not substitute the clicked label for the feed title', (tester) async {
    final response = Completer<http.Response>();
    const title = 'Austen & Brontë / novels';

    final harness = await CatalogPageHarness.mount(
      tester,
      (uri) => uri.path == '/feed'
          ? feedResponse(
              'All books',
              navigation: [
                {'title': title, 'href': '/authors'},
              ],
            )
          : response.future,
    );

    await tester.tap(find.text(title));
    await settleNetwork(tester);
    expect(find.text(title), findsNothing);
    expect(find.text('All books'), findsNothing);
    expect(find.byType(CustomScrollView), findsNothing);
    expect(harness.router.routeInformationProvider.value.uri.queryParameters.containsKey('title'), isFalse);
    response.complete(feedResponse('Novels by Austen and Brontë'));
    await settleNetwork(tester);
    expect(find.text('Novels by Austen and Brontë'), findsOneWidget);
  });

  testWidgets('a direct feed URL ignores outdated title hints', (tester) async {
    final response = Completer<http.Response>();

    await CatalogPageHarness.mount(
      tester,
      (_) => response.future,
      initialLocation: Uri(
        path: '/library/catalogs/one',
        queryParameters: {'feed': 'https://books.test/authors', 'title': 'Austen & Brontë / novels'},
      ).toString(),
    );

    expect(find.text('Austen & Brontë / novels'), findsNothing);
    response.complete(feedResponse('Author novels'));
    await settleNetwork(tester);
    expect(find.text('Author novels'), findsOneWidget);
  });

  for (final view in ['navigation', 'grid', 'list']) {
    testWidgets('feed heading stays fixed while $view scrolls and reloads', (tester) async {
      final refreshed = Completer<http.Response>();
      var requests = 0;

      final response = feedResponse(
        'All books',
        publications: view == 'navigation'
            ? []
            : List.generate(
                40,
                (index) => {
                  ...catalogBook(),
                  'metadata': {'identifier': 'book-$index', 'title': 'Book $index'},
                },
              ),
        navigation: view == 'navigation'
            ? List.generate(40, (index) => {'title': 'Section $index', 'href': '/section-$index'})
            : [],
      );

      await CatalogPageHarness.mount(tester, (_) => ++requests == 2 ? refreshed.future : response);

      if (view == 'grid') {
        await chooseView(tester, 'Grid');
      }

      final headingPosition = tester.getTopLeft(find.text('All books'));
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -700));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('All books')), headingPosition);
      expect(find.byTooltip('Refresh catalog').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('Refresh catalog'));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(requests, 2);
      expect(tester.getTopLeft(find.text('All books')), headingPosition);
      expect(tester.widget<IconButton>(find.byKey(const Key('opds-refresh'))).onPressed, isNull);
      refreshed.complete(http.Response('Unavailable', 503));
      await settleNetwork(tester);
      expect(find.text('Could not open this catalog'), findsOneWidget);
      expect(tester.getTopLeft(find.text('All books')), headingPosition);
      await tester.tap(find.text('Retry'));
      await settleNetwork(tester);
      expect(requests, 3);
      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(tester.getTopLeft(find.text('All books')), headingPosition);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('mobile catalog home shows its title alongside menu, Downloads and FAB', (tester) async {
    await CatalogPageHarness.mount(tester, (_) => feedResponse('Books'), initialLocation: '/library/catalogs');
    tester.view.physicalSize = const Size(424, 951);
    await settleNetwork(tester);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Add catalog'), findsNothing);
    expect(find.text('Catalogs'), findsOneWidget);
    final titleBounds = tester.getRect(find.text('Catalogs'));
    expect(titleBounds.left, 72);
    expect(titleBounds.center.dy, 32);
    expect(find.byType(LibraryPageHeader), findsNothing);
    expect(tester.getTopLeft(find.byTooltip('Library sections')).dy, 8);
    expect(tester.getCenter(find.byTooltip('Downloads')).dy, tester.getCenter(find.byTooltip('Library sections')).dy);
    await tester.tap(find.byTooltip('Add catalog'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byKey(const Key('opds-name')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the last mobile source scrolls above the Add catalog FAB', (tester) async {
    final harness = await CatalogPageHarness.mount(
      tester,
      (_) => feedResponse('Books'),
      initialLocation: '/library/catalogs',
    );

    for (var index = 0; index < 12; index++) {
      await harness.store.save(
        'local--guest',
        OpdsCatalog(id: 'source-$index', name: 'Source $index', uri: Uri.parse('https://books.test/$index')),
      );
    }

    harness.catalogs.reload();
    tester.view.physicalSize = const Size(360, 640);
    await settleNetwork(tester);
    await tester.drag(find.byType(ListView), const Offset(0, -2000));
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)),
    );

    // Lazy rows can revise the estimated extent during a long drag.
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(
      tester.widget<CatalogSourceTile>(find.byType(CatalogSourceTile).last).catalog.name,
      BuiltInCatalog.defaults.last.name,
    );

    expect(
      tester.getBottomRight(find.byType(CatalogSourceTile).last).dy,
      lessThan(tester.getTopLeft(find.byType(FloatingActionButton)).dy),
    );

    expect(find.byTooltip('Catalog options'), findsNothing);
    await tester.ensureVisible(find.byType(CatalogSourceTile).last);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CatalogSourceTile).last, const Offset(-250, 0));
    await tester.pumpAndSettle();
    expect(find.text('Remove catalog'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile swipe actions edit and confirm deletion without opening the catalog', (tester) async {
    final harness = await CatalogPageHarness.mount(
      tester,
      (_) => feedResponse('Books'),
      initialLocation: '/library/catalogs',
    );

    tester.view.physicalSize = const Size(424, 951);
    await settleNetwork(tester);
    expect(find.byTooltip('Catalog options'), findsNothing);
    final source = find.byWidgetPredicate(
      (widget) => widget is CatalogSourceTile && widget.catalog.id == 'builtin-gutenberg',
    );
    final editGesture = await tester.startGesture(tester.getCenter(source));
    await editGesture.moveBy(const Offset(20, 0));
    await tester.pump();
    await editGesture.moveBy(const Offset(230, 0));
    await tester.pump();
    expect(find.byType(BottomSheet), findsNothing);
    await editGesture.up();
    await tester.pumpAndSettle();
    expect(harness.catalogs.catalogs, hasLength(defaultCount + 1));
    expect(harness.requests, isEmpty);
    expect(find.byKey(const Key('opds-name')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('opds-name')), 'Renamed catalog');
    await tester.tap(find.text('Save'));
    await settleNetwork(tester);
    expect(find.text('Renamed catalog'), findsOneWidget);
    await tester.drag(source, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(find.text('Remove catalog'), findsOneWidget);
    expect(harness.catalogs.catalogs, hasLength(defaultCount + 1));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Renamed catalog'), findsOneWidget);
    expect(find.text('Delete').hitTestable(), findsNothing);
    await tester.tap(find.text('Renamed catalog'));
    await settleNetwork(tester);
    expect(find.text('Books'), findsOneWidget);
    harness.router.go('/library/catalogs');
    await settleNetwork(tester);
    await tester.drag(source, const Offset(-300, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await settleNetwork(tester);
    expect(find.text('Explore'), findsNothing);
    expect(harness.catalogs.find('builtin-gutenberg'), isNull);
    expect(harness.catalogs.catalogs, hasLength(defaultCount));
    expect(tester.takeException(), isNull);
  });

  testWidgets('short mobile swipes snap back without an action and leave rows tappable', (tester) async {
    final harness = await CatalogPageHarness.mount(
      tester,
      (_) => feedResponse('Books'),
      initialLocation: '/library/catalogs',
    );

    tester.view.physicalSize = const Size(424, 951);
    await settleNetwork(tester);
    final originalPosition = tester.getTopLeft(find.text('My catalog'));

    for (final distance in [-60.0, 60.0]) {
      await tester.timedDrag(
        find.byType(CatalogSourceTile).first,
        Offset(distance, 0),
        const Duration(milliseconds: 500),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.getTopLeft(find.text('My catalog')), originalPosition);
      expect(harness.catalogs.catalogs, hasLength(defaultCount + 1));
      expect(harness.requests, isEmpty);
    }

    await tester.tap(find.text('My catalog'));
    await settleNetwork(tester);
    expect(find.text('Books'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('catalog sources use flat rows and edit in a bottom sheet', (tester) async {
    await CatalogPageHarness.mount(tester, (_) => feedResponse('Books'), initialLocation: '/library/catalogs');
    expect(find.byType(GridView), findsNothing);
    expect(find.byType(Card), findsNothing);
    await tester.tap(find.text('Add catalog').first);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('downloads retry with refreshed catalog settings after a catalog reload', (tester) async {
    final harness = await CatalogPageHarness.mount(tester, (_) => feedResponse('Books', publications: [catalogBook()]));
    final catalog = harness.catalogs.find('one')!;

    await harness.downloads.start(
      catalog,
      OpdsPublication(id: 'test', title: 'Failed book'),
      OpdsLink(uri: Uri.parse('https://books.test/book.epub'), type: 'application/epub+zip', rels: ['download']),
    );

    expect(harness.importAttempts, 1);
    harness.catalogs.reload();
    await settleNetwork(tester);
    await tester.tap(find.byTooltip('Downloads'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await settleNetwork(tester);
    expect(harness.importAttempts, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('download sheet closes without losing jobs and search fits above keyboard', (tester) async {
    final harness = await CatalogPageHarness.mount(
      tester,
      (_) => feedResponse(
        'Books',
        links: [
          {'rel': 'search', 'href': '/search{?query}', 'templated': true},
        ],
      ),
    );
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetViewInsets);

    Future<void> openDownloads() async {
      await tester.tap(find.byTooltip('Catalog options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Downloads'));
      await tester.pumpAndSettle();
    }

    for (var index = 0; index < 3; index++) {
      await harness.downloads.start(
        harness.catalogs.find('one')!,
        OpdsPublication(id: 'download-$index', title: 'A failed download $index'),
        OpdsLink(uri: Uri.parse('https://books.test/book.epub'), type: 'application/epub+zip', rels: ['download']),
      );
    }

    await tester.pumpAndSettle();
    await openDownloads();
    expect(find.text('Retry'), findsWidgets);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsNothing);
    expect(tester.getBottomLeft(find.byType(TextField)).dy, lessThan(340));
    expect(tester.takeException(), isNull);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    await openDownloads();
    expect(find.text('Retry'), findsWidgets);
  });

  testWidgets('preloaded catalogs use the same editor and can all be removed', (tester) async {
    final harness = await CatalogPageHarness.mount(
      tester,
      (_) => feedResponse('Books'),
      initialLocation: '/library/catalogs',
    );

    await tester.tap(
      find.descendant(
        of: find.widgetWithText(CatalogSourceTile, 'Project Gutenberg'),
        matching: find.byTooltip('Catalog options'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    final label = find.text('Remove saved credentials');
    final theme = Theme.of(tester.element(label));
    expect(theme.splashFactory, same(NoSplash.splashFactory));
    expect(theme.highlightColor, Colors.transparent);
    expect(theme.hoverColor, Colors.transparent);
    final checkbox = tester.widget<Checkbox>(find.byType(Checkbox));
    expect(checkbox.overlayColor?.resolve({WidgetState.pressed}), Colors.transparent);
    expect(checkbox.overlayColor?.resolve({WidgetState.hovered}), Colors.transparent);
    await tester.tap(label);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
    await tester.enterText(find.byKey(const Key('opds-name')), 'My classics');
    await tester.tap(find.text('Save'));
    await settleNetwork(tester);
    expect(find.text('Project Gutenberg'), findsNothing);
    expect(find.text('My classics'), findsOneWidget);
    await tester.tap(find.text('My classics'));
    await settleNetwork(tester);
    expect(find.byTooltip('Edit catalog'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await settleNetwork(tester);

    for (final catalog in harness.catalogs.catalogs) {
      await harness.catalogs.remove(catalog.id);
    }
    await settleNetwork(tester);
    expect(find.text('No catalogs yet'), findsOneWidget);
    expect(find.text('Add catalog'), findsOneWidget);
  });

  testWidgets('edit and remove failures keep the saved catalog and allow retry', (tester) async {
    final harness = await CatalogPageHarness.mount(
      tester,
      (_) => feedResponse('Books'),
      initialLocation: '/library/catalogs',
    );

    harness.store.saveFailure = 'Catalog save failed.';
    await tester.tap(find.byTooltip('Catalog options').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('opds-name')), 'Renamed catalog');
    await tester.tap(find.text('Save'));
    await settleNetwork(tester);
    expect(find.text('Catalog save failed.'), findsOneWidget);
    expect(find.byKey(const Key('opds-name')), findsOneWidget);
    expect(harness.catalogs.find('one')!.name, 'My catalog');
    harness.store.saveFailure = null;
    await tester.tap(find.text('Save'));
    await settleNetwork(tester);
    expect(find.byKey(const Key('opds-name')), findsNothing);
    expect(find.text('Renamed catalog'), findsOneWidget);
    harness.store.removeFailure = 'Catalog removal failed.';
    await tester.tap(find.byTooltip('Catalog options').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await settleNetwork(tester);
    expect(find.text('Catalog removal failed.'), findsOneWidget);
    expect(find.text('Renamed catalog'), findsOneWidget);
    expect(harness.catalogs.catalogs, hasLength(defaultCount + 1));
    harness.store.removeFailure = null;
    await tester.tap(find.byTooltip('Catalog options').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await settleNetwork(tester);
    expect(find.text('Explore'), findsNothing);
    expect(harness.catalogs.find('one'), isNull);
    expect(harness.catalogs.catalogs, hasLength(defaultCount));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed feed can retry to empty results and refresh to books', (tester) async {
    var attempt = 0;

    final harness = await CatalogPageHarness.mount(tester, (_) {
      attempt++;

      if (attempt == 1) {
        return http.Response('Unavailable', 503);
      }

      return feedResponse('Books', publications: attempt == 2 ? [] : [catalogBook()]);
    });

    expect(
      find.textContaining('HTTP 503'),
      findsOneWidget,
      reason:
          'requests=${harness.requests}; texts=${tester.widgetList<Text>(find.byType(Text)).map((text) => text.data).join(' | ')}',
    );

    await tester.tap(find.text('Retry'));
    await settleNetwork(tester);
    expect(find.textContaining('HTTP 503'), findsNothing);
    expect(find.text('No books found'), findsOneWidget);
    await tester.tap(find.byTooltip('Refresh catalog'));
    await settleNetwork(tester);
    expect(find.text('A book'), findsOneWidget);
    expect(find.text('No books found'), findsNothing);
    expect(harness.requests, hasLength(3));
    expect(tester.takeException(), isNull);
  });

  for (final change in ['catalog', 'account']) {
    testWidgets('open publication details cannot download after switching the $change', (tester) async {
      final harness = await CatalogPageHarness.mount(
        tester,
        (_) => feedResponse(
          'Books',
          publications: [
            {
              ...catalogBook(),
              'links': [
                {'rel': 'download', 'href': '/book.epub', 'type': 'application/epub+zip'},
                {'rel': 'download', 'href': '/book.pdf', 'type': 'application/pdf'},
              ],
            },
          ],
        ),
      );

      await tester.tap(find.text('A book'));
      await settleNetwork(tester);
      await tester.tap(find.byTooltip('Choose format'));
      await tester.pumpAndSettle();
      expect(find.byType(MenuItemButton), findsNWidgets(2));

      if (change == 'account') {
        harness.catalogs.setScope('local--other');
      } else {
        await harness.catalogs.save(
          OpdsCatalog(id: 'one', name: 'Changed catalog', uri: Uri.parse('https://other-books.test/feed')),
        );
      }

      await settleNetwork(tester);
      expect(find.byType(MenuItemButton), findsNothing);
      expect(find.text('Open book'), findsNothing);
      expect(harness.downloads.jobs, isEmpty);
      expect(harness.importAttempts, 0);
      expect(harness.requests.where((uri) => uri.path.endsWith('.epub')), isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an editor opened in another account cannot save into the active account', (tester) async {
    final harness = await CatalogPageHarness.mount(
      tester,
      (_) => feedResponse('Books'),
      initialLocation: '/library/catalogs',
    );

    await tester.tap(find.byTooltip('Catalog options').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('opds-name')), 'Wrong account catalog');
    harness.catalogs.setScope('local--other');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await settleNetwork(tester);
    expect(find.text('The active account changed. Close this editor and try again.'), findsOneWidget);
    expect(find.byKey(const Key('opds-name')), findsOneWidget);
    expect(harness.catalogs.find('one'), isNull);
    expect(harness.catalogs.catalogs, hasLength(defaultCount));
    expect(harness.store.load('local--other'), isEmpty);
    expect(harness.store.load('local--guest').single.name, 'My catalog');
    expect(tester.takeException(), isNull);
  });

  for (final width in [360.0, 1280.0]) {
    testWidgets('add and browse a catalog at width $width', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});

      final catalogs = OpdsCatalogs(OpdsCatalogStore(await SharedPreferences.getInstance(), secrets: MemorySecrets()))
        ..setScope('local--guest');

      final downloads = OpdsDownloads(captureImport: () => throw StateError('unused'));

      final gateway = OpdsHttpClient(
        clientFactory: () => MockRelayClient(
          (_) async => http.Response(
            '{"metadata":{"title":"Fixture books"},"publications":[{"metadata":{"title":"A book","author":"An author"},"links":[{"rel":"http://opds-spec.org/acquisition/open-access","href":"book.epub","type":"application/epub+zip"}]}]}',
            200,
          ),
        ),
      );

      final router = GoRouter(
        initialLocation: '/library/catalogs',
        routes: [
          GoRoute(
            path: '/library/catalogs',
            builder: (_, _) => CatalogsPage(httpClient: gateway),
            routes: [
              GoRoute(
                path: ':catalogId',
                builder: (_, state) => CatalogsPage(catalogId: state.pathParameters['catalogId'], httpClient: gateway),
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: catalogs),
            ChangeNotifierProvider.value(value: downloads),
          ],
          child: MaterialApp.router(
            theme: AppTheme.eink,
            routerConfig: router,
            builder: (_, child) => AppMotionScope(reduceAnimations: true, child: Scaffold(body: child!)),
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(find.text('Explore'), findsNothing);
      expect(find.text('Your catalogs'), findsNothing);
      expect(find.byType(CatalogSourceTile), findsNWidgets(defaultCount));

      if (width >= 840) {
        expect(find.text('Catalogs'), findsOneWidget);
        final titleBounds = tester.getRect(find.text('Catalogs'));
        expect(titleBounds.left, 24);
        expect(titleBounds.center.dy, 48);
        expect(find.byKey(const Key('catalog-header-divider')), findsNothing);
        expect(find.byType(LibraryToolbar), findsOneWidget);
      }

      await tester.tap(width >= 840 ? find.text('Add catalog') : find.byTooltip('Add catalog'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('opds-name')), 'My catalog');
      await tester.enterText(find.byKey(const Key('opds-url')), 'https://books.test/feed');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('My catalog'), findsOneWidget);
      await tester.tap(find.text('My catalog'));
      await tester.pumpAndSettle();
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();

      expect(
        find.text('A book'),
        findsOneWidget,
        reason:
            '${tester.widgetList<Text>(find.byType(Text)).map((widget) => widget.data).join(' | ')}; progress=${find.byType(CircularProgressIndicator).evaluate().length}',
      );

      expect(find.text('An author'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      router.dispose();
      catalogs.dispose();
      downloads.dispose();
    });
  }
}
