import 'package:papyrus/services/metadata_service.dart';
import 'package:papyrus/services/reading_timer_notifications.dart';
import 'package:papyrus/providers/reading_timer_provider.dart';
import 'package:papyrus/folders/directory_access_factory.dart';
import 'package:papyrus/folders/folder_import_target.dart';
import 'package:papyrus/folders/watched_folders.dart';
import 'package:papyrus/updates/update_controller.dart';
import 'package:papyrus/widgets/profile/sync_server_recovery.dart';
import 'package:papyrus/services/reading_device_identity.dart';
import 'dart:async';
import 'package:papyrus/powersync/tracking_schema_version.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:papyrus/themes/app_accessibility.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:papyrus/acquisition/acquisition_api_client.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/auth/auth_repository.dart';
import 'package:papyrus/auth/papyrus_api_config.dart';
import 'package:papyrus/auth/token_store.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/library_view_store.dart';
import 'package:papyrus/media/cover_upload_persistence.dart';
import 'package:papyrus/media/media_cache_service.dart';
import 'package:papyrus/media/media_models.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/opds/opds_catalog_store.dart';
import 'package:papyrus/opds/opds_catalogs.dart';
import 'package:papyrus/opds/opds_downloads.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_library.dart';
import 'package:papyrus/opds/opds_resource_cache.dart';
import 'package:papyrus/services/book_import_session.dart';
import 'package:papyrus/services/library_backup.dart';
import 'package:papyrus/services/guest_account_deletion_service.dart';
import 'package:papyrus/platform/book_import_drop_registration.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/powersync/papyrus_powersync_connector.dart';
import 'package:papyrus/powersync/sync_profile_switch_queue.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/acquisition_availability_provider.dart';
import 'package:papyrus/providers/acquisition_downloads_provider.dart';
import 'package:papyrus/providers/book_storage_status_controller.dart';
import 'package:papyrus/providers/connectivity_provider.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/reader/reading_defaults.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/services/book_download_service.dart';
import 'package:papyrus/services/book_import_service_stub.dart'
    if (dart.library.js_interop) 'package:papyrus/services/book_import_service.dart';
import 'package:papyrus/providers/sidebar_provider.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'config/app_router.dart';
import 'config/page_history.dart';
import 'package:papyrus/goals/goal_calendar.dart';

Future main() async {
  WidgetsFlutterBinding.ensureInitialized();
  ensureBookImportDropPluginRegistered();
  setUrlStrategy(AppPageHistory());

  LicenseRegistry.addLicense(() async* {
    for (final family in readingFonts) {
      final folder = family.replaceAll(' ', '');
      final license = await rootBundle.loadString('fonts/$folder/OFL.txt');
      yield LicenseEntryWithLineBreaks([family], license);
    }
  });

  try {
    await GoalCalendar.deviceTimezone();
  } catch (_) {
    GoalCalendar.initialize();
  }

  final prefs = await SharedPreferences.getInstance();
  await ReadingDeviceIdentity.initialize(prefs);
  runApp(Papyrus(prefs: prefs));
}

class Papyrus extends StatefulWidget {
  final SharedPreferences prefs;

  const Papyrus({super.key, required this.prefs})
    : _repositoryFactory = null,
      _database = null,
      _uploads = null,
      _importer = null,
      _child = null;

  @visibleForTesting
  const Papyrus.withServices({
    super.key,
    required this.prefs,
    required AuthRepository Function(PapyrusApiConfig config, String profileKey) repositoryFactory,
    required PapyrusPowerSyncService database,
    required MediaUploadQueue uploads,
    required BookImportService importer,
    required Widget child,
  }) : _repositoryFactory = repositoryFactory,
       _database = database,
       _uploads = uploads,
       _importer = importer,
       _child = child;

  final AuthRepository Function(PapyrusApiConfig config, String profileKey)? _repositoryFactory;
  final PapyrusPowerSyncService? _database;
  final MediaUploadQueue? _uploads;
  final BookImportService? _importer;
  final Widget? _child;

  @override
  State<Papyrus> createState() => _PapyrusState();
}

