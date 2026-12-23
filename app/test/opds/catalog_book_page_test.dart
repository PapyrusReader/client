import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:papyrus/widgets/library/collection_filter_row.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

import 'catalog_page_harness.dart';

void main() {
  testWidgets('publication opens a routed page instead of a modal', _openBookPage);
  testWidgets('book details show a single page loader until the publication is ready', _loadFullPublication);
  testWidgets('a direct book URL resolves metadata and missing publications can recover', _recoverDirectBookLink);
  testWidgets('returning from a book keeps the feed position and list view', _restoreSourcePosition);
  testWidgets('book unavailable retries a transient catalog storage failure', _retryCatalogStorage);
  testWidgets('an edition feed never silently replaces the selected publication', _keepSelectedEdition);
}

Future<void> _openBookPage(WidgetTester tester) async {
  final harness = await CatalogPageHarness.mount(tester, (_) => feedResponse('Books', publications: [catalogBook()]));
  await tester.tap(find.text('A book'));
  await settleNetwork(tester);
  expect(harness.router.routeInformationProvider.value.uri.path, '/library/catalogs/one/book');
  expect(find.byType(Dialog), findsNothing);
  expect(find.byType(BottomSheet), findsNothing);
  expect(find.text('Add to library'), findsOneWidget);
}

Future<void> _loadFullPublication(WidgetTester tester) async {
  final detail = Completer<http.Response>();
  final harness = await CatalogPageHarness.mount(
    tester,
    (uri) => uri.path == '/detail'
        ? detail.future
        : feedResponse(
            'Books',
            publications: [
              {
                ...catalogBook(),
                'links': [
                  {'rel': 'alternate', 'href': '/detail', 'type': 'application/opds-publication+json'},
                ],
              },
            ],
          ),
  );

  await tester.tap(find.text('A book'));
  await settleNetwork(tester);
  expect(harness.requests.last.path, '/detail');
  expect(find.byTooltip('Back to catalog'), findsOneWidget);
  expect(find.byType(AppCircularProgressIndicator), findsOneWidget);
  expect(find.text('A book'), findsNothing);
  expect(find.text('An author'), findsNothing);
  expect(find.text('Add to library'), findsNothing);

  detail.complete(
    http.Response(jsonEncode(catalogBook()), 200, headers: {'content-type': 'application/opds-publication+json'}),
  );
  await settleNetwork(tester);
  expect(find.byType(AppCircularProgressIndicator), findsNothing);
  expect(find.text('A book'), findsOneWidget);
  expect(find.text('Add to library'), findsOneWidget);
}

Future<void> _recoverDirectBookLink(WidgetTester tester) async {
  var available = false;

  final location = Uri(
    path: '/library/catalogs/one/book',
    queryParameters: {
      'feed': 'https://books.test/search?q=tea%20%26%20coffee',
      'publication': 'urn:book/one?edition=2',
      'q': 'tea & coffee',
    },
  ).toString();

  final harness = await CatalogPageHarness.mount(tester, (uri) {
    if (uri.path == '/detail') {
      return http.Response(
        jsonEncode({
          'metadata': {
            'identifier': 'urn:book/one?edition=2',
            'title': 'Full title',
            'description': 'Complete description.',
          },
          'links': [
            {'rel': 'download', 'href': '/book.epub', 'type': 'application/epub+zip'},
          ],
        }),
        200,
        headers: {'content-type': 'application/opds-publication+json'},
      );
    }

    return feedResponse(
      'Search results',
      publications: available
          ? [
              {
                'metadata': {'identifier': 'urn:book/one?edition=2', 'title': 'Preview'},
                'links': [
                  {'rel': 'download', 'href': '/book.pdf', 'type': 'application/pdf'},
                  {'rel': 'self', 'href': '/detail', 'type': 'application/opds-publication+json'},
                ],
              },
            ]
          : [],
    );
  }, initialLocation: location);

  expect(find.text('Book unavailable'), findsOneWidget);
  available = true;
  await tester.tap(find.text('Retry'));
  await settleNetwork(tester);

  expect(
    find.text('Full title'),
    findsOneWidget,
    reason: '${harness.requests}; ${tester.widgetList<Text>(find.byType(Text)).map((item) => item.data).join(' | ')}',
  );

  expect(find.text('Complete description.'), findsOneWidget);
  expect(find.text('EPUB, PDF'), findsOneWidget);
  expect(harness.requests.last.path, '/detail');
  expect(find.text('Add to library'), findsOneWidget);
  await tester.tap(find.byTooltip('Back to catalog'));
  await settleNetwork(tester);
  expect(harness.router.routeInformationProvider.value.uri.queryParameters['q'], 'tea & coffee');
  expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'tea & coffee');
  expect(tester.takeException(), isNull);
}

