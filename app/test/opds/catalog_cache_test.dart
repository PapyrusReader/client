import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/opds/opds_resource_cache.dart';
import 'package:papyrus/widgets/library/collection_filter_row.dart';
import 'package:papyrus/widgets/opds/opds_publication_tile.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

import 'catalog_page_harness.dart';

final _bookLocation = Uri(
  path: '/library/catalogs/one/book',
  queryParameters: {'feed': 'https://books.test/feed', 'publication': 'book-one'},
).toString();

void main() {
  testWidgets('rate-limited pagination waits for the relay before retrying the same page', _retryLimitedPage);
  testWidgets('recent feed skips the network until manual refresh', _recentFeed);
  testWidgets('failed background refresh stays quiet and manual failure offers retry', _offlineFeed);

  for (final width in [424.0, 1100.0]) {
    for (final listView in [false, true]) {
      testWidgets(
        'refresh keeps ${listView ? 'list' : 'grid'} content in place at $width',
        (tester) => _refreshInPlace(tester, width, listView),
      );
    }
  }

  testWidgets('details deep link renders cached publication before refresh and survives offline', _offlineBookLink);
  testWidgets('authorization rejection removes cached details', _clearUnauthorizedDetails);
  testWidgets('cached standalone metadata appears before the source refresh completes', _cachedMetadata);
  testWidgets('details authorization failure clears the retained parent feed on back', _invalidateParentFeed);
  testWidgets('late parent authorization failure clears already-resolved book details', _invalidateOpenBook);
}

Future<void> _retryLimitedPage(WidgetTester tester) async {
  var attempts = 0;

  final harness = await CatalogPageHarness.mount(
    tester,
    (uri) {
      if (uri.path == '/feed') {
        return feedResponse(
          'Books',
          publications: [catalogBook()],
          links: [
            {'rel': 'next', 'href': '/next?start=20'},
          ],
        );
      }

      if (++attempts == 1) {
        return http.Response('Too many requests', 429, headers: {'retry-after': '5'});
      }

      if (attempts == 2) {
        return http.Response('{"error":{"code":"OPDS_RELAY_ERROR","details":{"retry_after":2}}}', 429);
      }

      return feedResponse('More books', publications: [catalogBook()]);
    },
    prepareCache: (_, _) async {},
  );

  await tester.tap(find.byTooltip('Next page'));
  await settleNetwork(tester);
  expect(find.text('Too many requests'), findsOneWidget);
  expect(tester.widget<IconButton>(find.byKey(const Key('opds-refresh'))).onPressed, isNull);
  await tester.tap(find.text('Retry in 5s'));
  await tester.pump(const Duration(seconds: 4));
  expect(find.text('Retry in 1s'), findsOneWidget);
  await tester.pump(const Duration(seconds: 1));
  expect(find.text('You can retry this page now.'), findsOneWidget);
  await tester.tap(find.text('Retry'));
  await settleNetwork(tester);
  expect(find.text('Retry in 2s'), findsOneWidget);
  await tester.pump(const Duration(seconds: 2));
  await tester.tap(find.text('Retry'));
  await settleNetwork(tester);
  final target = Uri.parse('https://books.test/next?start=20');
  expect(harness.requests.skip(1), [target, target, target]);
  expect(find.text('A book'), findsOneWidget);
}

Future<void> _recentFeed(WidgetTester tester) async {
  final response = Completer<http.Response>();

  final harness = await CatalogPageHarness.mount(
    tester,
    (_) => response.future,
    prepareCache: (cache, catalog) => _seedCache(cache, catalog, age: const Duration(minutes: 14)),
  );

  expect(harness.requests, isEmpty);
  expect(find.text('A book'), findsOneWidget);
  expect(find.byType(AppCircularProgressIndicator), findsNothing);
  await tester.tap(find.byTooltip('Refresh catalog'));
  await settleNetwork(tester);
  expect(harness.requests, hasLength(1));
  expect(find.byType(AppCircularProgressIndicator), findsOneWidget);
  response.complete(feedResponse('Updated books', publications: [catalogBook()]));
  await settleNetwork(tester);
  expect(find.text('Updated books'), findsOneWidget);
}

