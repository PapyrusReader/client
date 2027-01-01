import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/opds/opds_catalog_store.dart';
import 'package:papyrus/opds/opds_catalogs.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/providers/sidebar_provider.dart';
import 'package:papyrus/widgets/shell/adaptive_app_shell.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:provider/provider.dart';

import '../helpers/test_helpers.dart';
import '../auth/pending_verification_test.dart' as verification;
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/acquisition/acquisition_models.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/auth/auth_models.dart';
import 'package:papyrus/auth/auth_repository.dart';
import 'package:papyrus/auth/papyrus_api_config.dart';
import 'package:papyrus/auth/token_store.dart';
import 'package:papyrus/config/app_router.dart';
import 'package:papyrus/updates/update_controller.dart';
import 'package:papyrus/pages/login_page.dart';
import 'package:papyrus/pages/welcome_page.dart';
import 'package:papyrus/providers/acquisition_availability_provider.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MemoryRefreshTokenStorage implements RefreshTokenStorage {
  String? value;

  @override
  Future<void> delete() async {
    value = null;
  }

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String refreshToken) async {
    value = refreshToken;
  }
}

class FakeAuthRepository extends AuthRepository {
  FakeAuthRepository()
    : super(
        apiClient: AuthApiClient(config: PapyrusApiConfig(serverBaseUri: Uri.parse('http://server.test'))),
        tokenStore: TokenStore(MemoryRefreshTokenStorage()),
      );

  AuthTokens? bootstrapResult;
  Completer<void>? bootstrapGate;

  @override
  Future<AuthTokens> login({
    required String email,
    required String password,
    required String clientType,
    String? deviceLabel,
  }) async => _tokens();