Future<void> _restoreSourcePosition(WidgetTester tester) async {
  final harness = await CatalogPageHarness.mount(
    tester,
    (_) => feedResponse(
      'Books',
      publications: [
        for (var index = 0; index < 40; index++)
          {
            'metadata': {'identifier': 'book-$index', 'title': 'Book $index'},
            'links': [
              {'rel': 'download', 'href': '/$index.epub', 'type': 'application/epub+zip'},
            ],
          },
      ],
    ),
  );

  expect(find.widgetWithText(CollectionFilterChip, 'List'), findsOneWidget);
  await tester.scrollUntilVisible(
    find.text('Book 20'),
    500,
    scrollable: find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first,
  );

  await tester.pumpAndSettle();
  final y = tester.getTopLeft(find.text('Book 20')).dy;
  final requests = harness.requests.length;
  await tester.tap(find.text('Book 20'));
  await settleNetwork(tester);
  await tester.tap(find.byTooltip('Back to catalog'));
  await settleNetwork(tester);
  expect(tester.getTopLeft(find.text('Book 20')).dy, closeTo(y, 1));
  expect(harness.requests.length, requests, reason: 'Returning should not reload the retained source feed.');
  expect(find.byType(SliverGrid), findsNothing);
  expect(tester.takeException(), isNull);
}

Future<void> _retryCatalogStorage(WidgetTester tester) async {
  final harness = await CatalogPageHarness.mount(tester, (_) => feedResponse('Books', publications: [catalogBook()]));
  await tester.tap(find.text('A book'));
  await settleNetwork(tester);
  harness.store.loadFailure = 'Could not read saved catalogs.';
  harness.catalogs.reload();
  await settleNetwork(tester);
  expect(find.text('Book unavailable'), findsOneWidget);
  harness.store.loadFailure = null;
  await tester.tap(find.text('Retry'));
  await settleNetwork(tester);
  expect(find.text('Add to library'), findsOneWidget);
}

Future<void> _keepSelectedEdition(WidgetTester tester) async {
  await CatalogPageHarness.mount(tester, (uri) {
    if (uri.path == '/editions') {
      return feedResponse(
        'Editions',
        publications: [
          {
            'metadata': {'identifier': 'other-edition', 'title': 'Another edition'},
            'links': [
              {'rel': 'download', 'href': '/other.epub', 'type': 'application/epub+zip'},
            ],
          },
        ],
      );
    }

    return feedResponse(
      'Books',
      publications: [
        {
          'metadata': {'identifier': 'original', 'title': 'Selected book', 'author': 'Writer'},
          'links': [
            {'rel': 'alternate', 'href': '/editions', 'type': 'application/atom+xml;kind=acquisition'},
          ],
        },
      ],
    );
  });

  await tester.tap(find.text('Selected book'));
  await settleNetwork(tester);
  expect(find.text('Selected book'), findsOneWidget);
  expect(find.text('Another edition'), findsNothing);
  await tester.tap(find.text('Full catalog details'));
  await settleNetwork(tester);
  expect(find.text('Another edition'), findsOneWidget);
}
