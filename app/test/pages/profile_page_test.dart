import 'dart:async';
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/pages/account_security_page.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/auth/auth_models.dart';
import 'package:papyrus/auth/auth_repository.dart';
import 'package:papyrus/auth/papyrus_api_config.dart';
import 'package:papyrus/auth/token_store.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/pages/profile_page.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/providers/acquisition_availability_provider.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/widgets/profile/account_profile_form.dart';
import 'package:papyrus/widgets/profile/active_sessions.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/settings/settings_section.dart';
import 'package:powersync/powersync.dart' hide Column;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryStorage implements RefreshTokenStorage {
  String? token;

  @override
  Future<void> delete() async => token = null;

  @override
  Future<String?> read() async => token;

  @override
  Future<void> write(String val) async => token = val;
}

class _SecurityApi extends AuthApiClient {
  _SecurityApi() : super(config: PapyrusApiConfig(serverBaseUri: Uri.parse('https://api.test')));
  bool other = true;
  int revocations = 0;
  bool failRefresh = false;
  Completer<void>? gate;

  @override
  Future<Map<String, dynamic>> securityStatus(String token) async {
    await gate?.future;
    if (failRefresh) {
      throw const AuthApiException(statusCode: 0, message: 'Unavailable');
    }
    return {
      'has_password': true,
      'two_factor': false,
      'recovery_codes_left': 0,
      'sessions': [
        for (final current in [true, if (other) false])
          {
            'session_id': current ? 'here' : 'other',
            'current': current,
            'client_type': current ? 'web' : 'mobile',
            'created_at': '2026-01-01T10:00:00Z',
          },
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> securityAction(String token, String path, Map<String, Object?> body) async {
    expect(path, '/auth/sessions/revoke');
    expect(body, {'target': 'other'});
    revocations++;
    other = false;
    return {};
  }
}

class _MockAuthRepo extends AuthRepository {
  _MockAuthRepo(_SecurityApi api)
    : super(
        apiClient: api,
        tokenStore: TokenStore(_MemoryStorage())..setAccessToken('access-token'),
      );

  @override
  Future<AuthTokens?> bootstrap() async => AuthTokens(
    accessToken: 'access-token',
    refreshToken: 'refresh-token',
    tokenType: 'Bearer',
    expiresIn: 3600,
    user: PapyrusUser(
      userId: '11111111-1111-1111-1111-111111111111',
      email: 'reader@example.com',
      displayName: 'Reader Profile',
      avatarUrl: null,
      emailVerified: true,
      createdAt: null,
      lastLoginAt: null,
    ),
  );
}

class _OfflineConnector extends PowerSyncBackendConnector {
  @override
  Future<PowerSyncCredentials?> fetchCredentials() async => null;

  @override
  Future<void> uploadData(PowerSyncDatabase database) async {}
}

class _MockPowerSyncService extends PapyrusPowerSyncService {
  _MockPowerSyncService() : super(connectorFactory: _OfflineConnector.new, connectAuthenticated: false);

  @override
  LibraryDatabaseMode? get mode => LibraryDatabaseMode.guest;

  @override
  SyncState get syncState => const SyncState(connected: true, connecting: false, downloading: false, uploading: false);

  @override
  Stream<SyncState> get syncStates => Stream.value(syncState);
}

void main() {
  group('ProfilePage Full Integration', () {
    late SharedPreferences prefs;
    late AuthProvider authProvider;
    late _SecurityApi api;
    late _MockPowerSyncService powerSync;
    late SyncSettingsProvider syncSettings;
    late DataStore dataStore;
    late MediaUploadQueue uploadQueue;
    late PreferencesProvider prefsProvider;
    late AcquisitionAvailabilityProvider availabilityProvider;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      api = _SecurityApi();
      authProvider = AuthProvider(prefs, repository: _MockAuthRepo(api), bootstrapOnCreate: false);
      await authProvider.bootstrap();
      powerSync = _MockPowerSyncService();

      syncSettings = SyncSettingsProvider(
        prefs,
        officialConfig: PapyrusApiConfig(
          serverBaseUri: Uri.parse('https://api.test'),
          powerSyncServiceUri: Uri.parse('https://data-sync.test'),
        ),
      );

      dataStore = DataStore();
      uploadQueue = MediaUploadQueue(prefs);
      prefsProvider = PreferencesProvider(prefs);
      availabilityProvider = AcquisitionAvailabilityProvider(authProvider: authProvider);
    });

    Widget buildApp({required Size screenSize, TextScaler textScaler = TextScaler.noScaling}) {
      final router = GoRouter(
        initialLocation: '/profile',
        routes: [
          GoRoute(
            path: '/profile',
            builder: (_, _) => const ProfilePage(),
            routes: [
              for (final section in ProfileSection.values)
                GoRoute(
                  path: section.path,
                  builder: (_, _) => ProfilePage(section: section),
                  routes: [
                    if (section == ProfileSection.account)
                      for (final page in SecurityPage.values)
                        GoRoute(
                          path: page.path,
                          pageBuilder: (_, state) => NoTransitionPage(
                            key: state.pageKey,
                            child: AccountSecurityPage(page: page, uri: state.uri),
                          ),
                        ),
                  ],
                ),
            ],
          ),
        ],
      );

      addTearDown(router.dispose);

      return MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: authProvider),
          Provider<PapyrusPowerSyncService>.value(value: powerSync),
          ChangeNotifierProvider<SyncSettingsProvider>.value(value: syncSettings),
          StreamProvider<SyncState>.value(value: powerSync.syncStates, initialData: powerSync.syncState),
          ChangeNotifierProvider<DataStore>.value(value: dataStore),
          ChangeNotifierProvider<MediaUploadQueue>.value(value: uploadQueue),
          ChangeNotifierProvider<PreferencesProvider>.value(value: prefsProvider),
          ChangeNotifierProvider<AcquisitionAvailabilityProvider>.value(value: availabilityProvider),
        ],
        child: MaterialApp.router(
          theme: AppTheme.light,
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(size: screenSize, textScaler: textScaler),
            child: child!,
          ),
        ),
      );
    }

    testWidgets('security detail pages keep the account rows visible through a slow refresh', (tester) async {
      const size = Size(390, 840);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(buildApp(screenSize: size));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Account'));
      await tester.pumpAndSettle();

      for (final (title, row) in [('Two-factor authentication', 'Set up'), ('Active sessions', 'Mobile')]) {
        final gate = api.gate = Completer<void>();
        await tester.tap(find.text(title));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text(row), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        if (title == 'Active sessions') api.other = false;
        gate.complete();
        await tester.pumpAndSettle();
        if (title == 'Active sessions') expect(find.text(row), findsNothing);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
      }
    });

    test('security status cannot be reused after changing server profiles', () async {
      final original = authProvider.security;
      await original.status();
      expect(original.latestStatus?.sessions, hasLength(2));
      await authProvider.replaceRepository(_MockAuthRepo(_SecurityApi()), profileKey: 'other-server');
      expect(original.latestStatus, isNull);
      expect(authProvider.security.latestStatus, isNull);
      await expectLater(original.status(), throwsStateError);
    });

    testWidgets('sessions distinguish nearby sign-ins and place bulk logout below the list', (tester) async {
      final security = authProvider.security;
      final status = await security.status();
      final sessions = [
        ...status.sessions,
        for (final second in [12, 45])
          AccountSession.fromJson({
            'session_id': 'desktop-$second',
            'current': false,
            'client_type': 'desktop',
            'device_label': 'flutter-macOS',
            'created_at': '2026-01-02T10:00:${second}Z',
            'last_seen_at': '2026-12-29T11:00:00Z',
          }),
      ];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: Scaffold(
            body: SettingsCard(
              children: [
                ActiveSessions(security: security, sessions: sessions, onChanged: security.status),
              ],
            ),
          ),
        ),
      );

      expect(find.text('This session'), findsOneWidget);
      expect(find.text('Log out'), findsNWidgets(3));
      expect(find.textContaining('Signed in'), findsNWidgets(4));
      expect(find.textContaining(RegExp(r':\d\d:12')), findsOneWidget);
      expect(find.textContaining(RegExp(r':\d\d:45')), findsOneWidget);
      expect(find.textContaining('Last connected'), findsNothing);
      final left = tester.getTopLeft(find.text('Web')).dx;
      for (final (label, icon) in [
        ('Web', Icons.language_outlined),
        ('Mobile', Icons.smartphone_outlined),
        ('macOS', Icons.desktop_mac_outlined),
      ]) {
        expect(
          find.descendant(of: find.widgetWithText(SettingsRow, label).first, matching: find.byIcon(icon)),
          findsOneWidget,
        );
        expect(tester.getTopLeft(find.text(label).first).dx, left);
      }
      expect(tester.getTopLeft(find.textContaining('Signed in').first).dx, left);
      final logout = find.widgetWithText(ListTile, 'Log out all other sessions');
      expect(find.descendant(of: logout, matching: find.byIcon(Icons.logout)), findsOneWidget);
      expect(tester.getSize(logout).width, tester.getSize(find.byType(ActiveSessions)).width);
      expect(tester.getTopLeft(logout).dy, greaterThan(tester.getBottomLeft(find.text('Log out').last).dy));
      expect(tester.getBottomLeft(find.byType(Divider)).dy, tester.getTopLeft(logout).dy);
      await tester.tap(logout);
      await tester.pumpAndSettle();
      expect(find.text('Log out all other sessions?'), findsOneWidget);
    });

    testWidgets('remote logout refreshes Account when returning from the session list', (tester) async {
      const size = Size(390, 840);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(buildApp(screenSize: size));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Account'));
      await tester.pumpAndSettle();
      expect(find.text('2 sessions'), findsOneWidget);
      await tester.tap(find.text('Active sessions'));
      await tester.pumpAndSettle();
      expect(find.text('Log out all other sessions'), findsNothing);
      await tester.tap(find.text('Log out'));
      await tester.pumpAndSettle();
      expect(find.text('Log out of this mobile\u00a0session?'), findsOneWidget);
      expect(
        find.descendant(of: find.byType(AlertDialog), matching: find.textContaining(RegExp('^Signed in '))),
        findsOneWidget,
      );
      api.failRefresh = true;
      await tester.tap(find.widgetWithText(FilledButton, 'Log out'));
      await tester.pumpAndSettle();
      expect(find.text('Mobile'), findsOneWidget);
      expect(find.text('Couldn’t update sessions.'), findsOneWidget);
      expect(api.revocations, 1);
      api.failRefresh = false;
      final refresh = api.gate = Completer<void>();
      await tester.tap(find.text('Refresh'));
      await tester.pump();
      expect(find.text('Mobile'), findsOneWidget);
      refresh.complete();
      await tester.pumpAndSettle();
      expect(api.revocations, 1);
      expect(find.text('Couldn’t update sessions.'), findsNothing);
      expect(find.text('Mobile'), findsNothing);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Only this session'), findsOneWidget);
      expect(authProvider.isSignedIn, isTrue);
    });

    testWidgets('mobile index opens focused pages and Back restores the index', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(buildApp(screenSize: const Size(400, 900)));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      expect(find.byType(TextFormField), findsNothing);
      expect(find.text('Theme'), findsNothing);
      expect(find.text('Version'), findsNothing);

      for (final label in ['Notifications', 'Privacy']) {
        final item = tester.widget<ListTile>(find.widgetWithText(ListTile, label));
        expect(item.enabled, isFalse);
        expect(item.onTap, isNull);
      }

      for (final (title, control) in [
        ('Account', 'Change password'),
        ('Appearance', 'Theme'),
        ('Library', 'Search source'),
        ('Storage', 'Clear local data'),
        ('Accessibility', 'Reduce animations'),
        ('About', 'Version'),
      ]) {
        await tester.ensureVisible(find.widgetWithText(ListTile, title));
        await tester.tap(find.widgetWithText(ListTile, title));
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        expect(find.text(control), findsOneWidget);
        expect(find.widgetWithText(ListTile, 'About'), findsNothing);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(find.text('Settings'), findsOneWidget);
      }

      await tester.ensureVisible(find.widgetWithText(ListTile, 'Log out'));
      await tester.tap(find.widgetWithText(ListTile, 'Log out'));
      await tester.pumpAndSettle();
      expect(find.text('Are you sure you want to log out?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
    });

    testWidgets('mobile appearance persists a choice across Back and reopening', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(buildApp(screenSize: const Size(400, 900)));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Appearance'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SettingsRow, 'Theme'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(PreferencesProvider(prefs).themeModePref, 'dark');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Dark theme, page layout'), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, 'Appearance'));
      await tester.pumpAndSettle();
      expect(find.text('Dark'), findsOneWidget);
    });

    for (final screenSize in [const Size(400, 900), const Size(1280, 900)]) {
      testWidgets('metadata source persists across reopening Settings at ${screenSize.width}px', (tester) async {
        await tester.binding.setSurfaceSize(screenSize);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(buildApp(screenSize: screenSize));
        await tester.pumpAndSettle();
        final isDesktop = screenSize.width > 1000;

        Future<void> openLibrary() async {
          final item = isDesktop ? find.widgetWithText(InkWell, 'Library') : find.widgetWithText(ListTile, 'Library');
          await tester.ensureVisible(item);
          await tester.tap(item);
          await tester.pumpAndSettle();
        }

        await openLibrary();
        await tester.tap(find.widgetWithText(SettingsRow, 'Search source'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Google Books'));
        await tester.pumpAndSettle();
        await prefs.reload();
        final restored = PreferencesProvider(prefs);
        expect(restored.metadataSource, 'Google Books');
        restored.dispose();

        if (isDesktop) {
          await tester.tap(find.widgetWithText(InkWell, 'Appearance'));
        } else {
          await tester.tap(find.byType(BackButton));
        }

        await tester.pumpAndSettle();
        await openLibrary();
        expect(tester.widget<SettingsRow>(find.widgetWithText(SettingsRow, 'Search source')).value, 'Google Books');
        await tester.tap(find.widgetWithText(SettingsRow, 'Search source'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open Library'));
        await tester.pumpAndSettle();
        await prefs.reload();
        expect(prefsProvider.metadataSource, 'Open Library');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('narrow mobile with enlarged text retains index scroll position on Back', (tester) async {
      const size = Size(320, 568);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(buildApp(screenSize: size, textScaler: TextScaler.linear(2)));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.widgetWithText(ListTile, 'About').hitTestable(), 200);
      await tester.pumpAndSettle();
      final before = tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels;
      await tester.tap(find.widgetWithText(ListTile, 'About'));
      await tester.pumpAndSettle();
      expect(find.text('Version'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels, before);
      expect(tester.takeException(), isNull);
    });

    testWidgets('every detail page opens directly and returns to Settings at 320px with enlarged text', (tester) async {
      const size = Size(320, 568);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(buildApp(screenSize: size, textScaler: TextScaler.linear(2)));
      await tester.pumpAndSettle();
      final router = GoRouter.of(tester.element(find.byType(ProfilePage)));

      for (final section in ProfileSection.values) {
        router.go('/profile/${section.path}');
        await tester.pumpAndSettle();
        expect(find.text(section.title), findsOneWidget);
        expect(find.byType(SettingsCard), findsNothing);

        final first = switch (section) {
          ProfileSection.account => find.byType(AccountProfileForm),
          ProfileSection.reading => find.byWidgetPredicate((widget) => widget is DropdownButtonFormField).first,
          _ => find.byType(SettingsRow).first,
        };

        final contentStart = tester.getTopLeft(find.byType(ListView)) + const Offset(Spacing.md, Spacing.sm);
        expect(tester.getTopLeft(first), contentStart, reason: section.title);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(router.routeInformationProvider.value.uri.path, '/profile');
      }
    });

    testWidgets('desktop settings scrolls when the pointer is over empty space beside the form', (tester) async {
      const screenSize = Size(1280, 600);
      await tester.binding.setSurfaceSize(screenSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(buildApp(screenSize: screenSize));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Edit'));
      await tester.pumpAndSettle();
      final name = find.widgetWithText(TextFormField, 'Display name');
      final initialTop = tester.getTopLeft(name).dy;
      const pointerPosition = Offset(1240, 300);
      expect(pointerPosition.dx, greaterThan(tester.getTopRight(name).dx));
      await tester.sendEventToBinding(
        const PointerScrollEvent(position: pointerPosition, scrollDelta: Offset(0, 200)),
      );
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(name).dy, lessThan(initialTop));
      expect(tester.takeException(), isNull);
    });

    testWidgets('desktop section titles and first cards align with Appearance', (tester) async {
      const screenSize = Size(1280, 900);
      await tester.binding.setSurfaceSize(screenSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(buildApp(screenSize: screenSize));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(InkWell, 'Appearance'));
      await tester.pumpAndSettle();
      final heading = tester.getTopLeft(find.text('Appearance').last);
      final firstCard = tester.getRect(find.byType(SettingsCard).first);

      for (final section in ProfileSection.values) {
        await tester.tap(find.widgetWithText(InkWell, section.title));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(find.text(section.title).last), heading, reason: section.title);
        final card = tester.getRect(find.byType(SettingsCard).first);
        expect(card.topLeft, firstCard.topLeft, reason: section.title);
        expect(card.width, firstCard.width, reason: section.title);
        expect(tester.takeException(), isNull);
      }
    });

    for (final textScale in [1.0, 2.0]) {
      testWidgets('desktop settings keeps keyboard traversal within each column at ${textScale}x text', (tester) async {
        const screenSize = Size(1280, 900);
        await tester.binding.setSurfaceSize(screenSize);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(buildApp(screenSize: screenSize, textScaler: TextScaler.linear(textScale)));
        await tester.pumpAndSettle();
        final accessibility = find.widgetWithText(InkWell, 'Accessibility');
        await tester.ensureVisible(accessibility);
        await tester.tap(accessibility);
        await tester.pumpAndSettle();

        final labels = [
          'Account',
          'Appearance',
          'Reading',
          'Library',
          'Storage',
          'Accessibility',
          'About',
          'Log out',
          'Interface text enlargement',
          'Interface font',
          'Increase contrast',
          'Bold interface text',
          'Reduce animations',
        ];

        FocusNode focusFor(String label) => Focus.of(tester.element(find.text(label).first));

        focusFor(labels.first).requestFocus();
        await tester.pumpAndSettle();

        for (final label in labels) {
          expect(focusFor(label).hasPrimaryFocus, isTrue, reason: 'Forward traversal should focus $label');

          if (label != labels.last) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pumpAndSettle();
          }
        }

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);

        for (final label in labels.reversed.skip(1)) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          expect(focusFor(label).hasPrimaryFocus, isTrue, reason: 'Reverse traversal should focus $label');
        }

        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      });
    }

    testWidgets('desktop layout navigates across all sections correctly', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(buildApp(screenSize: const Size(1200, 900)));
      await tester.pumpAndSettle();

      // Account section default
      expect(find.text('Account'), findsWidgets);
      expect(find.text('Reader Profile'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Edit'), findsOneWidget);
      expect(find.widgetWithText(TextFormField, 'Display name'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Save'), findsNothing);

      // Navigate to Appearance
      await tester.tap(find.widgetWithText(InkWell, 'Appearance'));
      await tester.pumpAndSettle();
      expect(find.text('System default'), findsOneWidget);

      expect(find.widgetWithText(InkWell, 'Reading'), findsOneWidget);
      expect(find.text('Developer options'), findsNothing);

      final semantics = tester.ensureSemantics();

      try {
        await tester.pumpAndSettle();

        for (final label in ['Notifications', 'Privacy']) {
          final item = find.widgetWithText(InkWell, label);
          final node = tester.getSemantics(find.bySemanticsLabel(label));
          expect(node.flagsCollection.isEnabled, Tristate.isFalse);
          expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
          await tester.tap(item);
          await tester.pumpAndSettle();
          expect(find.text('System default'), findsOneWidget);
        }
      } finally {
        semantics.dispose();
      }

      // Navigate to Storage
      await tester.tap(find.widgetWithText(InkWell, 'Storage'));
      await tester.pumpAndSettle();
      expect(find.text('File storage'), findsOneWidget);

      // Navigate to Accessibility
      await tester.tap(find.widgetWithText(InkWell, 'Accessibility'));
      await tester.pumpAndSettle();
      expect(find.text('Reduce animations'), findsOneWidget);

      // Navigate to About
      await tester.tap(find.widgetWithText(InkWell, 'About'));
      await tester.pumpAndSettle();
      expect(find.text('Version'), findsOneWidget);
      expect(find.text('Licenses'), findsOneWidget);

      // Trigger Logout dialog on desktop
      await tester.tap(find.widgetWithText(InkWell, 'Log out'));
      await tester.pumpAndSettle();
      expect(find.text('Are you sure you want to log out?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Are you sure you want to log out?'), findsNothing);
    });
  });
}