typedef AcquisitionDownloadsGatewayFactory =
    AcquisitionDownloadsGateway Function(AuthProvider authProvider, PapyrusApiConfig config);

class AcquisitionDownloadsComposition {
  AcquisitionDownloadsComposition({
    required AuthProvider authProvider,
    required AcquisitionAvailabilityProvider availabilityProvider,
    required PapyrusApiConfig Function() activeApiConfig,
    AcquisitionDownloadsProvider? downloadsProvider,
    AcquisitionDownloadsGatewayFactory? gatewayFactory,
  }) : _authProvider = authProvider,
       _availabilityProvider = availabilityProvider,
       _activeApiConfig = activeApiConfig,
       provider = downloadsProvider ?? AcquisitionDownloadsProvider(),
       _gatewayFactory = gatewayFactory ?? _createGateway {
    _authProvider.addListener(_synchronizeAvailability);
    _availabilityProvider.addListener(_synchronizeDownloads);
    _synchronizeAvailability();
    _synchronizeDownloads();
  }

  final AuthProvider _authProvider;
  final AcquisitionAvailabilityProvider _availabilityProvider;
  final PapyrusApiConfig Function() _activeApiConfig;
  final AcquisitionDownloadsGatewayFactory _gatewayFactory;
  final AcquisitionDownloadsProvider provider;

  Uri? _downloadsServerBaseUri;
  bool _disposed = false;

  ChangeNotifierProvider<AcquisitionDownloadsProvider> providerRegistration() {
    return ChangeNotifierProvider.value(value: provider);
  }

  void handleServerChanged() {
    _availabilityProvider.clear();
    _synchronizeDownloads();
  }

  void _synchronizeAvailability() {
    if (_disposed) {
      return;
    }

    if (!_authProvider.isSignedIn || _authProvider.isOfflineMode) {
      _availabilityProvider.clear();
      _synchronizeDownloads();
      return;
    }

    unawaited(_availabilityProvider.refresh(_activeApiConfig().serverBaseUri));
  }

  void _synchronizeDownloads() {
    if (_disposed) {
      return;
    }

    if (!_authProvider.isSignedIn || _authProvider.isOfflineMode) {
      _downloadsServerBaseUri = null;
      provider.setServerManagedDownloadsReady(false);
      provider.setGateway(null);
      return;
    }

    final config = _activeApiConfig();
    final serverBaseUri = config.serverBaseUri;
    final available = _availabilityProvider.isAvailableFor(serverBaseUri);

    provider.setServerManagedDownloadsReady(_availabilityProvider.managedDownloadsReadyFor(serverBaseUri));

    if (!available) {
      _downloadsServerBaseUri = null;
      provider.setGateway(null);
      return;
    }

    if (_downloadsServerBaseUri == serverBaseUri) {
      return;
    }

    _downloadsServerBaseUri = serverBaseUri;
    provider.setGateway(_gatewayFactory(_authProvider, config));
  }

  void dispose() {
    if (_disposed) {
      return;
    }

    _disposed = true;
    _authProvider.removeListener(_synchronizeAvailability);
    _availabilityProvider.removeListener(_synchronizeDownloads);
    provider.dispose();
  }

  static AcquisitionDownloadsGateway _createGateway(AuthProvider authProvider, PapyrusApiConfig config) {
    return AuthenticatedAcquisitionDownloadsGateway(
      authProvider: authProvider,
      apiClient: AcquisitionApiClient(config: config),
    );
  }
}

