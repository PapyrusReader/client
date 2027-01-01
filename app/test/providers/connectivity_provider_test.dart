import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:papyrus/acquisition/acquisition_models.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/providers/acquisition_availability_provider.dart';
import 'package:papyrus/providers/connectivity_provider.dart';
import 'package:papyrus/providers/sidebar_provider.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/widgets/profile/account_settings_section.dart';
import 'package:papyrus/widgets/profile/account_profile_form.dart';
import 'package:papyrus/widgets/profile/security_section.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:papyrus/utils/navigation_utils.dart';
import 'package:papyrus/widgets/shell/desktop_sidebar.dart';
import 'package:papyrus/widgets/shell/mobile_bottom_nav.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/pending_verification_test.dart' show repository, response, tokens;

void main() {
  const connected = SyncState(connected: true);
  final scope = MediaStorageScope(profileKey: 'official', userId: 'reader');
  late MediaUploadQueue uploads;
  late StreamController<SyncState> states;
  late AcquisitionAvailabilityProvider availability;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    uploads = MediaUploadQueue(await SharedPreferences.getInstance());
    await uploads.activateScope(scope);
    states = StreamController<SyncState>.broadcast(sync: true);
    addTearDown(states.close);
    availability = AcquisitionAvailabilityProvider(loadCapabilities: (_) async => throw TimeoutException('offline'));
    addTearDown(availability.dispose);
  });

  testWidgets('short interruptions stay quiet and recovery is scoped to the current account', (tester) async {
    final pending = Completer<http.Response>();
    final requests = <Uri>[];
    var recoveries = 0;

    final repo = repository((request) {
      requests.add(request.url);
      return pending.future;
    });

    final connectivity = ConnectivityProvider(
      uploads: uploads,
      availability: availability,
      recover: () async => recoveries++,
    );

    addTearDown(connectivity.dispose);
    connectivity.activate(scope, repo, states.stream);
    await tester.pump(const Duration(seconds: 4));
    states.add(connected);
    await tester.pump(const Duration(minutes: 1));
    expect(connectivity.issue, isNull);
    expect(requests, isEmpty);

    repo.onServiceUnavailable!();
    states.add(const SyncState(downloadError: 'server'));
    await tester.pump(const Duration(seconds: 6));
    expect(connectivity.issue, ConnectionIssue.sync);
    connectivity.didChangeAppLifecycleState(AppLifecycleState.resumed);
    final check = connectivity.check(refreshServices: true);
    await tester.pump();
    expect(requests, [repo.apiClient.config.serverBaseUri.resolve('/health')]);
    connectivity.deactivate();
    pending.complete(response({'status': 'healthy'}));
    await check;
    await tester.pump(const Duration(minutes: 2));
    expect(recoveries, 0);
    expect(connectivity.issue, isNull);
    expect(requests, [repo.apiClient.config.serverBaseUri.resolve('/health')]);
  });

  testWidgets('a stale upload error clears when all writes have synced', (tester) async {
    final repo = repository((_) async => response({'status': 'healthy'}));
    final connectivity = ConnectivityProvider(uploads: uploads, availability: availability, recover: () async {});
    addTearDown(connectivity.dispose);
    connectivity.activate(scope, repo, states.stream);
    states.add(const SyncState(connected: true, uploadError: 'interrupted', hasPendingWrites: true));
    await tester.pump(const Duration(seconds: 6));
    expect(connectivity.issue, ConnectionIssue.sync);
    states.add(const SyncState(connected: true, uploadError: 'interrupted'));
    await tester.pump();
    expect(connectivity.issue, isNull);
  });

  testWidgets('offline discovery recovers on resume even when sync stays connected', (tester) async {
    var online = false;
    var attempts = 0;
    final repo = repository((_) async => online ? response({'status': 'healthy'}) : http.Response('<html>', 200));
    final server = repo.apiClient.config.serverBaseUri;

    final discovery = AcquisitionAvailabilityProvider(
      loadCapabilities: (_) async {
        attempts++;

        if (!online) {
          throw TimeoutException('offline');
        }

        return const AcquisitionCapabilities(
          enabled: true,
          endpointKinds: [],
          indexerKinds: [],
          downloadClientKinds: [],
          arrKinds: [],
          arrCommands: {},
        );
      },
    );

    addTearDown(discovery.dispose);
    final connectivity = ConnectivityProvider(
      uploads: uploads,
      availability: discovery,
      offline: () async => false,
      recover: () => discovery.refresh(server, force: true),
    );

    addTearDown(connectivity.dispose);
    connectivity.activate(scope, repo, states.stream);
    states.add(connected);
    await discovery.refresh(server);
    await tester.pump(const Duration(seconds: 6));
    expect(connectivity.issue, ConnectionIssue.server);
    connectivity.didChangeAppLifecycleState(AppLifecycleState.paused);
    online = true;
    await tester.pump(const Duration(minutes: 1));
    expect(attempts, 1);
    connectivity.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump();
    expect(discovery.isAvailableFor(server), isTrue);
    expect(connectivity.issue, isNull);
    await tester.pump(const Duration(minutes: 2));
    expect(attempts, 2);
  });

  testWidgets('a successful API request overrides a late failed health check', (tester) async {
    final probe = Completer<http.Response>();
    final repo = repository((request) async => request.url.path == '/health' ? probe.future : response({}));
    repo.tokenStore.setAccessToken('access');
    final connectivity = ConnectivityProvider(
      uploads: uploads,
      availability: availability,
      offline: () async => false,
      recover: () async {},
    );
    addTearDown(connectivity.dispose);
    connectivity.activate(scope, repo, states.stream);
    states.add(connected);
    repo.onServiceUnavailable!();
    await tester.pump(const Duration(seconds: 6));
    expect(connectivity.issue, ConnectionIssue.server);
    await repo.withFreshAccessToken(repo.apiClient.securityStatus);
    expect(connectivity.issue, isNull);
    probe.complete(http.Response('', 503));
    await tester.pump();
    expect(connectivity.issue, isNull);
  });

  testWidgets('Account shows one page notice and recovers without a download or navigation', (tester) async {
    var available = false;
    var requests = 0;
    final repo = repository((request) async {
      if (request.url.path.endsWith('/login')) {
        return response(tokens(user: scope.userId));
      }

      if (request.url.path == '/health') {
        return available ? response({'status': 'healthy'}) : http.Response('', 503);
      }

      requests++;

      if (!available) {
        throw http.ClientException('unreachable');
      }

      return response({'has_password': true, 'two_factor': true, 'recovery_codes_left': 2, 'sessions': []});
    });
    final auth = AuthProvider(await SharedPreferences.getInstance(), repository: repo, bootstrapOnCreate: false);
    addTearDown(auth.dispose);
    await auth.login(email: 'reader@example.test', password: 'pass');
    final connectivity = ConnectivityProvider(
      uploads: uploads,
      availability: availability,
      offline: () async => false,
      recover: () async {},
    );
    addTearDown(connectivity.dispose);
    connectivity.activate(scope, repo, states.stream);
    states.add(connected);
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: auth),
          ChangeNotifierProvider.value(value: connectivity),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: const Scaffold(
            body: SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: AccountSettingsSection(showHeader: false),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final retry = find.text('Try again');
    expect(tester.getBottomLeft(retry).dy, lessThan(tester.getTopLeft(find.byType(AccountProfileForm)).dy));
    expect(find.descendant(of: find.byType(SecuritySection), matching: retry), findsNothing);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(requests, 2);
    await tester.pump(const Duration(minutes: 2));
    expect(connectivity.issue, ConnectionIssue.server);
    available = true;
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(requests, 3);
    expect(retry, findsNothing);
    expect(find.text('On'), findsOneWidget);
    expect(connectivity.issue, isNull);
  });

  testWidgets('Settings keeps its navigation and shows the delayed badge on mobile and desktop', (tester) async {
    final repo = repository((_) async => http.Response('', 503));
    final connectivity = ConnectivityProvider(
      uploads: uploads,
      availability: availability,
      offline: () async => true,
      recover: () async {},
    );

    addTearDown(connectivity.dispose);
    connectivity.activate(scope, repo, states.stream);
    const items = [
      AppShellNavItem(path: '/library', label: 'Library', icon: Icons.menu_book),
      AppShellNavItem(path: '/profile', label: 'Settings', icon: Icons.settings),
    ];

    String? destination;
    void navigate(String path) => destination = path;
    final sidebar = SidebarProvider();
    addTearDown(sidebar.dispose);

    Widget shell(bool desktop) => MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: connectivity),
        ChangeNotifierProvider.value(value: sidebar),
      ],
      child: MaterialApp(
        theme: desktop ? AppTheme.eink : AppTheme.dark,
        home: Scaffold(
          body: desktop ? DesktopSidebar(items: items, currentPath: '/library', onNavigate: navigate) : null,
          bottomNavigationBar: desktop
              ? null
              : MobileBottomNav(items: items, currentPath: '/library', onNavigate: navigate),
        ),
      ),
    );

    await tester.pumpWidget(shell(false));
    await tester.pump(const Duration(seconds: 4));
    expect(find.byIcon(Icons.cloud_off_outlined), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(connectivity.issue, ConnectionIssue.offline);
    expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
    await tester.tap(find.text('Settings'));
    expect(destination, '/profile');
    await tester.pumpWidget(shell(true));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
    sidebar.toggleCollapsed();
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
    connectivity.deactivate();
    await tester.pump();
    expect(find.byIcon(Icons.cloud_off_outlined), findsNothing);
  });
}
