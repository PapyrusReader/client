import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:papyrus/widgets/input/search_field.dart';
import 'package:papyrus/widgets/library/collection_filter_row.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

import 'catalog_page_harness.dart';

void main() {
  testWidgets('phone search stays in place while loading, showing and clearing results', _stableMobileSearch);
  testWidgets('phone header keeps actions together and embeds search submission', _mobileSearchActions);
  testWidgets('catalog order facets use a checked sort menu and a stable section title', _catalogSortOrder);
  testWidgets('page search and sorting work locally and restore the original catalog order', _localSearchAndSort);
  testWidgets('facet choices and collection View all links navigate to their feeds', _facetNavigation);
  testWidgets('multi-select keeps search and filters available while combining catalog pages', _combinedFormats);
  testWidgets('a local search keeps its query when paging past an empty feed', _pageThroughEmptyFeed);
  testWidgets('Unglue debounces live catalog searches and centers empty results without paging', _unglueSearch);
  testWidgets(
    'typing through a slow search keeps focus and only the latest results',
    _ignoreStaleSearch,
    variant: const TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.android}),
  );
  testWidgets('deleting the query or tapping Clear returns to an unfiltered catalog', _clearSearch);
  testWidgets('search keeps encoded feed and query through pagination, refresh and route history', _restoreSearchRoute);
}

Future<void> _stableMobileSearch(WidgetTester tester) async {
  final results = Completer<http.Response>();
  await CatalogPageHarness.mount(tester, (uri) {
    if (uri.path == '/search') {
      return results.future;
    }
    return feedResponse(
      'Browse',
      navigation: [
        {'title': 'Popular', 'href': '/popular'},
      ],
      links: [
        {'rel': 'search', 'href': '/search{?query}', 'templated': true},
      ],
    );
  });
  tester.view.physicalSize = const Size(375, 667);
  await settleNetwork(tester);
  final header = find.byKey(const Key('catalog-mobile-header'));
  final field = find.byType(TextField);
  final title = find.text('My catalog');
  final original = [header, title, field].map(tester.getRect).toList();
  expect(original.first.height, 64);

  void expectStableHeader() {
    expect([header, title, field].map(tester.getRect), original);
    expect(find.byTooltip('Refresh catalog'), findsOneWidget);
  }

  expectStableHeader();
  await tester.enterText(field, 'sample');
  await tester.tap(find.byTooltip('Search catalog'));
  await settleNetwork(tester);
  expectStableHeader();
  results.complete(feedResponse('Books: sample', publications: [catalogBook()]));
  await settleNetwork(tester);
  expect(find.text('Books: sample'), findsNothing);
  expect(find.text('A book'), findsOneWidget);
  expectStableHeader();
  await chooseView(tester, 'Grid');
  expect(find.byType(SliverGrid), findsOneWidget);
  expectStableHeader();
  await tester.tap(find.byTooltip('Clear search'));
  await settleNetwork(tester);
  expect(find.text('Popular'), findsOneWidget);
  expectStableHeader();
}