  @override
  Future<AuthTokens?> bootstrap() async {
    await bootstrapGate?.future;
    return bootstrapResult;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('a second factor is a sign-in page and Back discards the challenge', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 900);
    addTearDown(tester.view.reset);
    final prefs = await SharedPreferences.getInstance();
    final repository = verification.repository((request) async {
      if (request.url.path.endsWith('/two-factor/login')) {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['challenge'], 'challenge');
        if (body['code'] == 'recovery') {
          return verification.response({
            'error': {'code': 'INVALID_RECOVERY_CODE', 'message': 'Use an unused code.'},
          }, 400);
        }

        if (body['code'] == '654321') {
          return verification.response({
            'error': {'code': 'UNAVAILABLE', 'message': 'Try a new code.'},
          }, 503);
        }
        expect(body['code'], '123456');
        return verification.response({
          'error': {'code': 'INVALID_AUTHENTICATOR_CODE', 'message': 'Try a new code.'},
        }, 400);
      }
      expect(request.url.path, endsWith('/auth/login'));
      return verification.response({
        'error': {
          'code': 'TWO_FACTOR_REQUIRED',
          'message': 'Enter code',
          'details': {'challenge': 'challenge'},
        },
      }, 403);
    });
    final auth = AuthProvider(prefs, repository: repository, bootstrapOnCreate: false);
    await auth.bootstrap();
    final appRouter = await _buildRouter(authProvider: auth, prefs: prefs);

    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      appRouter.router.dispose();
      auth.dispose();
      appRouter.preferencesProvider.dispose();
      appRouter.syncSettingsProvider.dispose();
      appRouter.acquisitionAvailabilityProvider.dispose();
    });

    appRouter.router.go('/login/two-factor');
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: auth,
        child: MaterialApp.router(theme: AppTheme.dark, routerConfig: appRouter.router),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LoginPage), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextFormField, 'Email address'), 'reader@example.com');
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'password');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(appRouter.router.routeInformationProvider.value.uri.path, '/login/two-factor');
    await tester.enterText(find.byType(TextField), '123456');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    TextField field() => tester.widget<TextField>(find.byType(TextField));
    expect(field().decoration!.errorText, 'Try a new code.');
    expect(field().focusNode!.hasFocus, isTrue);
    expect(find.text('Try a new code.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '654321');
    await tester.pumpAndSettle();
    expect(field().decoration!.errorText, isNull);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(field().controller!.text, '654321');
    expect(field().decoration!.errorText, isNull);
    expect(find.text('Try a new code.'), findsOneWidget);
    await tester.tap(find.text('Use a recovery code'));
    await tester.pumpAndSettle();
    expect(find.text('Recovery code'), findsOneWidget);
    expect(find.text('Try a new code.'), findsNothing);
    await tester.enterText(find.byType(TextField), 'recovery');
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(field().decoration!.errorText, 'Use an unused code.');
    await tester.tap(find.text('Use an authenticator code'));
    await tester.pumpAndSettle();
    expect(find.text('Use an unused code.'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(auth.needsFactor, isFalse);
    expect(find.text('reader@example.com'), findsOneWidget);
    expect(find.text('password'), findsNothing);
  });

  for (final (entry, firstPath, next, secondPath) in [
    ('Sign in', '/login', 'Sign up', '/register'),
    ('Create an account', '/register', 'Sign in', '/login'),
    ('Sign in', '/login', 'Forgot password?', '/forgot-password'),
  ]) {
    testWidgets('Back from $secondPath restores $firstPath before the landing page', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 1000);
      addTearDown(tester.view.reset);
      final prefs = await SharedPreferences.getInstance();
      final auth = AuthProvider(prefs, repository: FakeAuthRepository(), bootstrapOnCreate: false);
      await auth.bootstrap();
      final appRouter = await _buildRouter(authProvider: auth, prefs: prefs);

      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        appRouter.router.dispose();
        auth.dispose();
        appRouter.preferencesProvider.dispose();
        appRouter.syncSettingsProvider.dispose();
        appRouter.acquisitionAvailabilityProvider.dispose();
      });

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: auth,
          child: MaterialApp.router(theme: AppTheme.dark, routerConfig: appRouter.router),
        ),
      );

      await tester.pumpAndSettle();
      await tester.tap(find.text(entry));
      await tester.pumpAndSettle();
      expect(appRouter.router.routeInformationProvider.value.uri.path, firstPath);
      await tester.enterText(find.widgetWithText(TextFormField, 'Email address'), 'reader@example.com');
      await tester.ensureVisible(find.text(next));
      await tester.tap(find.text(next));
      await tester.pumpAndSettle();
      expect(appRouter.router.routeInformationProvider.value.uri.path, secondPath);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(appRouter.router.routeInformationProvider.value.uri.path, firstPath);
      expect(find.text('reader@example.com'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(appRouter.router.routeInformationProvider.value.uri.path, '/');
      expect(find.byType(WelcomePage), findsOneWidget);
      expect(appRouter.router.canPop(), isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  for (final signedIn in [true, false]) {
    for (final destination in ['/', '/login', '/library/books?view=list']) {
      testWidgets('defers $destination until ${signedIn ? 'signed-in' : 'signed-out'} session restore finishes', (
        tester,
      ) async {
        final prefs = await SharedPreferences.getInstance();

        final repository = FakeAuthRepository()
          ..bootstrapGate = Completer<void>()
          ..bootstrapResult = signedIn ? _tokens() : null;

        final auth = AuthProvider(prefs, repository: repository);
        final appRouter = await _buildRouter(authProvider: auth, prefs: prefs);
        final store = createTestDataStore(books: [], shelves: []);
        final library = LibraryProvider();
        final sidebar = SidebarProvider();
        final catalogs = OpdsCatalogs(OpdsCatalogStore(prefs))..setScope('test');

        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          appRouter.router.dispose();
          auth.dispose();
          appRouter.preferencesProvider.dispose();
          appRouter.syncSettingsProvider.dispose();
          appRouter.acquisitionAvailabilityProvider.dispose();
          store.dispose();
          library.dispose();
          sidebar.dispose();
          catalogs.dispose();
        });

        appRouter.router.go(destination);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: auth),
              ChangeNotifierProvider.value(value: store),
              ChangeNotifierProvider.value(value: library),
              ChangeNotifierProvider.value(value: sidebar),
              ChangeNotifierProvider.value(value: catalogs),
            ],
            child: MaterialApp.router(theme: AppTheme.dark, routerConfig: appRouter.router),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Papyrus'), findsOneWidget);
        expect(find.bySemanticsLabel('Loading Papyrus'), findsOneWidget);
        expect(find.byType(LoginPage), findsNothing);
        expect(find.byType(WelcomePage), findsNothing);
        expect(find.byType(AdaptiveAppShell), findsNothing);
        repository.bootstrapGate!.complete();
        await tester.pumpAndSettle();
        expect(find.bySemanticsLabel('Loading Papyrus'), findsNothing);

        if (signedIn) {
          expect(find.byType(AdaptiveAppShell), findsOneWidget);
          expect(find.byType(LoginPage), findsNothing);
          expect(appRouter.router.routeInformationProvider.value.uri.path, '/library/books');

          if (destination.contains('?')) {
            expect(appRouter.router.routeInformationProvider.value.uri.query, 'view=list');
          }
        } else {
          expect(find.byType(AdaptiveAppShell), findsNothing);
          expect(appRouter.router.routeInformationProvider.value.uri.path, destination == '/login' ? '/login' : '/');
        }

        expect(tester.takeException(), isNull);
      });
    }
  }

  test('startup preserves callback and reset-link parameters', () async {
    final prefs = await SharedPreferences.getInstance();
    final auth = AuthProvider(prefs, repository: FakeAuthRepository(), bootstrapOnCreate: false);
    final appRouter = await _buildRouter(authProvider: auth, prefs: prefs);

    final destinations = ['/auth/callback?code=a%2Bb&state=123', '/reset-password?token=a%2Fb#section'];
    final startups = {for (final destination in destinations) destination: appRouter.redirectForPath(destination)!};
    await auth.bootstrap();

    for (final MapEntry(key: destination, value: startup) in startups.entries) {
      expect(Uri.parse(startup).queryParameters['from'], destination);
      expect(appRouter.redirectForPath(startup), destination);
    }

    expect(appRouter.redirectForPath('/startup?from=https%3A%2F%2Fother.test'), '/');
    expect(appRouter.redirectForPath('/startup?from=%2Fstartup'), '/');
    auth.dispose();
    appRouter.preferencesProvider.dispose();
    appRouter.syncSettingsProvider.dispose();
    appRouter.acquisitionAvailabilityProvider.dispose();
  });

  for (final width in [400.0, 1200.0]) {
    for (final offline in [true, false]) {
      testWidgets('${offline ? 'continue offline' : 'login'} enters the app without a transition at $width', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 1000);
        addTearDown(tester.view.reset);
        final prefs = await SharedPreferences.getInstance();
        final auth = AuthProvider(prefs, repository: FakeAuthRepository(), bootstrapOnCreate: false);
        await auth.bootstrap();
        final preferences = PreferencesProvider(prefs);
        final sync = _syncSettings(prefs);

        final availability = AcquisitionAvailabilityProvider(
          loadCapabilities: (_) async => const AcquisitionCapabilities(
            enabled: false,
            endpointKinds: [],
            indexerKinds: [],
            downloadClientKinds: [],
            arrKinds: [],
            arrCommands: {},
          ),
        );

        final appRouter = AppRouter(
          updateController: _updates(prefs),
          authProvider: auth,
          preferencesProvider: preferences,
          syncSettingsProvider: sync,
          acquisitionAvailabilityProvider: availability,
        );

        final store = createTestDataStore(books: [], shelves: []);
        final library = LibraryProvider();
        final sidebar = SidebarProvider();
        final catalogs = OpdsCatalogs(OpdsCatalogStore(prefs))..setScope('guest');

        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          appRouter.router.dispose();
          auth.dispose();
          preferences.dispose();
          sync.dispose();
          availability.dispose();
          store.dispose();
          library.dispose();
          sidebar.dispose();
          catalogs.dispose();
        });

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: auth),
              ChangeNotifierProvider.value(value: store),
              ChangeNotifierProvider.value(value: library),
              ChangeNotifierProvider.value(value: sidebar),
              ChangeNotifierProvider.value(value: catalogs),
            ],
            child: MaterialApp.router(theme: AppTheme.dark, routerConfig: appRouter.router),
          ),
        );

        await tester.pumpAndSettle();
        expect(appRouter.rootNavigatorKey.currentState!.widget.pages, everyElement(isA<NoTransitionPage>()));

        if (offline) {
          await tester.tap(find.text('Continue offline'));
        } else {
          await tester.tap(find.text('Sign in'));
          await tester.pumpAndSettle();
          await tester.enterText(find.widgetWithText(TextFormField, 'Email address'), 'reader@example.com');
          await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'SecureP@ss123');
          await tester.tap(find.text('Continue'));
        }

        await tester.pumpAndSettle();
        expect(appRouter.router.routeInformationProvider.value.uri.path, '/library/books');
        expect(find.byType(AdaptiveAppShell), findsOneWidget);
        expect(appRouter.rootNavigatorKey.currentState!.widget.pages, everyElement(isA<NoTransitionPage>()));
        final shellRoute = ModalRoute.of(tester.element(find.byType(AdaptiveAppShell)))! as TransitionRoute<dynamic>;
        expect(shellRoute.transitionDuration, Duration.zero);
        expect(shellRoute.reverseTransitionDuration, Duration.zero);
        expect(auth.isOfflineMode, offline);
        expect(appRouter.router.canPop(), isFalse, reason: 'Books is the library landing page.');
        expect(auth.isSignedIn, !offline);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('registration redirects to guidance without installing an account or changing guest ownership', (
    tester,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final storage = verification.MemoryStorage();
    final repository = verification.repository(
      (_) async => verification.response({
        'status': 'verification_required',
        'email': 'reader@example.com',
        'message': 'Check email',
        'resend_after': 60,
      }, 201),
      storage: storage,
    );
    final auth = AuthProvider(prefs, repository: repository, bootstrapOnCreate: false);
    await auth.bootstrap();
    final appRouter = await _buildRouter(authProvider: auth, prefs: prefs);
    appRouter.router.go('/register');
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: auth,
        child: MaterialApp.router(routerConfig: appRouter.router, theme: AppTheme.light),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Display name'), 'Reader');
    await tester.enterText(find.widgetWithText(TextFormField, 'Email address'), 'reader@example.com');
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'valid-password');
    await tester.enterText(find.widgetWithText(TextFormField, 'Confirm password'), 'valid-password');
    await tester.ensureVisible(find.widgetWithText(ElevatedButton, 'Continue'));
    await tester.tap(find.widgetWithText(ElevatedButton, 'Continue'));
    await tester.pumpAndSettle();
    expect(appRouter.router.routeInformationProvider.value.uri.path, '/verification');
    expect(find.text('Check your email'), findsOneWidget);
    expect(auth.pendingVerification?.email, 'reader@example.com');
    expect(auth.user, isNull);
    expect(storage.writes, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    appRouter.router.dispose();
    auth.dispose();
  });

  test('verification links bypass bootstrap and pending refresh offers guidance with offline return', () async {
    final prefs = await SharedPreferences.getInstance();
    var denied = false;
    final repository = verification.repository(
      (_) async => denied ? verification.verificationRequired() : verification.response(verification.tokens()),
    );
    final auth = AuthProvider(prefs, repository: repository, bootstrapOnCreate: false);
    final appRouter = await _buildRouter(authProvider: auth, prefs: prefs);
    expect(appRouter.redirectForPath('/verify-email?token=opaque'), isNull);
    await auth.login(email: 'alice@example.com', password: 'password');
    denied = true;
    await auth.refresh();
    expect(appRouter.redirectForPath('/library/books'), '/verification');
    expect(appRouter.redirectForPath('/verification'), isNull);
    auth.cancelAuthentication();
    expect(auth.hasOfflineAccount, isTrue);
    expect(appRouter.redirectForPath('/library/books'), isNull);
    expect(appRouter.redirectForPath('/login'), isNull);
    auth.dispose();
  });

  test('redirects signed-out users away from protected routes', () async {
    final prefs = await SharedPreferences.getInstance();
    final provider = AuthProvider(prefs, repository: FakeAuthRepository(), bootstrapOnCreate: false);
    await provider.bootstrap();
    final appRouter = await _buildRouter(authProvider: provider, prefs: prefs);
    expect(appRouter.redirectForPath('/library/books'), '/');
    expect(appRouter.redirectForPath('/login'), isNull);
    expect(appRouter.redirectForPath('/reset-password'), isNull);
  });

  test('redirects signed-in users away from auth routes', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = FakeAuthRepository()..bootstrapResult = _tokens();
    final provider = AuthProvider(prefs, repository: repository, bootstrapOnCreate: false);
    await provider.bootstrap();
    final appRouter = await _buildRouter(authProvider: provider, prefs: prefs);
    expect(appRouter.redirectForPath('/login'), '/library/books');
    expect(appRouter.redirectForPath('/reset-password'), '/library/books');
    expect(appRouter.redirectForPath('/library/books'), isNull);
  });

  test('a cold start opens the saved account library before the server is reachable', () async {
    final prefs = await SharedPreferences.getInstance();
    final storage = verification.MemoryStorage()..value = 'legacy-refresh';
    final account = verification.tokens();
    (account['user'] as Map)['role'] = 'admin';
    final first = verification.repository((_) async => verification.response(account), storage: storage);
    await first.bootstrap();

    var online = false;
    final repository = verification.repository((request) async {
      if (!online) {
        throw TimeoutException('No connection');
      }

      if (request.url.path.endsWith('/logout')) {
        return verification.response({});
      }

      expect(jsonDecode(request.body)['refresh_token'], 'refresh-alice');
      return verification.response(account);
    }, storage: storage);

    final auth = AuthProvider(prefs, repository: repository, bootstrapOnCreate: false);
    addTearDown(auth.dispose);
    await auth.bootstrap();
    final router = await _buildRouter(authProvider: auth, prefs: prefs);
    expect(router.redirectForPath('/startup?from=%2F'), '/library/books');
    expect(router.redirectForPath('/library/read/book-1'), isNull);
    expect(auth.isOfflineMode, isFalse);
    expect(auth.user?.userId, 'alice');
    expect(auth.user?.isAdmin, isFalse);
    expect(repository.tokenStore.accessToken, isNull);
    await expectLater(
      auth.withFreshAccessToken((_) async => fail('Offline request')),
      throwsA(isA<TimeoutException>()),
    );
    expect(await auth.refresh(), isFalse);
    expect(auth.user?.userId, 'alice');
    expect(auth.isSignedIn, isTrue);

    online = true;
    expect(await auth.withFreshAccessToken((token) async => token), 'access-alice');
    expect(auth.user?.isAdmin, isTrue);
    await auth.signOut();
    expect(storage.value, isNull);
    expect(router.redirectForPath('/library/books'), '/');
  });

  test('offline mode bypasses protected-route auth redirect', () async {
    final prefs = await SharedPreferences.getInstance();
    final provider = AuthProvider(prefs, repository: FakeAuthRepository(), bootstrapOnCreate: false);
    await provider.bootstrap();
    provider.setOfflineMode(true);
    final appRouter = await _buildRouter(authProvider: provider, prefs: prefs);
    expect(appRouter.redirectForPath('/library/books'), isNull);
  });

  test('offline recovery allows reading and redirects server-only deep links', () async {
    SharedPreferences.setMockInitialValues({
      'offline_mode': true,
      'sync_active_server_id': 'reader',
      'sync_custom_servers':
          '[{"id":"reader","url":"http://reader.test","label":"Reader","data_sync_url":"http://sync.test"}]',
    });
    final prefs = await SharedPreferences.getInstance();
    final auth = AuthProvider(prefs, repository: null);
    final router = await _buildRouter(authProvider: auth, prefs: prefs);
    expect(router.redirectForPath('/'), '/library/books');
    expect(router.redirectForPath('/library/books'), isNull);
    expect(router.redirectForPath('/library/read/book-1'), isNull);
    expect(router.redirectForPath('/startup?from=%2Facquisition'), '/library/books');
    expect(router.redirectForPath('/verify-email'), '/library/books');
    expect(router.redirectForPath('/auth/callback'), '/library/books');
  });

  test('book edit has a stable reloadable URL', () async {
    final prefs = await SharedPreferences.getInstance();
    final provider = AuthProvider(prefs, repository: FakeAuthRepository(), bootstrapOnCreate: false);
    final appRouter = await _buildRouter(authProvider: provider, prefs: prefs);
    expect(appRouter.router.namedLocation('BOOK_EDIT', pathParameters: {'bookId': 'book-1'}), '/library/edit/book-1');
  });

  test('book reader has a stable reloadable URL', () async {
    final prefs = await SharedPreferences.getInstance();
    final provider = AuthProvider(prefs, repository: FakeAuthRepository(), bootstrapOnCreate: false);
    final appRouter = await _buildRouter(authProvider: provider, prefs: prefs);
    expect(appRouter.router.namedLocation('BOOK_READER', pathParameters: {'bookId': 'book-1'}), '/library/read/book-1');
  });

  test('admin deep links require an active admin session on the selected server', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = FakeAuthRepository();
    final auth = AuthProvider(prefs, repository: repository, bootstrapOnCreate: false);
    final router = await _buildRouter(authProvider: auth, prefs: prefs);
    await auth.bootstrap();
    expect(router.redirectForPath('/admin/users'), '/');
    expect(router.redirectForPath('/admin/storage'), '/');

    repository.bootstrapResult = _tokens();
    await auth.bootstrap();
    expect(router.redirectForPath('/admin/users'), '/profile');
    expect(router.redirectForPath('/admin/storage'), '/profile');

    repository.bootstrapResult = _tokens(isAdmin: true);
    await auth.bootstrap();
    expect(router.redirectForPath('/admin/users'), isNull);
    expect(router.redirectForPath('/admin/storage'), isNull);
    auth.setOfflineMode(true);
    expect(router.redirectForPath('/admin/users'), '/profile');
    expect(router.redirectForPath('/admin/storage'), '/profile');
  });

  test('acquisition route requires explicit opt-in', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = FakeAuthRepository()..bootstrapResult = _tokens();
    final provider = AuthProvider(prefs, repository: repository, bootstrapOnCreate: false);
    final preferences = PreferencesProvider(prefs);
    final syncSettings = _syncSettings(prefs);

    final availability = AcquisitionAvailabilityProvider(
      loadCapabilities: (_) async => const AcquisitionCapabilities(
        enabled: true,
        endpointKinds: [],
        indexerKinds: [],
        downloadClientKinds: [],
        arrKinds: [],
        arrCommands: {},
      ),
    );

    await provider.bootstrap();

    final appRouter = AppRouter(
      updateController: _updates(prefs),
      authProvider: provider,
      preferencesProvider: preferences,
      syncSettingsProvider: syncSettings,
      acquisitionAvailabilityProvider: availability,
    );

    expect(appRouter.redirectForPath('/acquisition'), '/profile');
    preferences.acquisitionEnabled = true;
    expect(appRouter.redirectForPath('/acquisition'), '/profile');
    await availability.refresh(syncSettings.activeApiConfig.serverBaseUri);
    expect(appRouter.redirectForPath('/acquisition'), isNull);
  });
}