class _PapyrusState extends State<Papyrus> {
  late final DataStore _dataStore;
  late final ReadingTimerProvider _readingTimer;
  late final ReadingTimerNotifications _timerNotifications;
  late final AuthProvider _authProvider;
  late final ConnectivityProvider _connectivity;
  late final AcquisitionAvailabilityProvider _acquisitionAvailabilityProvider;
  late final AcquisitionDownloadsComposition _acquisitionDownloadsComposition;
  late final PreferencesProvider _preferencesProvider;
  late final LibraryViewStore _libraryViewStore;
  late final LibraryProvider _libraryProvider;
  late final UpdateController _updateController;
  late final SyncSettingsProvider _syncSettingsProvider;
  late final MediaUploadQueue _mediaUploadQueue;
  late final BookImportService _bookImportService;
  late final WatchedFolders _watchedFolders;
  bool _folderLibraryReady = false;
  late final OpdsCatalogs _opdsCatalogs;
  late final OpdsDownloads _opdsDownloads;
  late final OpdsHttpClient _opdsHttpClient;
  late final OpdsLibrary _opdsLibrary;
  late final PapyrusPowerSyncService _powerSyncService;
  late final BookStorageStatusController _bookStorageStatusController;
  late final PapyrusApiConfig _officialApiConfig;
  AuthRepository? _connectedRepository;
  AuthRepository get _authRepository =>
      _connectedRepository ?? (throw const SyncSettingsException('Reconnect your server to sync.'));
  late String _activeProfileKey;
  late final SyncProfileSwitchQueue _profileSwitchQueue;
  late final AppRouter _appRouter;
  bool _switchingSyncProfile = false;
  Future<void>? _authStateOperation;
  bool _authStateUpdateQueued = false;
  bool _authSyncSuspended = false;