Future<void> _offlineFeed(WidgetTester tester) async {
  final response = Completer<http.Response>();
  final harness = await CatalogPageHarness.mount(tester, (_) => response.future, prepareCache: _seedCache);
  expect(harness.requests, hasLength(1));
  expect(find.byType(AppCircularProgressIndicator), findsNothing);
  expect(find.text('Saved books'), findsOneWidget);
  expect(find.text('A book'), findsOneWidget);
  response.completeError(http.ClientException('Offline'));
  await settleNetwork(tester);
  expect(find.text('A book'), findsOneWidget);
  expect(find.textContaining('Showing saved content.'), findsNothing);
  await tester.tap(find.byTooltip('Refresh catalog'));
  await settleNetwork(tester);
  expect(harness.requests, hasLength(2));
  expect(find.text('Showing saved content. Could not refresh this catalog.'), findsOneWidget);
  expect(find.text('Retry'), findsOneWidget);
  expect(find.text('Could not open this catalog'), findsNothing);
}

Future<void> _refreshInPlace(WidgetTester tester, double width, bool listView) async {
  final initial = Completer<http.Response>();
  final refreshed = Completer<http.Response>();
  var requests = 0;

  await CatalogPageHarness.mount(
    tester,
    (_) => ++requests == 1 ? initial.future : refreshed.future,
    prepareCache: _seedCache,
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
}

Future<Completer<http.Response>> _openCachedBook(WidgetTester tester) async {
  final response = Completer<http.Response>();

  await CatalogPageHarness.mount(
    tester,
    (_) => response.future,
    prepareCache: _seedCache,
    initialLocation: _bookLocation,
  );

  expect(find.text('A book'), findsOneWidget);
  return response;
}

Future<void> _offlineBookLink(WidgetTester tester) async {
  final response = await _openCachedBook(tester);
  expect(find.text('Information'), findsOneWidget);
  response.completeError(http.ClientException('Offline'));
  await settleNetwork(tester);
  expect(find.text('A book'), findsOneWidget);
  expect(find.textContaining('Showing saved content.'), findsOneWidget);
  expect(find.text('Book unavailable'), findsNothing);
}

Future<void> _clearUnauthorizedDetails(WidgetTester tester) async {
  final response = await _openCachedBook(tester);
  response.complete(http.Response('Unauthorized', 401));
  await settleNetwork(tester);
  expect(find.text('A book'), findsNothing);
  expect(find.text('Book unavailable'), findsOneWidget);
}

Future<void> _cachedMetadata(WidgetTester tester) async {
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
        fetchedAt: DateTime.now().subtract(const Duration(minutes: 15)),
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
    initialLocation: _bookLocation,
  );

  expect(find.text('Complete title'), findsOneWidget);
  expect(find.text('Cached description'), findsOneWidget);
  response.completeError(http.ClientException('Offline'));
  await settleNetwork(tester);
  expect(find.text('Complete title'), findsOneWidget);
  expect(tester.takeException(), isNull);
}

Future<void> _invalidateParentFeed(WidgetTester tester) async {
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
}

Future<void> _invalidateOpenBook(WidgetTester tester) async {
  final parentResponse = Completer<http.Response>();
  var requests = 0;

  await CatalogPageHarness.mount(
    tester,
    (_) => ++requests == 1 ? parentResponse.future : feedResponse('Books', publications: [catalogBook()]),
    prepareCache: _seedCache,
    initialLocation: _bookLocation,
  );

  expect(find.text('A book'), findsOneWidget);
  expect(find.text('Add to library'), findsOneWidget);
  parentResponse.complete(http.Response('Unauthorized', 401));
  await settleNetwork(tester);
  expect(find.text('A book'), findsNothing);
  expect(find.text('Add to library'), findsNothing);
  expect(find.text('Book unavailable'), findsOneWidget);
}

Future<void> _seedCache(
  OpdsResourceCache cache,
  OpdsCatalog catalog, {
  Duration age = const Duration(minutes: 15),
}) async {
  final response = feedResponse('Saved books', publications: [catalogBook()]);

  await cache.write(
    cache.capture(catalog, catalog.uri)!,
    OpdsResponse(uri: catalog.uri, bytes: response.bodyBytes, headers: response.headers),
    fetchedAt: DateTime.now().subtract(age),
  );
}