Future<void> _mobileSearchActions(WidgetTester tester) async {
  await CatalogPageHarness.mount(
    tester,
    (_) => feedResponse(
      'Pride and Prejudice by Jane Austen',
      publications: [catalogBook()],
      links: [
        {'rel': 'search', 'href': '/search{?query}', 'templated': true},
      ],
    ),
  );

  tester.view.physicalSize = const Size(424, 951);
  await settleNetwork(tester);
  final heading = tester.getRect(find.text('My catalog'));
  final options = tester.getRect(find.byTooltip('Catalog options'));
  expect(options.top, lessThan(heading.bottom));
  for (final action in ['Downloads', 'Edit catalog', 'Catalog home']) {
    expect(find.byTooltip(action), findsNothing);
  }

  expect(find.text('books.test'), findsNothing);
  final header = tester.getRect(find.byKey(const Key('catalog-mobile-header')));
  expect(header.left, 0);
  expect(header.size, const Size(424, 64));
  expect(find.byKey(const Key('catalog-header-divider')), findsNothing);

  final subtitle = tester.getCenter(find.text('Pride and Prejudice by Jane Austen'));
  expect(heading.left, 72);
  expect(header.contains(subtitle), isTrue);

  final field = tester.getRect(find.byType(TextField));
  expect(field.contains(tester.getCenter(find.byTooltip('Search catalog'))), isTrue);
  expect(tester.getCenter(find.byTooltip('Refresh catalog')).dy, closeTo(field.center.dy, 1));
  expect(tester.getTopLeft(find.text('A book')).dy, lessThan(560));
  await tester.tap(find.byTooltip('Catalog options'));
  await tester.pumpAndSettle();
  expect(find.text('Downloads'), findsOneWidget);
  expect(find.text('Grid view'), findsNothing);
  await tester.tap(find.text('Edit'));
  await tester.pumpAndSettle();
  expect(find.text('Edit catalog'), findsOneWidget);
  await tester.tap(find.text('Cancel'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Catalog options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Delete'));
  await tester.pumpAndSettle();
  expect(find.text('Delete catalog'), findsOneWidget);
  await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
  await settleNetwork(tester);
  expect(find.byTooltip('Add catalog'), findsOneWidget);
  expect(find.text('My catalog'), findsNothing);
  expect(tester.takeException(), isNull);
}

Future<void> _catalogSortOrder(WidgetTester tester) async {
  final harness = await CatalogPageHarness.mount(tester, (uri) {
    final popular = uri.queryParameters['order_by'] == 'popular';
    return http.Response(
      '''
    <feed xmlns="http://www.w3.org/2005/Atom" xmlns:opds="http://opds-spec.org/">
      <title>My catalog Software - sorted by ${popular ? 'popular' : 'newest'}</title>
      <link rel="http://opds-spec.org/facet" opds:facetGroup="Order" title="Sorted by popularity"
            opds:activeFacet="$popular" href="?order_by=popular"/>
      <link rel="http://opds-spec.org/facet" opds:facetGroup="Order" title="Sorted by newest"
            opds:activeFacet="${!popular}" href="?order_by=newest"/>
      <entry><title>Example</title><link href="/example"/></entry>
      <entry><title>Other section</title><link href="/other"/></entry>
    </feed>
    ''',
      200,
    );
  });
  final field = tester.getRect(find.byType(TextField));
  await tester.enterText(find.byType(TextField), 'exam');
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
  for (final selected in ['Newest first', 'Most popular']) {
    expect(find.text('Example'), findsOneWidget);
    expect(find.text('Other section'), findsNothing);

    final sortChip = find.widgetWithText(CollectionFilterChip, selected);
    expect(find.widgetWithText(LibraryPageHeader, 'Software'), findsOneWidget);
    expect(sortChip, findsOneWidget);
    expect(tester.getRect(find.byType(TextField)), field);
    await tester.tap(find.byTooltip('Sort catalog'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(BottomSheet, 'Sort catalog'), findsOneWidget);
    final checked = find.widgetWithText(ListTile, selected);
    expect(tester.widget<ListTile>(checked).selected, isTrue);
    expect(find.descendant(of: checked, matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'Most popular'));
    await settleNetwork(tester);
  }
  expect(harness.requests, [
    Uri.parse('https://books.test/feed'),
    Uri.parse('https://books.test/feed?order_by=popular'),
  ]);
  await tester.tap(find.text('Clear all'));
  await settleNetwork(tester);
  expect(find.text('Newest first'), findsOneWidget);
  expect(find.text('Clear all'), findsNothing);
  expect(find.text('exam'), findsOneWidget);
}

Future<void> _sortPageBy(WidgetTester tester, String order) async {
  final row = find.descendant(of: find.byType(CollectionFilterRow), matching: find.byType(Scrollable));
  await tester.scrollUntilVisible(find.byTooltip('Sort this page'), 100, scrollable: row);
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Sort this page'));
  await tester.pumpAndSettle();
  expect(find.widgetWithText(BottomSheet, 'Sort this page'), findsOneWidget);
  await tester.tap(find.widgetWithText(ListTile, order));
  await tester.pumpAndSettle();
}

Future<void> _localSearchAndSort(WidgetTester tester) async {
  final harness = await CatalogPageHarness.mount(
    tester,
    (_) => feedResponse(
      'Books',
      links: [
        {'rel': 'previous', 'href': '/earlier'},
        {'rel': 'next', 'href': '/later'},
      ],
      publications: [
        {
          ...catalogBook(),
          'metadata': {'identifier': 'two', 'title': 'Zebra', 'author': 'Ada'},
        },
        catalogBook(),
      ],
    ),
  );
  tester.view.physicalSize = const Size(375, 667);
  await tester.pumpAndSettle();
  final field = find.byType(TextField);
  final original = tester.getRect(field);
  final zebra = find.text('Zebra');
  final book = find.text('A book');
  bool zebraFirst() => tester.getTopLeft(zebra).dy < tester.getTopLeft(book).dy;

  expect(zebraFirst(), isTrue);
  for (final order in ['By title', 'By author', 'By title', 'Default']) {
    await _sortPageBy(tester, order);
    expect(zebraFirst(), order != 'By title');
  }
  await tester.enterText(field, 'ADA');
  await tester.pump();
  expect(book, findsOneWidget);
  await tester.pump(SearchField.debounce);
  expect(zebra, findsOneWidget);
  expect(book, findsNothing);
  await tester.enterText(field, 'missing');
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
  expect(find.text('No books found'), findsOneWidget);
  expect(find.text('No books on this page match “missing”.'), findsOneWidget);

  for (final action in ['Previous page', 'Next page']) {
    expect(find.byTooltip(action), findsOneWidget);
  }
  await tester.tap(find.byTooltip('Clear search'));
  await tester.pumpAndSettle();
  expect(zebraFirst(), isTrue);
  expect(tester.getRect(field), original);

  await _sortPageBy(tester, 'By title');
  await tester.ensureVisible(find.text('Clear all'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Clear all'));
  await tester.pumpAndSettle();
  expect(find.text('List'), findsOneWidget);
  expect(zebraFirst(), isTrue);
  expect(find.text('Default'), findsOneWidget);
  expect(find.text('Clear all'), findsNothing);

  await chooseView(tester, 'Grid');
  final firstColumn = tester.getTopLeft(zebra).dx;
  expect(firstColumn, lessThan(tester.getTopLeft(book).dx));
  await _sortPageBy(tester, 'By author');
  expect(find.text('Clear all'), findsOneWidget);
  expect(harness.requests, hasLength(1));
}

Future<void> _facetNavigation(WidgetTester tester) async {
  final harness = await CatalogPageHarness.mount(tester, _collectionFeed);

  expect(find.byType(CollectionFilterChip), findsNWidgets(4));
  for (final label in ['Format', 'Language']) {
    expect(find.widgetWithText(CollectionFilterChip, label), findsOneWidget);
  }
  expect(find.text('English'), findsNothing);
  await tester.tap(find.byTooltip('Sort catalog'));
  await tester.pumpAndSettle();
  expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  await tester.tap(find.widgetWithText(ListTile, 'Newest first'));
  await tester.pumpAndSettle();
  expect(find.text('Featured'), findsOneWidget);
  await tester.tap(find.text('Language'));
  await tester.pumpAndSettle();
  expect(find.widgetWithText(BottomSheet, 'Language'), findsOneWidget);
  await tester.tap(find.text('English'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Apply'));
  await settleNetwork(tester);
  expect(harness.requests.last, Uri.parse('https://books.test/filtered?language=en'));
  expect(find.text('Filtered books'), findsOneWidget);
  final selected = find.widgetWithText(CollectionFilterChip, 'English');
  expect(selected, findsOneWidget);
  expect(find.text('Clear all'), findsOneWidget);

  for (final unavailable in [find.text('Format'), find.byTooltip('Sort catalog')]) {
    expect(unavailable, findsNothing);
  }
  await tester.tap(find.byTooltip('Back'));
  await settleNetwork(tester);
  expect(find.text('Browse books'), findsOneWidget);
  await tester.tap(find.text('View all'));
  await settleNetwork(tester);
  expect(find.text('Full collection'), findsOneWidget);
  expect(harness.requests.last, Uri.parse('https://books.test/collection'));
  expect(tester.takeException(), isNull);
}

Future<void> _combinedFormats(WidgetTester tester) async {
  final formats = _FormatFeeds();
  final harness = await CatalogPageHarness.mount(tester, formats.respond);
  final search = find.byType(TextField);
  final filters = find.byType(CollectionFilterRow);
  await tester.enterText(search, 'book');
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pumpAndSettle();
  final searchBounds = tester.getRect(search);
  final filterBounds = tester.getRect(filters);

  void expectStableControls() {
    expect(tester.getRect(search), searchBounds);
    expect(tester.getRect(filters), filterBounds);
    expect(tester.widget<TextField>(search).controller!.text, 'book');
  }

  await tester.tap(find.text('Format'));
  await tester.pumpAndSettle();
  for (final format in ['PDF', 'EPUB']) {
    await tester.tap(find.widgetWithText(CheckboxListTile, format));
    await tester.pumpAndSettle();
  }
  expect(harness.requests, hasLength(1));
  await tester.tap(find.text('Apply'));
  await settleNetwork(tester);
  expect(harness.requests.map((uri) => uri.path), ['/feed', '/pdf', '/epub']);
  expectStableControls();
  expect(find.text('A book'), findsNothing);
  expect(find.byType(AppCircularProgressIndicator), findsWidgets);

  formats.complete();
  await settleNetwork(tester);
  expectStableControls();
  expect(find.text('A book'), findsOneWidget);
  expect(find.text('Second book'), findsOneWidget);
  expect(find.text('Unrelated'), findsNothing);
  await tester.tap(find.byTooltip('Next page'));
  await settleNetwork(tester);
  void expectSecondPage() {
    expect(find.text('Page 2'), findsOneWidget);
    expect(find.text('Format (2)'), findsOneWidget);
    expect(find.text('Second book'), findsNothing);
  }

  expect(harness.requests.last.path, '/more');
  expectSecondPage();
  final sharedPage = harness.router.routeInformationProvider.value.uri;
  harness.router.go('/library/catalogs');
  await settleNetwork(tester);
  harness.router.go(sharedPage.toString());
  await settleNetwork(tester);
  expectSecondPage();
  expect(tester.widget<TextField>(search).controller!.text, 'book');
  await tester.tap(find.byTooltip('Previous page'));
  await settleNetwork(tester);
  expect(find.text('Second book'), findsOneWidget);
  expect(tester.widget<TextField>(search).controller!.text, 'book');
  await tester.tap(find.byTooltip('Filter by format'));
  await tester.pumpAndSettle();
  expect(tester.widgetList<Checkbox>(find.byType(Checkbox)).where((box) => box.value!), hasLength(2));
  await tester.tap(find.text('Cancel'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Clear all'));
  await settleNetwork(tester);
  expect(find.text('Format'), findsOneWidget);
  expect(find.text('Second book'), findsNothing);
}

Future<void> _unglueSearch(WidgetTester tester) async {
  final harness = await CatalogPageHarness.mount(
    tester,
    (uri) => http.Response('''
    <feed xmlns="http://www.w3.org/2005/Atom">
      <title>Books</title>
      <link rel="previous" href="?page=1"/>
      <link rel="next" href="?page=3"/>
      ${uri.path.endsWith('/s.missing/') ? '<totalResults xmlns="http://a9.com/-/spec/opensearch/1.1/">0</totalResults>' : '''
        <entry>
          <title>${uri.path.contains('s.math') ? 'Algebra' : 'Warbreaker'}</title>
          <link rel="http://opds-spec.org/acquisition" href="book.epub" type="application/epub+zip"/>
        </entry>'''}
    </feed>''', 200),
    initialLocation: '/library/catalogs/builtin-unglue?feed=https://unglue.it/api/opds/all/?page=2',
  );
  tester.view.physicalSize = const Size(375, 667);
  final field = find.byType(TextField);
  await tester.enterText(field, 'mat');
  await tester.pump(const Duration(milliseconds: 200));
  await tester.enterText(field, 'math');
  await tester.pump(const Duration(milliseconds: 200));
  expect(find.text('Warbreaker'), findsOneWidget);
  expect(harness.requests, hasLength(1));

  await tester.pump(SearchField.debounce);
  await settleNetwork(tester);
  expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);
  expect(harness.requests, hasLength(2));
  expect(harness.requests.last.toString(), 'https://unglue.it/api/opds/s.math/');
  expect(find.text('Algebra'), findsOneWidget);
  expect(find.byTooltip('Next page'), findsOneWidget);

  tester.testTextInput.enterText('missing');
  await tester.pump(SearchField.debounce);
  await settleNetwork(tester);
  expect(find.text('No books found'), findsOneWidget);
  expect(find.text('No books in this catalog match “missing”.'), findsOneWidget);
  expect(find.byTooltip('Previous page'), findsNothing);
  expect(find.byTooltip('Next page'), findsNothing);
  final resultsTop = tester.getBottomLeft(find.byType(CollectionFilterRow)).dy;
  expect(tester.getCenter(find.byIcon(Icons.search_off)).dy, greaterThan(resultsTop + 100));
  expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);
  await tester.binding.handlePopRoute();
  await settleNetwork(tester);
  expect(find.text('Warbreaker'), findsOneWidget);
  expect(tester.widget<TextField>(field).controller!.text, isEmpty);
}

Future<void> _ignoreStaleSearch(WidgetTester tester) async {
  final slow = Completer<http.Response>();
  final harness = await CatalogPageHarness.mount(tester, (uri) {
    final query = uri.queryParameters['query'];

    if (query == 'fly') {
      return slow.future;
    }

    return feedResponse(
      query ?? 'Home',
      links: [
        {'rel': 'search', 'href': '/search{?query}', 'templated': true},
      ],
    );
  });

  final field = find.byType(TextField);
  TextEditingValue input() => tester.widget<TextField>(field).controller!.value;
  await tester.enterText(field, 'f');
  final editable = find.byType(EditableText);
  final editor = tester.state(editable);
  final focus = tester.widget<EditableText>(editable).focusNode;
  final changes = <bool>[];
  focus.addListener(() => changes.add(focus.hasFocus));

  void expectSameEditor() {
    expect(tester.state(editable), same(editor));
    expect(focus.hasPrimaryFocus, isTrue);
    expect(changes, isEmpty);
    expect(tester.testTextInput.isVisible, isTrue);
  }

  tester.testTextInput.enterText('fl');
  tester.testTextInput.enterText('fly');
  await tester.pump(SearchField.debounce);
  await settleNetwork(tester);
  expect(harness.requests.last.queryParameters['query'], 'fly');
  expectSameEditor();
  final value = input();
  expect(value.selection, const TextSelection.collapsed(offset: 3));
  tester.testTextInput.updateEditingValue(value.replaced(value.selection, 'ing'));
  await tester.pump(SearchField.debounce);
  await settleNetwork(tester);
  expect(harness.requests.last.queryParameters['query'], 'flying');
  slow.complete(feedResponse('Stale results'));
  await settleNetwork(tester);
  expect(find.text('Stale results'), findsNothing);
  expect(input().selection, const TextSelection.collapsed(offset: 6));
  expect(harness.router.routeInformationProvider.value.uri.queryParameters['q'], 'flying');
  expectSameEditor();
  tester.testTextInput.enterText('unfinished');
  await tester.pump();
  await tester.tap(find.byTooltip('Clear search'));
  await settleNetwork(tester);
  await tester.pump(SearchField.debounce);
  expect(harness.requests.where((uri) => uri.path == '/search'), hasLength(2));
  expectSameEditor();
  expect(input().text, isEmpty);

  tester.testTextInput.enterText('again');
  await tester.pump(SearchField.debounce);
  await settleNetwork(tester);
  expectSameEditor();
  tester.testTextInput.enterText('');
  await settleNetwork(tester);
  expectSameEditor();
  expect(harness.requests.last.path, '/feed');
}

Future<void> _clearSearch(WidgetTester tester) async {
  final harness = await CatalogPageHarness.mount(tester, (uri) {
    if (uri.path == '/search') {
      return feedResponse(
        'Books: dobay',
        publications: [catalogBook()],
        links: [
          {'rel': 'next', 'href': '/search?query=dobay&page=2'},
        ],
      );
    }

    return feedResponse(
      'Browse',
      links: [
        {'rel': 'search', 'href': '/search{?query}', 'templated': true},
      ],
    );
  });

  final field = find.byType(TextField);
  for (final clearButton in [false, true]) {
    await tester.enterText(field, 'dobay');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settleNetwork(tester);
    expect(find.text('Books: dobay'), findsOneWidget);

    if (clearButton) {
      await tester.tap(find.byTooltip('Next page'));
      await settleNetwork(tester);
      await tester.tap(find.byTooltip('Clear search'));
    } else {
      await tester.enterText(field, '');
    }
    await settleNetwork(tester);
    expect(find.text('Browse'), findsNothing);
    expect(find.text('My catalog'), findsOneWidget);
    expect(find.text('Books: dobay'), findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(harness.router.routeInformationProvider.value.uri.toString(), '/library/catalogs/one');
    expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);
  }

  await tester.tap(find.byTooltip('Back'));
  await settleNetwork(tester);
  expect(harness.router.routeInformationProvider.value.uri.path, '/library/catalogs');
}

Future<void> _restoreSearchRoute(WidgetTester tester) async {
  const query = 'tea & coffee/ž';
  final searchUri = Uri.https('books.test', '/search', {'query': query});
  final pageTwoUri = searchUri.replace(queryParameters: {'query': query, 'page': '2'});

  final harness = await CatalogPageHarness.mount(tester, (uri) {
    if (uri.path == '/search') {
      final pageTwo = uri.queryParameters['page'] == '2';

      return feedResponse(
        pageTwo ? 'Search page two' : 'Search results',
        publications: pageTwo ? [] : [catalogBook()],
        links: [
          {'rel': pageTwo ? 'previous' : 'next', 'href': (pageTwo ? searchUri : pageTwoUri).toString()},
        ],
      );
    }

    return feedResponse(
      'Catalog home feed',
      links: [
        {'rel': 'search', 'href': 'https://books.test/search{?query}', 'templated': true},
      ],
    );
  });

  final homeRoute = harness.router.routeInformationProvider.value.uri;
  await tester.enterText(find.byType(TextField), query);
  await tester.tap(find.byTooltip('Search catalog'));
  await settleNetwork(tester);
  expect(find.text('Search results'), findsOneWidget);
  final searchRoute = harness.router.routeInformationProvider.value.uri;
  expect(searchRoute.queryParameters['q'], query);
  final encodedFeed = Uri.parse(searchRoute.queryParameters['feed']!);
  expect(encodedFeed.queryParameters, {'query': query});
  expect(harness.requests.last.queryParameters, {'query': query});
  await tester.tap(find.byTooltip('Next page'));
  await settleNetwork(tester);
  expect(find.text('Search page two'), findsOneWidget);
  expect(find.text('No books on this page match “$query”.'), findsOneWidget);
  expect(harness.router.routeInformationProvider.value.uri.queryParameters['q'], query);
  await tester.tap(find.byTooltip('Previous page'));
  await settleNetwork(tester);
  expect(find.text('Search results'), findsOneWidget);
  final requestsBeforeRefresh = harness.requests.length;
  await tester.tap(find.byTooltip('Refresh catalog'));
  await settleNetwork(tester);
  expect(harness.requests.length, requestsBeforeRefresh + 1);
  expect(harness.requests.last.queryParameters, {'query': query});
  expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, query);

  // The browser delivers history entries through the route information provider.
  await harness.router.routeInformationProvider.didPushRouteInformation(RouteInformation(uri: homeRoute));
  await settleNetwork(tester);
  expect(find.text('Catalog home feed'), findsOneWidget);
  expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
  await harness.router.routeInformationProvider.didPushRouteInformation(RouteInformation(uri: searchRoute));
  await settleNetwork(tester);
  expect(find.text('Search results'), findsOneWidget);
  expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, query);
  expect(harness.requests.last.queryParameters, {'query': query});
  expect(tester.takeException(), isNull);
}

Future<void> _pageThroughEmptyFeed(WidgetTester tester) async {
  final harness = await CatalogPageHarness.mount(
    tester,
    (uri) => feedResponse(
      'Books',
      publications: switch (uri.path) {
        '/feed' => [catalogBook()],
        '/empty' => [],
        _ => [
          {
            ...catalogBook(),
            'metadata': {'title': 'Zebra', 'identifier': 'two'},
          },
        ],
      },
      links: [
        if (uri.path != '/feed') {'rel': 'previous', 'href': uri.path == '/last' ? '/empty' : '/feed'},
        if (uri.path != '/last') {'rel': 'next', 'href': uri.path == '/feed' ? '/empty' : '/last'},
      ],
    ),
  );
  tester.view.physicalSize = const Size(375, 667);
  final field = find.byType(TextField);
  await tester.enterText(field, 'zebra');
  await tester.pump(SearchField.debounce);

  Future<void> turn(String direction) async {
    await tester.tap(find.byTooltip('$direction page'));
    await settleNetwork(tester);
    expect(tester.widget<TextField>(field).controller!.text, 'zebra');
  }

  final noMatches = find.text('No books on this page match “zebra”.');
  expect(noMatches, findsOneWidget);
  await turn('Next');
  expect(noMatches, findsOneWidget);
  await turn('Next');
  expect(find.text('Zebra'), findsOneWidget);
  await turn('Previous');
  await turn('Previous');
  expect(harness.requests.map((uri) => uri.path), ['/feed', '/empty', '/last', '/empty', '/feed']);
  expect(noMatches, findsOneWidget);
}

http.Response _collectionFeed(Uri uri) {
  if (uri.path == '/filtered') {
    return feedResponse('Filtered books');
  }

  if (uri.path == '/collection') {
    return feedResponse('Full collection');
  }

  return http.Response(
    jsonEncode({
      'metadata': {'title': 'Browse books'},
      'facets': [
        {
          'metadata': {'title': 'Sort by'},
          'links': [
            {
              'title': 'Newest',
              'href': '/new',
              'properties': {'activeFacet': true},
            },
            {'title': 'Oldest', 'href': '/old'},
          ],
        },
        {
          'metadata': {'title': 'Language'},
          'links': [
            {'title': 'English', 'href': '/filtered?language=en'},
          ],
        },
        {
          'metadata': {'title': 'Format'},
          'links': [
            {'title': 'EPUB', 'href': '/epub'},
          ],
        },
      ],
      'groups': [
        {
          'metadata': {'title': 'Featured'},
          'publications': [catalogBook()],
          'links': [
            {'rel': 'collection', 'href': '/collection'},
          ],
        },
      ],
    }),
    200,
  );
}

class _FormatFeeds {
  final epub = Completer<http.Response>();
  final pdf = Completer<http.Response>();

  FutureOr<http.Response> respond(Uri uri) {
    if (uri.path == '/more') {
      return feedResponse('More books', publications: [catalogBook()]);
    }
    if (uri.path == '/pdf') {
      return pdf.future;
    }
    if (uri.path == '/epub') {
      return epub.future;
    }
    return http.Response(
      jsonEncode({
        'metadata': {'title': 'Books'},
        'publications': [catalogBook()],
        'facets': [
          {
            'metadata': {'title': 'Format'},
            'links': [
              {'title': 'PDF', 'href': '/pdf'},
              {'title': 'EPUB', 'href': '/epub'},
            ],
          },
        ],
      }),
      200,
    );
  }

  void complete() {
    epub.complete(
      feedResponse(
        'EPUB',
        publications: [catalogBook()],
        links: [
          {'rel': 'next', 'href': '/more'},
        ],
      ),
    );
    pdf.complete(
      feedResponse(
        'PDF',
        publications: [
          catalogBook(),
          {
            ...catalogBook(),
            'metadata': {'identifier': 'two', 'title': 'Second book'},
          },
          {
            ...catalogBook(),
            'metadata': {'identifier': 'three', 'title': 'Unrelated'},
          },
        ],
      ),
    );
  }
}