  @override
  void initState() {
    super.initState();
    _officialApiConfig = PapyrusApiConfig.fromEnvironment();
    _syncSettingsProvider = SyncSettingsProvider(widget.prefs, officialConfig: _officialApiConfig);
    _activeProfileKey = _syncSettingsProvider.activeProfileKey;
    if (_syncSettingsProvider.activeCustomServer?.canConnect != false) {
      _connectedRepository = _buildAuthRepository(_syncSettingsProvider.activeApiConfig, _activeProfileKey);
    }

    _profileSwitchQueue = SyncProfileSwitchQueue(
      initialProfileKey: _connectedRepository == null ? null : _activeProfileKey,
      onError: (error, stackTrace) {
        FlutterError.reportError(
          FlutterErrorDetails(exception: error, stack: stackTrace, library: 'papyrus sync profile lifecycle'),
        );
      },
    );

    _dataStore = DataStore();
    _preferencesProvider = PreferencesProvider(widget.prefs);
    _libraryViewStore = LibraryViewStore(widget.prefs);
    _libraryProvider = LibraryProvider(
      dataStore: _dataStore,
      preferences: _preferencesProvider,
      viewStore: _libraryViewStore,
    );
    _updateController = UpdateController(preferences: widget.prefs)..start();
    _mediaUploadQueue = widget._uploads ?? MediaUploadQueue(widget.prefs, onWorkAvailable: _processMediaUploads);
    _bookImportService = widget._importer ?? BookImportService();
    _authProvider = AuthProvider(widget.prefs, repository: _connectedRepository, profileKey: _activeProfileKey);
    _acquisitionAvailabilityProvider = AcquisitionAvailabilityProvider(authProvider: _authProvider);

    _acquisitionDownloadsComposition = AcquisitionDownloadsComposition(
      authProvider: _authProvider,
      availabilityProvider: _acquisitionAvailabilityProvider,
      activeApiConfig: () => _syncSettingsProvider.activeApiConfig,
    );

    _connectivity = ConnectivityProvider(
      uploads: _mediaUploadQueue,
      availability: _acquisitionAvailabilityProvider,
      recover: _recoverOnlineServices,
    );

    _powerSyncService =
        widget._database ??
        PapyrusPowerSyncService(
          deleteCachedCover: _bookImportService.deleteCoverFile,
          resolveRestore: _authProvider.resolveRestore,
          clearReplacedDownloads: (scope, ids) async {
            try {
              await _bookImportService.clearCachedBookFiles(ids);
              await _bookImportService.clearCachedCovers(scope);
            } catch (_) {
              throw const BackupFailure('Library restored. Some old downloads could not be removed from this device.');
            }
          },
          recoverLocalFiles: (library) => LibraryBackup.recover(library, _bookImportService),
          trackingCapability: () => fetchTrackingCapability(_syncSettingsProvider.activeApiConfig),
          connectorFactory: () => PapyrusPowerSyncConnector(
            supportsStatisticsReset: () => _powerSyncService.supportsStatisticsReset,
            supportsArchivedGoalDeletion: () => _powerSyncService.supportsArchivedGoalDeletion,
            supportsTracking: () => _powerSyncService.supportsTracking,
            supportsCompactActivity: () => _powerSyncService.supportsCompactActivity,
            trackingSchemaVersion: () => _powerSyncService.trackingSchemaVersion,
            authRepository: _authRepository,
            config: _syncSettingsProvider.activeApiConfig,
            onUploadComplete: () async {
              await _powerSyncService.refreshBookMetadataSyncState();
              await _processMediaUploads();
            },
          ),
        );

    _watchedFolders = WatchedFolders(
      access: createDirectoryAccess(),
      deleteStagedFile: _bookImportService.deleteBookFile,
      libraryReady: () =>
          _dataStore.isLoaded &&
          !_switchingSyncProfile &&
          !_authProvider.isDeletingGuestAccount &&
          _watchedFolders.scope == (_mediaUploadQueue.activeScope ?? MediaStorageScope.localGuest).persistenceKey,
      captureTarget: () => LibraryFolderImportTarget(
        store: _dataStore,
        queue: _mediaUploadQueue,
        importer: _bookImportService,
        auth: _authProvider,
        database: _powerSyncService,
      ),
    );
    _dataStore.withBookExclusions = _watchedFolders.withBookExclusions;
    _dataStore.addListener(_handleFolderLibraryReady);

    _bookStorageStatusController = BookStorageStatusController(
      authProvider: _authProvider,
      powerSyncService: _powerSyncService,
      mediaUploadQueue: _mediaUploadQueue,
      hasBookFile: _bookImportService.hasBookFile,
    );

    _opdsLibrary = OpdsLibrary(widget.prefs, dataStore: _dataStore);
    final opdsCache = OpdsResourceCache(widget.prefs);
    _opdsCatalogs = OpdsCatalogs(
      OpdsCatalogStore(widget.prefs),
      library: _opdsLibrary,
      cache: opdsCache,
      preferences: _preferencesProvider,
    );
    _opdsHttpClient = OpdsHttpClient(apiConfig: () => _syncSettingsProvider.activeApiConfig, cache: opdsCache);

    _opdsDownloads = OpdsDownloads(
      library: _opdsLibrary,
      httpClient: _opdsHttpClient,
      captureImport: () => BookImportSession.capture(
        dataStore: _dataStore,
        queue: _mediaUploadQueue,
        importService: _bookImportService,
        authProvider: _authProvider,
        powerSyncService: _powerSyncService,
      ),
    );

    _opdsCatalogs.addListener(_opdsDownloads.reset);
    unawaited(_dataStore.attachBookRepository(_powerSyncService));

    _appRouter = AppRouter(
      updateController: _updateController,
      authProvider: _authProvider,
      preferencesProvider: _preferencesProvider,
      syncSettingsProvider: _syncSettingsProvider,
      acquisitionAvailabilityProvider: _acquisitionAvailabilityProvider,
    );

    if (urlStrategy case final AppPageHistory history) {
      history.routeInformationProvider = _appRouter.router.routeInformationProvider;
    }

    _readingTimer = ReadingTimerProvider(_dataStore);
    _timerNotifications = ReadingTimerNotifications(
      _readingTimer,
      onOpen: () => _appRouter.router.go('/library/timer'),
    );

    _authProvider.addListener(_syncPowerSyncAuthState);
    _syncSettingsProvider.addListener(_handleSyncSettingsChanged);
    _syncPowerSyncAuthState();
  }

