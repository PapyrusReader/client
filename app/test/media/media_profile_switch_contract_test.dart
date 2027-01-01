import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:papyrus/services/metadata_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/auth/auth_models.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/data/repositories/library_repository.dart';
import 'package:papyrus/main.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/media/media_models.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/opds/opds_catalogs.dart';
import 'package:papyrus/powersync/book_metadata_sync_state.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/services/book_import_service_stub.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/auth_provider_test.dart' show FakeAuthRepository;

class _Database extends Fake implements PapyrusPowerSyncService {
  final activation = Completer<void>();
  final onlineChanges = <bool>[];
  final clears = <bool>[];

  @override
  Future<void> setOnline(bool online) async => onlineChanges.add(online);
  final started = Completer<void>();

  @override
  LibraryDatabaseMode? mode;

  @override
  Future<void> activateAuthenticated(String userId, {String? profileKey}) async {
    if (!started.isCompleted) {
      started.complete();
    }

    await activation.future;
    mode = LibraryDatabaseMode.authenticated;
  }

  @override
  Future<void> activateGuest() async {
    if (!started.isCompleted) {
      started.complete();
    }

    await activation.future;
    mode = LibraryDatabaseMode.guest;
  }

  @override
  Future<void> deactivate({bool clearAuthenticated = false}) async {
    clears.add(clearAuthenticated);
    mode = null;
  }

  @override
  Future<void> close() async {}
  @override
  Stream<LibrarySnapshot> watchLibraryIndex() => const Stream.empty();
  @override
  Future<void> refreshBookMetadataSyncState() async {}
  @override
  Future<void> retryTrackingDiscovery() async {}
  @override
  BookMetadataSyncState get bookMetadataSyncState => const BookMetadataSyncState();
  @override
  Stream<BookMetadataSyncState> get bookMetadataSyncStates => const Stream.empty();
  @override
  SyncState get syncState => const SyncState();
  @override
  Stream<SyncState> get syncStates => const Stream.empty();
}

class _Repository extends FakeAuthRepository {
  _Repository(String userId) {
    bootstrapResult = AuthTokens.fromJson({
      'access_token': 'access',
      'refresh_token': 'refresh',
      'expires_in': 3600,
      'user': {'user_id': userId, 'email_verified': true, 'connected_providers': <String>[]},
    });
  }

  final uploadStarted = Completer<void>();
  final finishUpload = Completer<void>();
  final uploaded = <MediaUploadPayload>[];

  @override
  Future<MediaStorageUsage> fetchMediaUsage() async =>
      const MediaStorageUsage(usedBytes: 0, quotaBytes: 1000, availableBytes: 1000);

  @override
  Future<MediaAsset> uploadMedia(MediaUploadPayload payload) async {
    uploaded.add(payload);
    uploadStarted.complete();
    await finishUpload.future;

    return MediaAsset(
      assetId: 'asset',
      ownerUserId: bootstrapResult!.user.userId,
      bookId: payload.bookId,
      kind: payload.kind,
      originalFilename: payload.filename,
      contentType: payload.contentType,
      extension: 'png',
      sizeBytes: payload.bytes.length,
      sha256: 'hash',
      storagePath: 'private',
    );
  }
}

class _MetadataRepository extends _Repository {
  _MetadataRepository(super.userId);

  final token = Completer<String>();
  final tokenRequested = Completer<void>();
  bool delayToken = false;

  @override
  Future<T> withFreshAccessToken<T>(Future<T> Function(String accessToken) action) async {
    if (!delayToken) {
      return action('access');
    }

    if (!tokenRequested.isCompleted) {
      tokenRequested.complete();
    }

    return action(await token.future);
  }
}

class _Importer extends BookImportService {
  final reads = <MediaStorageScope>[];
  final promotions = <MediaStorageScope>[];

  @override
  Future<Uint8List?> getPendingCoverFile(MediaStorageScope scope, String bookId) async {
    reads.add(scope);
    return Uint8List.fromList([1, 2, 3]);
  }

  @override
  Future<void> promotePendingCoverFile(
    MediaStorageScope scope, {
    required String bookId,
    required String mediaId,
  }) async {
    promotions.add(scope);
  }
}