Future<AppRouter> _buildRouter({required AuthProvider authProvider, required SharedPreferences prefs}) async {
  final syncSettings = _syncSettings(prefs);

  return AppRouter(
    updateController: _updates(prefs),
    authProvider: authProvider,
    preferencesProvider: PreferencesProvider(prefs),
    syncSettingsProvider: syncSettings,
    acquisitionAvailabilityProvider: AcquisitionAvailabilityProvider(
      loadCapabilities: (_) async => const AcquisitionCapabilities(
        enabled: false,
        endpointKinds: [],
        indexerKinds: [],
        downloadClientKinds: [],
        arrKinds: [],
        arrCommands: {},
      ),
    ),
  );
}

SyncSettingsProvider _syncSettings(SharedPreferences prefs) {
  return SyncSettingsProvider(prefs, officialConfig: PapyrusApiConfig(serverBaseUri: Uri.parse('http://server.test')));
}

AuthTokens _tokens({bool isAdmin = false}) {
  return AuthTokens(
    accessToken: 'access-token',
    refreshToken: 'refresh-token',
    tokenType: 'Bearer',
    expiresIn: 3600,
    user: PapyrusUser(
      isAdmin: isAdmin,
      userId: '11111111-1111-1111-1111-111111111111',
      email: 'reader@example.com',
      displayName: 'Reader',
      avatarUrl: null,
      emailVerified: true,
      createdAt: null,
      lastLoginAt: null,
    ),
  );
}

UpdateController _updates(SharedPreferences prefs) {
  final updates = UpdateController(preferences: prefs);
  addTearDown(updates.dispose);
  return updates;
}