  @override
  void dispose() {
    if (urlStrategy case final AppPageHistory history) {
      history.routeInformationProvider = null;
    }

    _connectivity.dispose();
    _timerNotifications.dispose();
    _readingTimer.dispose();
    _dataStore.removeListener(_handleFolderLibraryReady);
    _watchedFolders.dispose();
    _authProvider.removeListener(_syncPowerSyncAuthState);
    _syncSettingsProvider.removeListener(_handleSyncSettingsChanged);
    unawaited(_disposeDataServices());
    _bookStorageStatusController.dispose();
    _opdsCatalogs.removeListener(_opdsDownloads.reset);
    _opdsDownloads.dispose();
    _opdsLibrary.dispose();
    _opdsCatalogs.dispose();
    _opdsHttpClient.cache?.dispose();
    _bookImportService.dispose();
    _acquisitionDownloadsComposition.dispose();
    _acquisitionAvailabilityProvider.dispose();
    _authProvider.dispose();
    _syncSettingsProvider.dispose();
    _libraryProvider.dispose();
    _preferencesProvider.dispose();
    _updateController.dispose();
    super.dispose();
  }

  AuthRepository _buildAuthRepository(PapyrusApiConfig config, String profileKey) {
    final factory = widget._repositoryFactory;

    if (factory != null) {
      return factory(config, profileKey);
    }

    final namespace = SyncSettingsProvider.credentialNamespace(config, profileKey);
    final tokenStore = TokenStore(SecureRefreshTokenStorage.scoped(namespace));

    return AuthRepository(
      apiClient: AuthApiClient(config: config),
      tokenStore: tokenStore,
    );
  }

  Future<void> _disposeDataServices() async {
    _opdsDownloads.reset();
    await _dataStore.disposeBookRepository();
    await _powerSyncService.close();
  }

  void _handleFolderLibraryReady() {
    final ready = _dataStore.isLoaded;

    if (ready && !_folderLibraryReady) {
      _watchedFolders.schedule();
    }

    _folderLibraryReady = ready;
  }

  void _syncPowerSyncAuthState() {
    _watchedFolders.invalidate();
    _updateLibraryScope();

    if (_authStateOperation != null) {
      _authStateUpdateQueued = true;
      return;
    }

    final operation = _drainAuthStateUpdates();
    _authStateOperation = operation;

    operation.then(
      (_) => _clearAuthStateOperation(operation),
      onError: (Object error, StackTrace stackTrace) {
        _clearAuthStateOperation(operation);

        FlutterError.reportError(
          FlutterErrorDetails(exception: error, stack: stackTrace, library: 'papyrus media/auth lifecycle'),
        );
      },
    );
  }

  Future<void> _drainAuthStateUpdates() async {
    do {
      _authStateUpdateQueued = false;
      await _applyPowerSyncAuthState();
    } while (_authStateUpdateQueued);
  }

  Future<void> _applyPowerSyncAuthState() async {
    final user = _authProvider.user;
    final profileKey = _activeProfileKey;

    if (user != null && !_authProvider.isOfflineMode && !_authProvider.isSignedIn) {
      await _watchedFolders.suspend();
      await _mediaUploadQueue.activateScope(MediaStorageScope(profileKey: profileKey, userId: user.userId));

      if (_authProvider.pendingVerification != null && _powerSyncService.mode != null && !_authSyncSuspended) {
        _authSyncSuspended = true;
        await _powerSyncService.setOnline(false);
      }

      return;
    }

    if (user != null && !_authProvider.isOfflineMode) {
      final userId = user.userId;
      final scope = MediaStorageScope(profileKey: profileKey, userId: userId);
      await _mediaUploadQueue.activateScope(scope);
      await _powerSyncService.activateAuthenticated(userId, profileKey: profileKey);

      if (_authSyncSuspended && _authProvider.isSignedIn && _authProvider.user?.userId == userId) {
        _authSyncSuspended = false;
        await _powerSyncService.setOnline(true);
      }

      if (mounted &&
          !_switchingSyncProfile &&
          _activeProfileKey == profileKey &&
          _syncSettingsProvider.activeProfileKey == profileKey &&
          _authProvider.isSignedIn &&
          _authProvider.user?.userId == userId &&
          !_authProvider.isOfflineMode) {
        _connectivity.activate(scope, _authRepository, _powerSyncService.syncStates);
        _opdsCatalogs.setScope(scope.persistenceKey);
        unawaited(_watchedFolders.activate(scope.persistenceKey));
      }

      await _refreshMediaUsage();
      await _processMediaUploads();
      return;
    }

    if (_authProvider.isOfflineMode) {
      _authSyncSuspended = false;
      await _mediaUploadQueue.activateScope(null);
      await _powerSyncService.activateGuest();

      if (_authProvider.isOfflineMode &&
          !_switchingSyncProfile &&
          _activeProfileKey == profileKey &&
          _syncSettingsProvider.activeProfileKey == profileKey) {
        _opdsCatalogs.setScope(MediaStorageScope.localGuest.persistenceKey);
        unawaited(_watchedFolders.activate(MediaStorageScope.localGuest.persistenceKey));
      }

      return;
    }

    await _watchedFolders.suspend();
    unawaited(_watchedFolders.activate(null));
    await _mediaUploadQueue.activateScope(null);

    if (!_authProvider.isBootstrapping && _powerSyncService.mode != null) {
      await _powerSyncService.deactivate(clearAuthenticated: false);
    }
  }