void _serverRecoveryTests() {
  for (final alreadyOffline in [true, false]) {
    testWidgets('an HTTP profile preserves local access when offline is ${alreadyOffline ? "saved" : "chosen"}', (
      tester,
    ) async {
      const original = 'custom-d867d200d27af628';
      final servers = jsonEncode([
        {'id': original, 'url': 'http://reader.test', 'label': 'Reader', 'data_sync_url': 'http://sync.test'},
      ]);
      SharedPreferences.setMockInitialValues({
        'offline_mode': alreadyOffline,
        'sync_active_server_id': original,
        'sync_custom_servers': servers,
      });
      final prefs = await SharedPreferences.getInstance();
      final database = _Database()..activation.complete();
      final uploads = MediaUploadQueue(prefs);
      final created = <String>[];
      const library = Key('local-library');

      await tester.pumpWidget(
        Papyrus.withServices(
          prefs: prefs,
          repositoryFactory: (config, profile) {
            created.add(profile);
            return FakeAuthRepository();
          },
          database: database,
          uploads: uploads,
          importer: _Importer(),
          child: const SizedBox(key: library),
        ),
      );
      await tester.pumpAndSettle();
      if (!alreadyOffline) {
        expect(find.byKey(library), findsNothing);
        await tester.tap(find.text('Continue offline'));
        await tester.pumpAndSettle();
      }
      expect(find.byKey(library), findsOneWidget);
      final context = tester.element(find.byKey(library));
      final auth = context.read<AuthProvider>();
      final settings = context.read<SyncSettingsProvider>();
      expect(database.mode, LibraryDatabaseMode.guest);
      expect(auth.isOfflineMode, isTrue);
      expect(uploads.activeScope, isNull);
      expect(settings.activeProfileKey, original);
      expect(prefs.getString('sync_custom_servers'), servers);
      expect(prefs.getString('sync_active_server_id'), original);
      expect(() => settings.activeApiConfig, throwsA(isA<SyncSettingsException>()));
      expect(created, isEmpty);

      await auth.signOut();
      await tester.pumpAndSettle();
      expect(find.text('Reconnect your server'), findsOneWidget);
      expect(created, isEmpty);
      await _recoverServer(tester, useOfficial: alreadyOffline);
      expect(created, [alreadyOffline ? 'official' : original]);
      if (!alreadyOffline) {
        expect(settings.activeApiConfig.serverBaseUri.scheme, 'https');
      }
      expect(find.byKey(library), findsOneWidget);
      expect(auth.needsServerRecovery, isFalse);
      expect(database.clears, everyElement(isFalse));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      uploads.dispose();
    });
  }
}

Future<void> _recoverServer(WidgetTester tester, {required bool useOfficial}) async {
  if (useOfficial) {
    await tester.tap(find.text('Use official server'));
    await tester.pumpAndSettle();
  } else {
    await http.runWithClient(
      () async {
        await tester.tap(find.text('Reconnect with HTTPS'));
        await tester.pumpAndSettle();
      },
      () => MockClient((request) async {
        expect(request.url, Uri.parse('https://reader.test/v1/sync/settings'));
        return http.Response('{"data_sync_url":"https://sync.test"}', 200);
      }),
    );
  }
}

