import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/acquisition/acquisition_models.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/auth/auth_models.dart';
import 'package:papyrus/auth/auth_repository.dart';
import 'package:papyrus/auth/papyrus_api_config.dart';
import 'package:papyrus/auth/token_store.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/folders/watched_folders.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/services/book_import_service_stub.dart'
    if (dart.library.js_interop) 'package:papyrus/services/book_import_service.dart';
import 'package:papyrus/widgets/profile/file_storage_usage.dart';
import 'package:papyrus/widgets/profile/storage_sync_settings_section.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/pages/profile_page.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/acquisition_availability_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:powersync/powersync.dart' hide Column;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryRefreshTokenStorage implements RefreshTokenStorage {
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

class _FakeAuthRepository extends AuthRepository {
  _FakeAuthRepository()
    : super(
        apiClient: AuthApiClient(config: PapyrusApiConfig(serverBaseUri: Uri.parse('https://api.test'))),
        tokenStore: TokenStore(_MemoryRefreshTokenStorage()),
      );

  AuthTokens? bootstrapResult;

  @override
  Future<AuthTokens?> bootstrap() async {
    return bootstrapResult;
  }

  @override
  Future<void> clearTokens() async {}
}

class _OfflineConnector extends PowerSyncBackendConnector {
  @override
  Future<PowerSyncCredentials?> fetchCredentials() async => null;

  @override
  Future<void> uploadData(PowerSyncDatabase database) async {}
}

class _FakePowerSyncService extends PapyrusPowerSyncService {
  _FakePowerSyncService({required this.currentMode, required this.currentSyncState})
    : super(connectorFactory: _OfflineConnector.new, connectAuthenticated: false);

  LibraryDatabaseMode? currentMode;
  SyncState currentSyncState;
  int reconnectCalls = 0;
  Completer<void>? reconnectRequest;
  int clearGuestLibraryCalls = 0;
  int clearAuthenticatedCacheCalls = 0;
  Set<String> downloadedBookIds = {};
  List<Book> guestBooks = [];

  @override
  LibraryDatabaseMode? get mode => currentMode;

  @override
  SyncState get syncState => currentSyncState;

  @override
  Stream<SyncState> get syncStates => Stream.value(currentSyncState);

  @override
  Future<void> reconnect() async {
    reconnectCalls += 1;
    await reconnectRequest?.future;
  }

  @override
  Future<void> clearGuestLibrary({required Future<void> Function(List<Book>) deleteFiles}) async {
    await deleteFiles(guestBooks);
    guestBooks = [];
    clearGuestLibraryCalls += 1;
  }

  @override
  Future<void> clearAuthenticatedCache({
    required MediaStorageScope scope,
    required Future<void> Function(Set<String> bookIds) deleteFiles,
  }) async {
    await deleteFiles(downloadedBookIds);
    clearAuthenticatedCacheCalls += 1;
  }
}

class _Files extends BookImportService {
  final localSizes = <String, int>{};
  Completer<void>? measurementGate;
  int measurements = 0;

  @override
  Future<int> localBookFileBytes(Set<String> bookIds) async {
    measurements++;
    await measurementGate?.future;
    return bookIds.fold<int>(0, (total, id) => total + (localSizes[id] ?? 0));
  }

  final deletedBooks = <String>[];
  final clearedScopes = <MediaStorageScope>[];
  bool failDeletion = false;

  @override
  Future<void> clearCachedBookFiles(Set<String> bookIds) async {
    for (final id in bookIds) {
      await deleteBookFile(id);
      localSizes.remove(id);
    }
  }

  @override
  Future<void> deleteBookFile(String bookId) async {
    if (failDeletion) {
      throw StateError('Storage unavailable');
    }

    deletedBooks.add(bookId);
  }

  @override
  Future<void> clearCachedCovers(MediaStorageScope scope) async {
    clearedScopes.add(scope);
  }

  @override
  Future<void> clearCoverFiles(MediaStorageScope scope) async {
    expect(scope, MediaStorageScope.localGuest);
    clearedScopes.add(scope);
  }
}

class _Folders extends ChangeNotifier implements WatchedFolders {
  bool suspended = false;
  int clearCalls = 0;

  @override
  Future<void> suspend() async {
    suspended = true;
  }

  @override
  void resume() {
    suspended = false;
  }

  @override
  Future<void> clear() async {
    clearCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<AuthProvider> buildAuthProvider({bool guest = false, bool signedIn = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final repository = _FakeAuthRepository();

    if (signedIn) {
      repository.bootstrapResult = _tokens();
    }

    final provider = AuthProvider(prefs, repository: repository, bootstrapOnCreate: false);
    await provider.bootstrap();

    if (guest) {
      provider.setOfflineMode(true);
    }

    return provider;
  }

  Future<Widget> buildPage({
    required AuthProvider authProvider,
    required _FakePowerSyncService powerSyncService,
    Size screenSize = const Size(400, 900),
    SyncSettingsProvider? syncSettingsProvider,
    DataStore? dataStore,
    MediaUploadQueue? mediaUploadQueue,
    AcquisitionAvailabilityProvider? acquisitionAvailabilityProvider,
    Widget Function(Widget page)? pageBuilder,
    BookImportService? files,
    WatchedFolders? folders,
  }) async {
    final prefs = await SharedPreferences.getInstance();

    final config = PapyrusApiConfig(
      serverBaseUri: Uri.parse('https://api.test'),
      powerSyncServiceUri: Uri.parse('https://data-sync.test'),
    );

    return MultiProvider(
      providers: [
        ChangeNotifierProvider<DataStore>.value(value: dataStore ?? DataStore()),
        ChangeNotifierProvider<MediaUploadQueue>.value(value: mediaUploadQueue ?? MediaUploadQueue(prefs)),
        ChangeNotifierProvider<SyncSettingsProvider>.value(
          value: syncSettingsProvider ?? SyncSettingsProvider(prefs, officialConfig: config),
        ),
        Provider<PapyrusPowerSyncService>.value(value: powerSyncService),
        if (files != null) Provider<BookImportService>.value(value: files),
        if (folders != null) ChangeNotifierProvider<WatchedFolders>.value(value: folders),
        StreamProvider<SyncState>.value(value: powerSyncService.syncStates, initialData: powerSyncService.syncState),
        ChangeNotifierProvider<AuthProvider>.value(value: authProvider),
        ChangeNotifierProvider<AcquisitionAvailabilityProvider>.value(
          value:
              acquisitionAvailabilityProvider ??
              AcquisitionAvailabilityProvider(
                loadCapabilities: (_) async => const AcquisitionCapabilities(
                  enabled: false,
                  endpointKinds: [],
                  indexerKinds: [],
                  downloadClientKinds: [],
                  arrKinds: [],
                  arrCommands: {},
                ),
              ),
        ),
        ChangeNotifierProvider<PreferencesProvider>(create: (_) => PreferencesProvider(prefs)),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        home: MediaQuery(
          data: MediaQueryData(size: screenSize),
          child: pageBuilder?.call(const ProfilePage()) ?? const ProfilePage(section: ProfileSection.storageSync),
        ),
      ),
    );
  }

  testWidgets('clearing the guest library removes its files and covers before discarding records', (tester) async {
    final auth = await buildAuthProvider(guest: true);
    final service = _FakePowerSyncService(currentMode: LibraryDatabaseMode.guest, currentSyncState: const SyncState());
    final files = _Files()..failDeletion = true;
    final folders = _Folders();
    addTearDown(folders.dispose);
    service.guestBooks = [Book(id: 'guest-book', title: 'Guest book', author: 'Reader', addedAt: DateTime.now())];

    await tester.pumpWidget(
      await buildPage(
        authProvider: auth,
        powerSyncService: service,
        files: files,
        folders: folders,
        pageBuilder: (_) => const Scaffold(body: StorageSyncSettingsSection()),
      ),
    );

    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear local data'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not clear local data'), findsOneWidget);
    expect(service.guestBooks.single.id, 'guest-book');
    expect(service.clearGuestLibraryCalls, 0);
    expect(folders.suspended, isFalse);
    expect(folders.clearCalls, 0);
    files.failDeletion = false;
    await tester.tap(find.text('Clear local data'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
    await tester.pumpAndSettle();
    expect(files.deletedBooks, ['guest-book']);
    expect(files.clearedScopes, [MediaStorageScope.localGuest]);
    expect(service.guestBooks, isEmpty);
    expect(service.clearGuestLibraryCalls, 1);
    expect(folders.suspended, isFalse);
    expect(folders.clearCalls, 1);
    expect(auth.isOfflineMode, isTrue);
  });

  testWidgets('clear local data protects uploads and refreshes the measured size after deletion', (tester) async {
    final auth = await buildAuthProvider(signedIn: true);
    final scope = MediaStorageScope(profileKey: 'official', userId: auth.user!.userId);
    final uploads = MediaUploadQueue(await SharedPreferences.getInstance());
    await uploads.activateScope(scope);
    final book = testBook(id: 'cached', title: 'Book', fileSize: 1024);
    final files = _Files()..localSizes.addAll({'cached': 1024, 'another-profile': 512});
    final folders = _Folders();
    addTearDown(folders.dispose);
    final service = _FakePowerSyncService(
      currentMode: LibraryDatabaseMode.authenticated,
      currentSyncState: const SyncState(connected: true),
    )..downloadedBookIds = {book.id};

    await tester.pumpWidget(
      await buildPage(
        authProvider: auth,
        powerSyncService: service,
        dataStore: dataStoreWithBooks([book]),
        mediaUploadQueue: uploads,
        files: files,
        folders: folders,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1.0 KB on this device'), findsOneWidget);

    Future<void> clear() async {
      await tester.ensureVisible(find.text('Clear local data'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear local data'));
      await tester.pumpAndSettle();
      expect(find.text('Clear local data?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
      await tester.pumpAndSettle();
    }

    await uploads.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');
    await clear();
    expect(find.textContaining('Finish pending uploads'), findsOneWidget);
    expect(service.clearAuthenticatedCacheCalls, 0);
    expect(files.deletedBooks, isEmpty);
    expect(files.clearedScopes, isEmpty);
    expect(folders.suspended, isFalse);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await uploads.removeTasksForBook(book.id);
    await clear();
    expect(service.clearAuthenticatedCacheCalls, 1);
    expect(files.localSizes, {'another-profile': 512});
    expect(files.clearedScopes, [scope]);
    expect(folders.suspended, isFalse);
    expect(find.text('0 B on this device'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('offline storage sync UI is local-first and hides sync internals', (tester) async {
    final auth = await buildAuthProvider(guest: true);
    final service = _FakePowerSyncService(currentMode: LibraryDatabaseMode.guest, currentSyncState: const SyncState());

    final store = dataStoreWithBooks([
      testBook(id: '1', title: 'First', fileSize: 1024),
      testBook(id: '2', title: 'Second'),
    ]);

    await tester.pumpWidget(await buildPage(authProvider: auth, powerSyncService: service, dataStore: store));
    await tester.pumpAndSettle();
    expect(find.text('File storage'), findsOneWidget);
    expect(find.text('Device usage unavailable'), findsOneWidget);
    expect(find.byTooltip('Sync now'), findsNothing);
    expect(find.text('Export backup'), findsOneWidget);
    expect(find.text('Restore backup'), findsOneWidget);
    expect(find.text('Clear local data'), findsOneWidget);
    expect(find.textContaining('Nothing is sent to Papyrus servers'), findsNothing);
    expect(find.text('Guest local'), findsNothing);
    expect(find.text('papyrus-guest.db'), findsNothing);
    expect(find.text('Metadata sync off'), findsNothing);
    expect(find.text('Clear guest library'), findsNothing);
    expect(find.text('https://api.test'), findsNothing);
    expect(find.text('https://data-sync.test'), findsNothing);
    expect(find.text('Current mode'), findsNothing);
    expect(find.text('Local database'), findsNothing);
    expect(find.text('Metadata sync'), findsNothing);
    expect(find.text('Media storage'), findsNothing);
    expect(find.text('Storage backend'), findsNothing);
    expect(find.text('Sync enabled'), findsNothing);
    expect(find.text('Sync interval'), findsNothing);
    expect(find.text('Conflict resolution'), findsNothing);
    expect(find.text('Add storage backend'), findsNothing);
    expect(find.text('Pending changes'), findsNothing);
    expect(find.text('No pending local writes'), findsNothing);
    expect(find.byKey(const Key('profile-acquisition-section')), findsNothing);
    expect(find.text('Enable acquisition'), findsNothing);
  });

  testWidgets('mobile storage shows the active server and last sync without acquisition settings', (tester) async {
    final auth = await buildAuthProvider(signedIn: true);
    final lastSync = DateTime.utc(2026, 6, 27, 10, 30);

    final service = _FakePowerSyncService(
      currentMode: LibraryDatabaseMode.authenticated,
      currentSyncState: SyncState(connected: true, lastSyncedAt: lastSync),
    );

    final availability = AcquisitionAvailabilityProvider(loadCapabilities: (_) async => _capabilities(enabled: true));
    await availability.refresh(Uri.parse('https://api.test'));

    await tester.pumpWidget(
      await buildPage(authProvider: auth, powerSyncService: service, acquisitionAvailabilityProvider: availability),
    );

    await tester.pumpAndSettle();
    expect(find.text('Active server'), findsOneWidget);
    expect(find.text('Official server'), findsOneWidget);
    expect(find.text('Last sync'), findsOneWidget);
    expect(find.text(DateFormat.yMMMd().add_jms().format(lastSync.toLocal())), findsOneWidget);
    expect(find.text('File storage'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Active server')).dy,
      greaterThan(tester.getBottomLeft(find.byType(FileStorageUsage)).dy),
    );
    expect(find.text('Acquisition'), findsNothing);
    expect(find.text('Enable acquisition'), findsNothing);
    expect(find.text('Manage integrations'), findsNothing);

    await tester.tap(find.byTooltip('Sync now'));
    await tester.pumpAndSettle();
    expect(service.reconnectCalls, 1);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('offline desktop storage sync is local-first and hides sync internals', (tester) async {
    final auth = await buildAuthProvider(guest: true);
    final service = _FakePowerSyncService(currentMode: LibraryDatabaseMode.guest, currentSyncState: const SyncState());

    final store = dataStoreWithBooks([testBook(id: '1', title: 'First', fileSize: 12 * 1024 * 1024)]);

    await tester.pumpWidget(
      await buildPage(
        authProvider: auth,
        powerSyncService: service,
        dataStore: store,
        screenSize: const Size(1200, 900),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('Library storage'), findsNothing);
    expect(find.text('File storage'), findsOneWidget);
    expect(find.text('12 MB on this device'), findsOneWidget);
    expect(find.textContaining('Nothing is sent to Papyrus servers'), findsNothing);
    expect(find.text('Export backup'), findsOneWidget);
    expect(find.text('Restore backup'), findsOneWidget);
    expect(find.text('Clear local data'), findsOneWidget);
    expect(find.text('Guest local'), findsNothing);
    expect(find.text('papyrus-guest.db'), findsNothing);
    expect(find.text('Metadata sync off'), findsNothing);
    expect(find.text('Clear guest library'), findsNothing);
    expect(find.text('Current mode'), findsNothing);
    expect(find.text('Local database'), findsNothing);
    expect(find.text('Metadata sync'), findsNothing);
    expect(find.text('Media storage'), findsNothing);
    expect(find.text('Pending changes'), findsNothing);
    expect(find.text('No pending local writes'), findsNothing);
    expect(find.byKey(const Key('profile-acquisition-card')), findsNothing);
    expect(find.text('Enable acquisition'), findsNothing);
  });

  testWidgets('authenticated storage sync UI shows data sync and hides implementation details', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final auth = await buildAuthProvider(signedIn: true);

    final dataStore = dataStoreWithBooks([
      testBook(id: 'book-1', title: 'Small book', fileSize: 100 * 1024 * 1024),
      testBook(id: 'book-2', title: 'Large book', fileSize: 250 * 1024 * 1024),
    ]);
    final uploads = MediaUploadQueue(await SharedPreferences.getInstance());
    await uploads.activateScope(MediaStorageScope(profileKey: 'official', userId: auth.user!.userId));
    final gate = Completer<void>();
    final files = _Files()
      ..localSizes['book-1'] = 100 * 1024 * 1024
      ..measurementGate = gate;

    final service = _FakePowerSyncService(
      currentMode: LibraryDatabaseMode.authenticated,
      currentSyncState: SyncState(connected: true, lastSyncedAt: DateTime.utc(2026, 6, 27, 10, 30)),
    );

    final availability = AcquisitionAvailabilityProvider(loadCapabilities: (_) async => _capabilities(enabled: true));
    await availability.refresh(Uri.parse('https://api.test'));

    await tester.pumpWidget(
      await buildPage(
        authProvider: auth,
        powerSyncService: service,
        screenSize: const Size(1200, 900),
        dataStore: dataStore,
        mediaUploadQueue: uploads,
        files: files,
        pageBuilder: (_) => const ProfilePage(section: ProfileSection.appearance),
        acquisitionAvailabilityProvider: availability,
      ),
    );

    await tester.pumpAndSettle();
    expect(files.measurements, 0);
    await tester.tap(find.text('Storage').first);
    await tester.pump();
    expect(find.text('Calculating local usage…'), findsOneWidget);
    expect(find.text('350 MB used, 674 MB available of 1 GB'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 350 / 1024);
    expect(tester.widget<SettingsRow>(find.widgetWithText(SettingsRow, 'Reconnect')).enabled, isTrue);
    expect(files.measurements, 1);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Calculating local usage…'), findsNothing);
    expect(find.text('Data sync'), findsNothing);
    expect(find.text('Official server'), findsWidgets);
    expect(find.text('Last sync'), findsOneWidget);
    final timestamp = DateFormat.yMMMd().add_jms().format(service.currentSyncState.lastSyncedAt!.toLocal());

    for (final (label, value) in [
      ('Status', 'Connected'),
      ('Last sync', timestamp),
      ('File storage', '34% used'),
      ('Active server', 'Official server'),
    ]) {
      final title = tester.getRect(find.text(label));
      final detail = tester.getRect(find.text(value));
      expect(detail.left, title.left);
      expect(detail.top, greaterThanOrEqualTo(title.bottom));
      final row = find.widgetWithText(SettingsRow, label);
      final arrow = find.descendant(of: row, matching: find.byIcon(Icons.chevron_right));
      expect(arrow, label == 'Active server' ? findsOneWidget : findsNothing);
    }

    expect(find.text('350 MB used, 674 MB available of 1 GB'), findsOneWidget);
    expect(find.text('100 MB on this device'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Active server')).dy,
      greaterThan(tester.getBottomLeft(find.byType(FileStorageUsage)).dy),
    );
    final local = find.descendant(of: find.byType(FileStorageUsage), matching: find.byType(FractionallySizedBox));
    expect(tester.widget<FractionallySizedBox>(local).widthFactor, 100 / 1024);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 350 / 1024);
    expect(find.widgetWithText(SettingsDestructiveAction, 'Clear local data'), findsOneWidget);
    expect(find.text('Reconnect'), findsOneWidget);
    expect(find.text('Manage servers'), findsNothing);
    expect(find.text('Export backup'), findsOneWidget);
    expect(find.text('Restore backup'), findsOneWidget);
    expect(find.text('Replace your library with a Papyrus backup.'), findsOneWidget);
    expect(find.byKey(const Key('profile-data-sync-card')), findsOneWidget);
    expect(find.byKey(const Key('profile-acquisition-card')), findsNothing);
    expect(find.text('Acquisition'), findsNothing);
    expect(find.text('Enable acquisition'), findsNothing);
    expect(find.text('Available on this server'), findsNothing);
    expect(find.text('Search external sources and send releases to your connected clients.'), findsNothing);
    expect(find.text('Manage integrations'), findsNothing);
    expect(find.text('Clear local data'), findsOneWidget);
    expect(find.text('Clear account local cache'), findsNothing);
    expect(find.text('Pending changes'), findsNothing);
    expect(find.text('Metadata sync'), findsNothing);
    expect(find.text('PowerSync service'), findsNothing);
    expect(find.textContaining('PowerSync'), findsNothing);
    expect(find.text('Library storage'), findsNothing);
    expect(find.text('Media storage'), findsNothing);
    expect(find.text('Local database'), findsNothing);
    expect(find.text('Server-scoped account cache'), findsNothing);
    await tester.ensureVisible(find.text('Reconnect'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reconnect'));
    await tester.pump();
    expect(service.reconnectCalls, 1);
    dataStore.replaceBooksFromSync([...dataStore.books, testBook(id: 'book-3', title: 'New book')]);
    await tester.pumpAndSettle();
    expect(files.measurements, 1);
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Storage'));
    await tester.pumpAndSettle();
    expect(files.measurements, 2);
  });

  testWidgets('Active server lists saved servers and opens the custom server form', (tester) async {
    final prefs = await SharedPreferences.getInstance();

    final syncSettings = SyncSettingsProvider(
      prefs,
      officialConfig: PapyrusApiConfig(
        serverBaseUri: Uri.parse('https://api.test'),
        powerSyncServiceUri: Uri.parse('https://data-sync.test'),
      ),
      discoveryFetcher: (serverUrl) async => DataSyncDiscoverySettings(
        dataSyncUri: Uri.parse('https://sync.${serverUrl.host}'),
        fileStorageQuotaBytes: 1_073_741_824,
      ),
    );

    final custom = await syncSettings.addCustomServer('https://reader.example');
    syncSettings.selectServer(SyncSettingsProvider.officialServerId);
    final auth = await buildAuthProvider(signedIn: true);
    final uploads = MediaUploadQueue(prefs);
    await uploads.activateScope(MediaStorageScope(profileKey: 'official', userId: auth.user!.userId));

    final service = _FakePowerSyncService(
      currentMode: LibraryDatabaseMode.authenticated,
      currentSyncState: const SyncState(connected: true),
    );

    await tester.pumpWidget(
      await buildPage(
        authProvider: auth,
        powerSyncService: service,
        syncSettingsProvider: syncSettings,
        mediaUploadQueue: uploads,
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('No completed sync yet'), findsOneWidget);
    await tester.ensureVisible(find.text('Clear local data'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear local data'));
    await tester.pumpAndSettle();
    syncSettings.selectServer(custom.id);
    await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
    await tester.pumpAndSettle();
    expect(find.textContaining('The active library changed'), findsOneWidget);
    expect(service.clearAuthenticatedCacheCalls, 0);
    syncSettings.selectServer(SyncSettingsProvider.officialServerId);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Active server'));
    await tester.pumpAndSettle();
    expect(find.text('Sync servers'), findsOneWidget);
    expect(find.text('Official server'), findsWidgets);
    expect(find.text('reader.example'), findsOneWidget);
    await tester.tap(find.text('Add custom server'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AlertDialog, 'Add custom server'), findsOneWidget);
    expect(find.text('Server URL'), findsOneWidget);
  });

  testWidgets('the server picker blocks the sidebar outside the settings navigator', (tester) async {
    const size = Size(1440, 900);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final auth = await buildAuthProvider(signedIn: true);
    final service = _FakePowerSyncService(
      currentMode: LibraryDatabaseMode.authenticated,
      currentSyncState: const SyncState(connected: true),
    );
    var sidebarActivations = 0;

    await tester.pumpWidget(
      await buildPage(
        authProvider: auth,
        powerSyncService: service,
        screenSize: size,
        pageBuilder: (page) => Scaffold(
          body: Row(
            children: [
              SizedBox(
                width: 240,
                child: TextButton(
                  onPressed: () => sidebarActivations++,
                  child: const Text('Main sidebar'),
                ),
              ),
              Expanded(
                child: Navigator(onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => page)),
              ),
            ],
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(InkWell, 'Storage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Active server'));
    await tester.pumpAndSettle();
    final barrier = find.byType(ModalBarrier).last;
    expect(tester.getRect(barrier), Offset.zero & size);
    await tester.tapAt(tester.getCenter(find.text('Main sidebar')));
    await tester.pumpAndSettle();
    expect(sidebarActivations, 0);
    expect(find.text('Sync servers'), findsNothing);
    await tester.tap(find.text('Active server'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Official server'));
    await tester.pumpAndSettle();
    expect(find.text('Sync servers'), findsNothing);
    expect(find.text('Active server'), findsOneWidget);
  });

  testWidgets('storage sync UI shows pending writes and sync errors', (tester) async {
    final auth = await buildAuthProvider(signedIn: true);

    final service = _FakePowerSyncService(
      currentMode: LibraryDatabaseMode.authenticated,
      currentSyncState: const SyncState(connected: true, hasPendingWrites: true, uploadError: 'upload failed'),
    );

    await tester.pumpWidget(
      await buildPage(authProvider: auth, powerSyncService: service, screenSize: const Size(1200, 900)),
    );

    await tester.pumpAndSettle();
    await tester.tap(find.text('Storage').first);
    await tester.pumpAndSettle();
    expect(find.text('Sync delayed'), findsWidgets);
    expect(find.textContaining('Sync will retry automatically'), findsOneWidget);
    expect(find.text('Pending changes'), findsNothing);
    expect(find.text('Local changes pending upload'), findsNothing);

    final request = Completer<void>();
    service.reconnectRequest = request;
    final reconnect = find.widgetWithText(SettingsRow, 'Reconnect');
    final arrow = find.descendant(of: reconnect, matching: find.byIcon(Icons.chevron_right));
    final arrowPosition = tester.getRect(arrow);
    await tester.tap(find.byTooltip('Sync now'));
    await tester.pump();
    expect(find.byTooltip('Sync in progress'), findsOneWidget);
    expect(find.text('Reconnecting…'), findsOneWidget);
    expect(tester.getRect(arrow), arrowPosition);
    expect(tester.widget<Opacity>(find.descendant(of: reconnect, matching: find.byType(Opacity)).first).opacity, 1);
    await tester.tap(reconnect);
    await tester.pump();
    expect(service.reconnectCalls, 1);
    request.completeError(StateError('Server unavailable'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not start sync'), findsOneWidget);
    expect(find.byTooltip('Sync now'), findsOneWidget);
  });
}

DataStore dataStoreWithBooks(List<Book> books) {
  final repository = InMemoryBookRepository()..replaceAll(books);
  return DataStore(bookRepository: repository);
}

Book testBook({required String id, required String title, int? fileSize}) {
  return Book(id: id, title: title, author: 'Author', fileSize: fileSize, addedAt: DateTime.utc(2026, 6, 27));
}

AuthTokens _tokens() {
  return AuthTokens(
    accessToken: 'access-token',
    refreshToken: 'refresh-token',
    tokenType: 'Bearer',
    expiresIn: 3600,
    user: PapyrusUser(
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

AcquisitionCapabilities _capabilities({required bool enabled}) {
  return AcquisitionCapabilities(
    enabled: enabled,
    endpointKinds: const [],
    indexerKinds: const [],
    downloadClientKinds: const [],
    arrKinds: const [],
    arrCommands: const {},
  );
}