  void _clearAuthStateOperation(Future<void> operation) {
    if (identical(_authStateOperation, operation)) {
      _authStateOperation = null;
    }

    if (_authStateUpdateQueued) {
      _syncPowerSyncAuthState();
    }
  }

  void _handleSyncSettingsChanged() {
    if (_syncSettingsProvider.activeCustomServer?.canConnect == false) {
      return;
    }

    _acquisitionDownloadsComposition.handleServerChanged();
    final nextProfileKey = _syncSettingsProvider.activeProfileKey;
    final nextConfig = _syncSettingsProvider.activeApiConfig;

    if (nextProfileKey != _activeProfileKey) {
      _updateLibraryScope();
    }

    _profileSwitchQueue.request(nextProfileKey, () => _switchActiveSyncProfile(nextProfileKey, nextConfig));
  }

  Future<void> _switchActiveSyncProfile(String nextProfileKey, PapyrusApiConfig nextConfig) async {
    _switchingSyncProfile = true;
    await _watchedFolders.suspend();
    unawaited(_watchedFolders.activate(null));

    try {
      await _mediaUploadQueue.waitUntilIdle();
      await _mediaUploadQueue.activateScope(null);
      await _powerSyncService.deactivate(clearAuthenticated: false);
      _authSyncSuspended = false;
      _connectedRepository = _buildAuthRepository(nextConfig, nextProfileKey);
      _activeProfileKey = nextProfileKey;
      await _authProvider.replaceRepository(
        _authRepository,
        profileKey: nextProfileKey,
        bootstrapNewRepository: !_authProvider.isOfflineMode,
      );
      unawaited(_refreshMediaUsage());
    } finally {
      _switchingSyncProfile = false;
      _syncPowerSyncAuthState();
    }
  }

  void _updateLibraryScope() {
    String? scope;
    final user = _authProvider.user;

    if (!_switchingSyncProfile &&
        _activeProfileKey == _syncSettingsProvider.activeProfileKey &&
        !_authProvider.isBootstrapping) {
      if (_authProvider.isOfflineMode) {
        scope = MediaStorageScope.localGuest.persistenceKey;
      } else if (user != null) {
        scope = MediaStorageScope(profileKey: _activeProfileKey, userId: user.userId).persistenceKey;
      }
    }

    if (!_authProvider.isSignedIn || scope != _connectivity.scope?.persistenceKey) {
      _connectivity.deactivate();
    }

    _libraryProvider.setViewScope(_authProvider.isDeletingGuestAccount ? null : scope);

    // Catalogs become available once the matching database is active.
    if (_opdsCatalogs.scope != scope || _authProvider.hasOfflineAccount) {
      _opdsCatalogs.setScope(null);
    }
  }

  Future<void> _recoverOnlineServices() async {
    final downloads = _acquisitionDownloadsComposition.provider;

    await Future.wait([
      _powerSyncService.retryTrackingDiscovery(),
      if (_mediaUploadQueue.needsRetry) _processMediaUploads(),
      if (_acquisitionAvailabilityProvider.retryNeeded)
        _acquisitionAvailabilityProvider.refresh(_syncSettingsProvider.activeApiConfig.serverBaseUri, force: true)
      else if (downloads.isConfigured) ...[
        downloads.refreshConfiguration(),
        downloads.refreshJobs(),
      ],
    ]);
  }