void main() {
  _serverRecoveryTests();
  _accountRecoveryTests();
  _catalogActivationTests();
  _profileSwitchTests();

  testWidgets('metadata never sends a delayed token after switching servers', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sync_custom_servers': jsonEncode([
        {'id': 'other', 'url': 'https://other.test', 'label': 'Other', 'data_sync_url': 'https://sync.other.test'},
      ]),
    });

    final prefs = await SharedPreferences.getInstance();
    final database = _Database()..activation.complete();
    final uploads = MediaUploadQueue(prefs);
    final oldRepository = _MetadataRepository('alice');
    final newRepository = _Repository('bob');
    final requests = <http.Request>[];

    final client = MockClient((request) async {
      requests.add(request);
      return http.Response('{"results":[]}', 200);
    });

    late MetadataService metadata;
    late SyncSettingsProvider settings;

    await http.runWithClient(
      () => tester.pumpWidget(
        Papyrus.withServices(
          prefs: prefs,
          repositoryFactory: (_, profile) => profile == 'official' ? oldRepository : newRepository,
          database: database,
          uploads: uploads,
          importer: _Importer(),
          child: Builder(
            builder: (context) {
              metadata = context.read<MetadataService>();
              settings = context.read<SyncSettingsProvider>();
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
      () => client,
    );

    await tester.pump();
    oldRepository.delayToken = true;
    final search = metadata.search('Alice', MetadataSource.googleBooks);
    final rejected = expectLater(search, throwsA(isA<MetadataSearchException>()));
    expect(oldRepository.tokenRequested.isCompleted, isTrue);
    settings.selectServer('other');
    await tester.pump();
    oldRepository.token.complete('old-server-token');
    await tester.pump();
    await rejected;
    expect(requests.where((request) => request.url.path.contains('/metadata/')), isEmpty);
    expect(requests.where((request) => request.headers['authorization'] == 'Bearer old-server-token'), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    uploads.dispose();
  });
}

void _accountRecoveryTests() {
  testWidgets('verification denial disconnects the account without clearing storage, and fresh sign-in reconnects', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final database = _Database()..activation.complete();
    final repository = _Repository('alice');
    late AuthProvider auth;

    await tester.pumpWidget(
      Papyrus.withServices(
        prefs: prefs,
        repositoryFactory: (_, _) => repository,
        database: database,
        uploads: MediaUploadQueue(prefs),
        importer: _Importer(),
        child: Builder(
          builder: (context) {
            auth = context.read<AuthProvider>();
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(auth.isSignedIn, isTrue);
    repository.refreshError = const AuthApiException(
      statusCode: 403,
      code: 'EMAIL_VERIFICATION_REQUIRED',
      message: 'Verify your email',
      pendingVerification: PendingVerification(email: 'alice@example.com', resendAfter: 0),
    );
    await auth.refresh();
    await tester.pumpAndSettle();
    expect(auth.hasOfflineAccount, isTrue);
    expect(database.onlineChanges, [false]);
    expect(database.clears, isEmpty);
    repository.refreshError = null;
    repository.refreshResult = repository.bootstrapResult;
    await auth.refresh();
    await tester.pumpAndSettle();
    expect(database.onlineChanges, [false, true]);
    await auth.signOut();
    await tester.pumpAndSettle();
    expect(database.clears, isNotEmpty);
    expect(database.clears, everyElement(isFalse));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

void _catalogActivationTests() {
  for (final guest in [false, true]) {
    testWidgets('catalogs wait for the ${guest ? 'guest' : 'account'} database activation', (tester) async {
      SharedPreferences.setMockInitialValues({'offline_mode': guest});
      final prefs = await SharedPreferences.getInstance();
      final database = _Database();
      final uploads = MediaUploadQueue(prefs);
      final repository = _Repository('alice');
      late OpdsCatalogs catalogs;

      await tester.pumpWidget(
        Papyrus.withServices(
          prefs: prefs,
          repositoryFactory: (_, _) => repository,
          database: database,
          uploads: uploads,
          importer: _Importer(),
          child: Builder(
            builder: (context) {
              catalogs = context.read<OpdsCatalogs>();
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      await tester.pump();
      expect(database.started.isCompleted, isTrue);
      expect(catalogs.scope, isNull);
      database.activation.complete();
      await tester.pump();
      expect(
        catalogs.scope,
        guest ? MediaStorageScope.localGuest.persistenceKey : 'official--alice',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      uploads.dispose();
    });
  }
}

void _profileSwitchTests() {
  testWidgets('a profile switch waits for upload and promotes only the captured account cover', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sync_custom_servers': jsonEncode([
        {'id': 'other', 'url': 'https://other.test', 'label': 'Other', 'data_sync_url': 'https://sync.other.test'},
      ]),
    });

    final prefs = await SharedPreferences.getInstance();
    final database = _Database()..activation.complete();
    final uploads = MediaUploadQueue(prefs);
    final oldScope = MediaStorageScope(profileKey: 'official', userId: 'alice');
    await uploads.activateScope(oldScope);
    await uploads.enqueueCover(
      book: Book(id: 'book', title: 'Book', author: 'Author', addedAt: DateTime(2026)),
      filename: 'cover.png',
      contentType: 'image/png',
    );
    final oldRepository = _Repository('alice');
    final newRepository = _Repository('bob');
    final importer = _Importer();
    final repositories = <String>[];
    late SyncSettingsProvider settings;
    late OpdsCatalogs catalogs;

    await tester.pumpWidget(
      Papyrus.withServices(
        prefs: prefs,
        repositoryFactory: (_, profile) {
          repositories.add(profile);
          return profile == 'official' ? oldRepository : newRepository;
        },
        database: database,
        uploads: uploads,
        importer: importer,
        child: Builder(
          builder: (context) {
            settings = context.read<SyncSettingsProvider>();
            catalogs = context.read<OpdsCatalogs>();
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    await tester.pump();
    expect(oldRepository.uploadStarted.isCompleted, isTrue);
    settings.selectServer('other');
    await tester.pump();
    expect(catalogs.scope, isNull);
    expect(repositories, ['official']);
    expect(uploads.activeScope, oldScope);
    oldRepository.finishUpload.complete();
    await tester.pump();
    await tester.pump();
    expect(importer.reads, [oldScope]);
    expect(importer.promotions, [oldScope]);
    expect(newRepository.uploaded, isEmpty);
    expect(uploads.activeScope, MediaStorageScope(profileKey: settings.activeProfileKey, userId: 'bob'));
    expect(catalogs.scope, uploads.activeScope!.persistenceKey);
    expect(uploads.pendingTasks, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    uploads.dispose();
  });
}
