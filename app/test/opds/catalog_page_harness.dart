import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:papyrus/opds/opds_catalog_store.dart';
import 'package:papyrus/opds/opds_catalogs.dart';
import 'package:papyrus/opds/opds_downloads.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/opds/opds_resource_cache.dart';
import 'package:papyrus/pages/catalog_book_page.dart';
import 'package:papyrus/pages/catalogs_page.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalog_store_test.dart' show MemorySecrets;
import 'relay_fixture_client.dart';

class WidgetCatalogStore extends OpdsCatalogStore {
  WidgetCatalogStore(super.prefs) : super(secrets: MemorySecrets());
  String? saveFailure;
  String? removeFailure;
  String? loadFailure;

  @override
  List<OpdsCatalog> available(String scope) {
    if (loadFailure != null) {
      throw OpdsException(loadFailure!);
    }

    return super.available(scope);
  }

  @override
  Future<void> save(String scope, OpdsCatalog catalog, {OpdsCredentials? credentials, bool clearCredentials = false}) {
    if (saveFailure != null) {
      throw OpdsException(saveFailure!);
    }

    return super.save(scope, catalog, credentials: credentials, clearCredentials: clearCredentials);
  }

  @override
  Future<void> remove(String scope, String id) {
    if (removeFailure != null) {
      throw OpdsException(removeFailure!);
    }

    return super.remove(scope, id);
  }
}

class CatalogPageHarness {
  CatalogPageHarness(this.store, this.catalogs);
  final WidgetCatalogStore store;
  final OpdsCatalogs catalogs;
  final requests = <Uri>[];
  int importAttempts = 0;
  late final OpdsDownloads downloads;
  late final GoRouter router;

  static Future<CatalogPageHarness> mount(
    WidgetTester tester,
    FutureOr<http.Response> Function(Uri uri) respond, {
    String initialLocation = '/library/catalogs/one',
    bool seedCatalog = true,
    Future<void> Function(OpdsResourceCache cache, OpdsCatalog catalog)? prepareCache,
  }) async {
    final previousUrlReflection = GoRouter.optionURLReflectsImperativeAPIs;
    GoRouter.optionURLReflectsImperativeAPIs = true;
    addTearDown(() => GoRouter.optionURLReflectsImperativeAPIs = previousUrlReflection);
    tester.view.physicalSize = const Size(1100, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final preferences = PreferencesProvider(prefs);
    addTearDown(preferences.dispose);
    final store = WidgetCatalogStore(prefs);

    if (seedCatalog) {
      await store.save(
        'local--guest',
        OpdsCatalog(id: 'one', name: 'My catalog', uri: Uri.parse('https://books.test/feed')),
      );
    }

    final cache = prepareCache == null ? null : OpdsResourceCache(prefs);
    final catalogs = OpdsCatalogs(store, cache: cache, preferences: preferences)..setScope('local--guest');

    if (cache != null) {
      await prepareCache!(cache, catalogs.find('one')!);
    }

    final harness = CatalogPageHarness(store, catalogs);

    final gateway = OpdsHttpClient(
      cache: cache,
      clientFactory: () => MockRelayClient((request) async {
        harness.requests.add(request.url);
        return respond(request.url);
      }),
    );

    harness.downloads = OpdsDownloads(
      httpClient: gateway,
      captureImport: () {
        harness.importAttempts++;
        throw StateError('This widget test must not start an import');
      },
    );

    harness.router = GoRouter(
      initialLocation: initialLocation,
      routes: [
        GoRoute(
          path: '/library/catalogs',
          builder: (_, _) => const CatalogsPage(),
          routes: [
            GoRoute(
              path: ':catalogId',
              builder: (_, state) => CatalogsPage.fromRoute(state),
              routes: [catalogBookRoute()],
            ),
          ],
        ),
      ],
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => LibraryProvider(preferences: preferences)),
          ChangeNotifierProvider.value(value: catalogs),
          ChangeNotifierProvider.value(value: harness.downloads),
          Provider.value(value: gateway),
        ],
        child: MaterialApp.router(
          theme: AppTheme.eink,
          routerConfig: harness.router,
          builder: (_, child) => AppMotionScope(reduceAnimations: true, child: Scaffold(body: child!)),
        ),
      ),
    );

    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      harness.router.dispose();
      harness.catalogs.dispose();
      harness.downloads.dispose();
    });

    await settleNetwork(tester);
    return harness;
  }
}

Future<void> settleNetwork(WidgetTester tester) async {
  // A deep link loads its source feed and then its publication document.
  for (var hop = 0; hop < 3; hop++) {
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }

  await tester.pumpAndSettle();
}

Future<void> chooseView(WidgetTester tester, String mode) async {
  await tester.tap(find.byTooltip('Change view mode'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(mode).last);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Done'));
  await tester.pumpAndSettle();
}

http.Response feedResponse(
  String title, {
  List<Map<String, dynamic>> publications = const [],
  List<Map<String, dynamic>> navigation = const [],
  List<Map<String, dynamic>> links = const [],
}) => http.Response(
  jsonEncode({
    'metadata': {'title': title},
    'publications': publications,
    'navigation': navigation,
    'links': links,
  }),
  200,
  headers: {'content-type': 'application/opds+json; charset=utf-8'},
);

Map<String, dynamic> catalogBook() => {
  'metadata': {'identifier': 'book-one', 'title': 'A book', 'author': 'An author'},
  'links': [
    {'rel': 'download', 'href': '/book.epub', 'type': 'application/epub+zip'},
  ],
};