  Future<void> _refreshMediaUsage() async {
    if (!_authProvider.isSignedIn || _authProvider.isOfflineMode) {
      return;
    }

    final repository = _authRepository;

    try {
      await _mediaUploadQueue.refreshUsage(repository.fetchMediaUsage);
    } catch (_) {
      // Usage is informational; failed refresh must not block data sync.
    }
  }

  Future<void> _processMediaUploads() async {
    if (_switchingSyncProfile || !_authProvider.isSignedIn || _authProvider.isOfflineMode) {
      return;
    }

    final user = _authProvider.user;

    if (user == null) {
      return;
    }

    final profileKey = _activeProfileKey;
    final repository = _authRepository;
    final scope = MediaStorageScope(profileKey: profileKey, userId: user.userId);

    if (_mediaUploadQueue.activeScope != scope) {
      await _mediaUploadQueue.activateScope(scope);
    }

    if (_switchingSyncProfile || profileKey != _activeProfileKey || !identical(repository, _authRepository)) {
      return;
    }

    await _mediaUploadQueue.processPending(
      dataStore: _dataStore,
      readBookFile: _bookImportService.getBookFile,
      readPendingCover: _bookImportService.getPendingCoverFile,
      uploadMedia: (payload) => uploadAndPersistCover(
        scope: scope,
        payload: payload,
        uploadMedia: (payload) => _uploadMedia(repository, payload),
        promotePendingCover: _bookImportService.promotePendingCoverFile,
        onPromotionError: (error, stackTrace) {
          FlutterError.reportError(
            FlutterErrorDetails(exception: error, stack: stackTrace, library: 'papyrus cover promotion'),
          );
        },
      ),
    );

    if (identical(repository, _authRepository) && _mediaUploadQueue.activeScope == scope) {
      await _refreshMediaUsage();
    }
  }

  Future<MediaAsset> _uploadMedia(AuthRepository repository, MediaUploadPayload payload) async {
    await _powerSyncService.refreshBookMetadataSyncState();
    if (_switchingSyncProfile || !identical(repository, _authRepository)) {
      throw StateError('Upload profile changed');
    }
    final pendingAtStart = _powerSyncService.bookMetadataSyncState.isPending(payload.bookId);

    try {
      return await repository.uploadMedia(payload);
    } on AuthApiException catch (error) {
      if (error.statusCode == 409) {
        throw const MediaUploadException.storageFull();
      }

      // An offline import can reach the media endpoint before its book row.
      if (error.statusCode == 404) {
        await _powerSyncService.refreshBookMetadataSyncState();

        if (pendingAtStart || _powerSyncService.bookMetadataSyncState.isPending(payload.bookId)) {
          rethrow;
        }
      }

      if (error.statusCode >= 400 && error.statusCode < 500 && !const {401, 408, 429}.contains(error.statusCode)) {
        throw const MediaUploadException.rejected();
      }

      rethrow;
    }
  }

  MetadataServer _metadataServer() {
    final profileKey = _activeProfileKey;
    final config = _syncSettingsProvider.activeApiConfig;

    void requireActiveProfile() {
      if (_switchingSyncProfile ||
          profileKey != _activeProfileKey ||
          profileKey != _syncSettingsProvider.activeProfileKey) {
        throw const MetadataSearchException('The active server changed. Please search again.');
      }
    }

    requireActiveProfile();

    if (!_authProvider.isSignedIn) {
      return MetadataServer(config: config);
    }

    return MetadataServer(
      config: config,
      authorize: (request) async {
        requireActiveProfile();

        final response = await _authProvider.withFreshAccessToken((token) {
          requireActiveProfile();
          return request(token);
        });

        requireActiveProfile();
        return response;
      },
    );
  }

  Widget _withServerRecovery(BuildContext context, Widget? app) {
    final recover = context.select((AuthProvider auth) => auth.needsServerRecovery && !auth.isOfflineMode);
    final server = _syncSettingsProvider.activeCustomServer;

    if (!recover || server == null) {
      return app!;
    }

    return SyncServerRecovery(
      settings: _syncSettingsProvider,
      server: server,
      eink: _preferencesProvider.isEinkMode,
      onContinueOffline: () => _authProvider.setOfflineMode(true),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        // Core data store - single source of truth
        ChangeNotifierProvider.value(value: _dataStore),
        ChangeNotifierProvider.value(value: _readingTimer),
        ChangeNotifierProvider.value(value: _mediaUploadQueue),
        ChangeNotifierProvider.value(value: _watchedFolders),
        ChangeNotifierProvider.value(value: _syncSettingsProvider),
        ChangeNotifierProvider.value(value: _bookStorageStatusController),
        Provider.value(value: _powerSyncService),
        Provider.value(value: _bookImportService),
        Provider(
          create: (_) => MetadataService(server: _metadataServer),
          dispose: (_, service) => service.close(),
        ),
        Provider(
          create: (_) => GuestAccountDeletionService(
            auth: _authProvider,
            library: _powerSyncService,
            files: _bookImportService,
            catalogs: _opdsCatalogs,
            views: _libraryViewStore,
            downloads: _opdsDownloads,
            folders: _watchedFolders,
          ),
        ),
        ChangeNotifierProvider.value(value: _opdsCatalogs),
        ChangeNotifierProvider.value(value: _opdsDownloads),
        Provider.value(value: _opdsHttpClient),
        Provider(create: _createBookDownloadService),
        Provider(create: _createMediaCacheService),
        StreamProvider<SyncState>.value(value: _powerSyncService.syncStates, initialData: _powerSyncService.syncState),
        // Auth and UI state providers
        ChangeNotifierProvider.value(value: _authProvider),
        ChangeNotifierProvider.value(value: _connectivity),
        ChangeNotifierProvider.value(value: _acquisitionAvailabilityProvider),
        _acquisitionDownloadsComposition.providerRegistration(),
        ChangeNotifierProvider(create: (_) => SidebarProvider()),
        ChangeNotifierProvider.value(value: _libraryProvider),
        ChangeNotifierProvider.value(value: _preferencesProvider),
        ChangeNotifierProvider.value(value: _updateController),
      ],
      builder: _withServerRecovery,
      child:
          widget._child ??
          Consumer<PreferencesProvider>(
            builder: (context, preferencesProvider, child) {
              final isEink = preferencesProvider.isEinkMode;
              final lightTheme = preferencesProvider.increaseContrast ? AppTheme.highContrastLight : AppTheme.light;
              final darkTheme = preferencesProvider.increaseContrast ? AppTheme.highContrastDark : AppTheme.dark;

              return MaterialApp.router(
                title: 'Papyrus',
                debugShowCheckedModeBanner: false,
                theme: AppTheme.withTypography(
                  isEink ? AppTheme.eink : lightTheme,
                  dyslexiaFont: preferencesProvider.dyslexiaFont,
                ),
                darkTheme: AppTheme.withTypography(
                  isEink ? AppTheme.eink : darkTheme,
                  dyslexiaFont: preferencesProvider.dyslexiaFont,
                ),
                highContrastTheme: AppTheme.withTypography(
                  isEink ? AppTheme.eink : AppTheme.highContrastLight,
                  dyslexiaFont: preferencesProvider.dyslexiaFont,
                ),
                highContrastDarkTheme: AppTheme.withTypography(
                  isEink ? AppTheme.eink : AppTheme.highContrastDark,
                  dyslexiaFont: preferencesProvider.dyslexiaFont,
                ),
                themeMode: isEink ? ThemeMode.light : preferencesProvider.themeMode,
                themeAnimationDuration:
                    isEink || preferencesProvider.reduceAnimations || MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : kThemeAnimationDuration,
                builder: (context, child) => AppAccessibilityScope(
                  preferences: preferencesProvider,
                  child: child!,
                ),
                routerConfig: _appRouter.router,
              );
            },
          ),
    );
  }
}

BookDownloadService _createBookDownloadService(BuildContext _) => const BookDownloadService();

MediaCacheService _createMediaCacheService(BuildContext _) => MediaCacheService();
