import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/library_repository.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/providers/goals_provider.dart';
import 'package:papyrus/powersync/library_database.dart';
import 'package:papyrus/powersync/papyrus_schema.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:path/path.dart' as path;
import 'package:powersync/powersync.dart';

class OfflineConnector extends PowerSyncBackendConnector {
  @override
  Future<PowerSyncCredentials?> fetchCredentials() async => null;

  @override
  Future<void> uploadData(PowerSyncDatabase database) async {}
}

Book _book(String id) {
  return Book(id: id, title: 'Persistent guest book', author: 'Author', addedAt: DateTime.utc(2026, 1, 1));
}

SyncStatus _syncStatus({required bool hasSynced, Object? downloadError}) {
  // The SDK exposes its internal status constructor for simulated sync transitions.
  // ignore: invalid_use_of_internal_member
  return SyncStatus(
    connected: false,
    connecting: false,
    lastSyncedAt: hasSynced ? DateTime.utc(2026) : null,
    downloadProgress: null,
    downloading: false,
    uploading: false,
    downloadError: downloadError,
    uploadError: null,
    priorityStatusEntries: const [],
    streamSubscriptions: null,
    lastAppliedCheckpoint: null,
  );
}

void main() {
  test('account filenames preserve UUID libraries and distinguish ambiguous identities', () {
    final name = PapyrusPowerSyncService.accountDatabaseName;
    const user = '12345678-1234-1234-1234-123456789abc';

    for (final profile in ['official', 'custom-0123456789abcdef']) {
      expect(name(profile, user), 'papyrus-account-$profile-$user.db');
    }

    expect(name('official', 'x/y'), isNot(name('official', 'x_y')));
    expect(name('one-two', 'three'), isNot(name('one', 'two-three')));
    expect(name('official', 'A').toLowerCase(), isNot(name('official', 'a').toLowerCase()));
  });

  late Directory directory;

  test('pending refresh does not supersede a transport status event', () {
    final revisions = SyncStateRevisionCoordinator();
    final transportRevision = revisions.beginTransportUpdate();
    expect(revisions.observeForPendingRefresh(), transportRevision);
    expect(revisions.isCurrent(transportRevision), isTrue);
    revisions.beginTransportUpdate();
    expect(revisions.isCurrent(transportRevision), isFalse);
  });

  test('late subscribers receive the current sync state', () async {
    final updates = StreamController<SyncState>.broadcast(sync: true);
    addTearDown(updates.close);
    var current = const SyncState();
    current = const SyncState(connected: true);
    updates.add(current);
    final received = await streamWithCurrentValue(currentValue: () => current, updates: updates.stream).first;
    expect(received.connected, isTrue);
  });

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('papyrus-powersync-test-');
  });

  tearDown(() async {
    if (directory.existsSync()) {
      await directory.delete(recursive: true);
    }
  });

  PapyrusPowerSyncService service({bool connectAuthenticated = false}) {
    return PapyrusPowerSyncService(
      connectorFactory: OfflineConnector.new,
      connectAuthenticated: connectAuthenticated,
      pathResolver: (mode, profileKey, userId) async => path.join(
        directory.path,
        mode == LibraryDatabaseMode.guest ? 'guest.db' : 'account-${profileKey ?? 'default'}-${userId ?? 'none'}.db',
      ),
    );
  }

  test('guest books persist when the service is reopened', () async {
    final first = service();
    await first.activateGuest();
    await first.upsert(_book('guest-book'));
    await first.close();
    final second = service();
    await second.activateGuest();
    expect((await second.getById('guest-book'))?.title, 'Persistent guest book');
    await second.close();
  });

  test('profile switches clear stale books without exposing a loaded empty library', () async {
    final allowSwitch = Completer<void>();

    final first = PapyrusPowerSyncService(
      connectorFactory: OfflineConnector.new,
      connectAuthenticated: false,
      pathResolver: (mode, profileKey, userId) async {
        if (profileKey == 'second') {
          await allowSwitch.future;
        }

        return path.join(directory.path, '$profileKey.db');
      },
    );

    final store = DataStore(bookRepository: first);
    final states = <LibrarySnapshot>[];
    final subscription = first.watchLibrary().listen(states.add);
    await first.activateAuthenticated('user-one', profileKey: 'first');
    await first.upsert(_book('first-book'));
    await first.watchLibrary().firstWhere((snapshot) => snapshot.books.isNotEmpty);
    expect(store.isLoaded, isTrue);
    states.clear();
    final switching = first.activateAuthenticated('user-one', profileKey: 'second');
    await first.watchLibrary().firstWhere((snapshot) => !snapshot.isLoaded);
    expect(store.books, isEmpty);
    expect(store.isLoaded, isFalse);
    expect(states, isNotEmpty);
    expect(states.every((snapshot) => !snapshot.isLoaded), isTrue);
    expect((await first.watchLibrary().first).isLoaded, isFalse);
    allowSwitch.complete();
    await switching;
    await store.waitUntilLoaded();
    expect(store.books, isEmpty);
    await subscription.cancel();
    await store.disposeBookRepository();
    store.dispose();
    await first.close();
  });

  test('an empty account waits for its first sync checkpoint before becoming empty', () async {
    final first = service(connectAuthenticated: true);
    final store = DataStore(bookRepository: first);
    await first.activateAuthenticated('user-one');
    await first.watchLibrary().firstWhere((snapshot) => !snapshot.isLoaded);
    expect(store.isLoaded, isFalse);
    final database = (first.trackingRepository as LibraryDatabase).database;

    // Stop transport events from replacing the simulated status during the snapshot read.
    await database.disconnect();

    // The SDK exposes setStatus specifically for tests of sync transitions.
    // ignore: invalid_use_of_protected_member, invalid_use_of_internal_member
    database.setStatus(_syncStatus(hasSynced: true));
    await store.waitUntilLoaded();
    expect(store.isLoaded, isTrue);
    expect(store.books, isEmpty);
    await store.disposeBookRepository();
    store.dispose();
    await first.close();
  });

  test('first-sync failure remains distinct from an empty library and recovers', () async {
    final first = service(connectAuthenticated: true);
    final store = DataStore(bookRepository: first);
    final goals = GoalsProvider(watchClock: false)..attach(store);
    addTearDown(goals.dispose);
    await first.activateAuthenticated('user-one');
    await first.watchLibrary().firstWhere((snapshot) => !snapshot.isLoaded);
    final database = (first.trackingRepository as LibraryDatabase).database;

    // Stop transport events from replacing the simulated status during the snapshot read.
    await database.disconnect();
    final failure = StateError('Connection unavailable');

    // ignore: invalid_use_of_protected_member, invalid_use_of_internal_member
    database.setStatus(_syncStatus(hasSynced: false, downloadError: failure));
    // A cached transport error can still precede the simulated status.
    await first.watchLibrary().firstWhere((snapshot) => identical(snapshot.loadError, failure));
    expect(store.isLoaded, isFalse);
    expect(store.libraryLoadError, same(failure));
    expect(goals.isLoading, isFalse);
    expect(goals.error, 'Your reading goals will appear when the connection is restored.');
    await first.upsert(_book('downloaded-book'));

    // ignore: invalid_use_of_protected_member, invalid_use_of_internal_member
    database.setStatus(_syncStatus(hasSynced: true));
    await store.waitUntilLoaded();
    expect(store.books.single.id, 'downloaded-book');
    expect(store.libraryLoadError, isNull);
    expect(goals.error, isNull);
    expect(goals.isLoading, isFalse);
    await store.disposeBookRepository();
    store.dispose();
    await first.close();
  });

  test('first sync reads checkpoint data before publishing a ready snapshot', () async {
    final first = service(connectAuthenticated: true);
    final states = <LibrarySnapshot>[];
    final subscription = first.watchLibrary().listen(states.add);
    await first.activateAuthenticated('user-one');
    await first.watchLibrary().firstWhere((snapshot) => !snapshot.isLoaded);
    final database = (first.trackingRepository as LibraryDatabase).database;

    // Stop transport events from replacing the simulated status during the snapshot read.
    await database.disconnect();

    await database.execute(
      'INSERT INTO books (id, title, author, added_at) VALUES (?, ?, ?, ?)',
      ['synced-book', 'Synced book', 'Author', DateTime.utc(2026).toIso8601String()],
    );

    // ignore: invalid_use_of_protected_member, invalid_use_of_internal_member
    database.setStatus(_syncStatus(hasSynced: true));
    final ready = await first.watchLibrary().firstWhere((snapshot) => snapshot.isLoaded);
    expect(ready.books.single.id, 'synced-book');
    expect(states.where((snapshot) => snapshot.isLoaded && snapshot.books.isEmpty), isEmpty);
    await subscription.cancel();
    await first.close();
  });

  test('cached books are ready without waiting for a network connection', () async {
    final first = service();
    await first.activateAuthenticated('user-one');
    await first.upsert(_book('cached-book'));
    await first.close();
    final reopened = service(connectAuthenticated: true);
    final states = <LibrarySnapshot>[];
    final subscription = reopened.watchLibrary().listen(states.add);
    final store = DataStore(bookRepository: reopened);
    await reopened.activateAuthenticated('user-one');
    await store.waitUntilLoaded();
    expect(store.books.single.id, 'cached-book');
    expect(states.where((snapshot) => snapshot.isLoaded && snapshot.books.isEmpty), isEmpty);
    await subscription.cancel();
    await store.disposeBookRepository();
    store.dispose();
    await reopened.close();
  });

  test('getById waits for database activation', () async {
    final allowPathResolution = Completer<void>();

    final first = PapyrusPowerSyncService(
      connectorFactory: OfflineConnector.new,
      connectAuthenticated: false,
      pathResolver: (mode, profileKey, userId) async {
        await allowPathResolution.future;
        return path.join(directory.path, 'delayed-guest.db');
      },
    );

    final activation = first.activateGuest();
    final lookup = first.getById('missing-book');
    allowPathResolution.complete();
    await activation;
    expect(await lookup, isNull);
    await first.close();
  });

  test('activation emits the database snapshot instead of a synthetic empty snapshot', () async {
    final allowPathResolution = Completer<void>();
    final firstSnapshot = Completer<List<Book>>();

    final first = PapyrusPowerSyncService(
      connectorFactory: OfflineConnector.new,
      connectAuthenticated: false,
      pathResolver: (mode, profileKey, userId) async {
        await allowPathResolution.future;
        return path.join(directory.path, 'snapshot-guest.db');
      },
    );

    final subscription = first.watchAll().listen((books) {
      if (!firstSnapshot.isCompleted) {
        firstSnapshot.complete(books);
      }
    });

    final activation = first.activateGuest();
    await Future<void>.delayed(Duration.zero);
    expect(firstSnapshot.isCompleted, isFalse);
    allowPathResolution.complete();
    await activation;
    expect(await firstSnapshot.future, isEmpty);
    await subscription.cancel();
    await first.close();
  });

  test('authenticated books are cleared on deactivation', () async {
    final first = service();
    await first.activateAuthenticated('user-one');
    await first.upsert(_book('account-book'));
    await first.deactivate();
    await first.close();
    final second = service();
    await second.activateAuthenticated('user-one');
    expect(await second.getById('account-book'), isNull);
    await second.close();
  });

  test('authenticated writes expose the affected book as pending', () async {
    final first = service();
    await first.activateAuthenticated('user-one');
    await first.upsert(_book('account-book'));
    expect(first.bookMetadataSyncState.pendingBookIds, contains('account-book'));
    await first.close();
  });

  test('clearGuestLibrary removes only guest-local books', () async {
    final first = service();
    await first.activateGuest();
    await first.upsert(_book('guest-book'));
    await first.clearGuestLibrary(
      deleteFiles: (books) async {
        expect(books.map((book) => book.id), ['guest-book']);
      },
    );
    expect(await first.getById('guest-book'), isNull);
    await first.close();
  });

  test('clearGuestLibrary retains records when file cleanup fails and permits retry', () async {
    final first = service();
    await first.activateGuest();
    await first.upsert(_book('guest-book'));

    await expectLater(
      first.clearGuestLibrary(deleteFiles: (_) async => throw StateError('Storage unavailable')),
      throwsStateError,
    );

    expect(await first.getById('guest-book'), isNotNull);

    await first.clearGuestLibrary(
      deleteFiles: (books) async => expect(books.map((book) => book.id), ['guest-book']),
    );

    expect(await first.getById('guest-book'), isNull);
    await first.close();
  });

  test('account backups and cache clearing protect unsynced changes and reject the wrong profile', () async {
    final first = service();
    await first.activateAuthenticated('user-one');
    await first.upsert(_book('account-book'));
    for (final profile in ['official', 'other']) {
      final scope = MediaStorageScope(profileKey: profile, userId: 'user-one');
      await expectLater(first.checkAccountBackup(scope), throwsStateError);
      await expectLater(
        first.clearAuthenticatedCache(
          scope: scope,
          deleteFiles: (_) async => fail('Unsafe cache clear'),
        ),
        throwsStateError,
      );
    }
    expect(await first.getById('account-book'), isNotNull);
    await first.close();
  });

  test('a failed cache clear does not cancel a queued account change', () async {
    final first = service();
    addTearDown(first.close);
    await first.activateAuthenticated('user-one');
    final started = Completer<void>();
    final release = Completer<void>();
    final clearing = first.clearAuthenticatedCache(
      scope: MediaStorageScope(profileKey: 'official', userId: 'user-one'),
      deleteFiles: (_) async {
        started.complete();
        await release.future;
        throw StateError('Storage unavailable');
      },
    );
    await started.future;
    final switching = first.activateGuest();
    release.complete();
    await expectLater(clearing, throwsStateError);
    await switching;
    expect(first.mode, LibraryDatabaseMode.guest);
  });

  test('a write during file cleanup prevents reset and leaves the library writable', () async {
    final first = service();
    addTearDown(first.close);
    await first.activateAuthenticated('user-one');
    await expectLater(
      first.clearAuthenticatedCache(
        scope: MediaStorageScope(profileKey: 'official', userId: 'user-one'),
        deleteFiles: (_) => first.upsert(_book('during-clear')),
      ),
      throwsStateError,
    );
    expect(await first.getById('during-clear'), isNotNull);
    await first.upsert(_book('after-clear'));
    expect(await first.getById('after-clear'), isNotNull);
  });

  test('a server restore waits for every old ID while allowing unrelated new rows', () async {
    final database = PowerSyncDatabase(schema: papyrusAccountSchema, path: path.join(directory.path, 'restore.db'));
    await database.initialize();
    addTearDown(database.close);
    final library = LibraryDatabase(database, () async {}, profileId: 'owner');
    await library.books.upsert(_book('old-one'));
    await library.books.upsert(_book('old-two'));
    await database.execute("INSERT INTO local_removed_books(id) VALUES ('old-history')");
    final accepted = Completer<void>();
    var cleared = false;
    final restoring = library.replaceFromServer(
      prepare: (_) async => {'old-one'},
      replace: (_) async {
        accepted.complete();
        return true;
      },
      clearDownloads: (_) async => cleared = true,
    );
    await accepted.future;
    await database.watch('SELECT * FROM account_restore WHERE attempt IS NULL').firstWhere((rows) => rows.isNotEmpty);
    await database.execute("DELETE FROM books WHERE id = 'old-one'");
    await database.execute("INSERT INTO shelves(id) VALUES ('new')");
    await expectLater(library.books.upsert(_book('stale')), throwsStateError);
    expect(cleared, isFalse);
    await database.execute("DELETE FROM books WHERE id = 'old-two'");
    await restoring.timeout(const Duration(seconds: 5));
    expect(cleared, isTrue);
    expect(await database.getAll('SELECT * FROM local_removed_books'), isEmpty);
    await library.books.upsert(_book('new'));
  });

  test('reopening a pending restore keeps old rows read-only until replacement', () async {
    final path = '${directory.path}/pending.db';
    final database = PowerSyncDatabase(schema: papyrusAccountSchema, path: path);
    await database.initialize();
    final library = LibraryDatabase(database, () async {}, profileId: 'owner');
    await library.books.upsert(_book('old'));
    final pending = library.replaceFromServer(
      prepare: (_) async => {'old'},
      replace: (_) async => true,
      clearDownloads: (_) async => fail('Downloads must survive an interrupted sync'),
    );
    final interrupted = expectLater(pending, throwsStateError);
    await database.watch('SELECT * FROM account_restore WHERE attempt IS NULL').firstWhere((rows) => rows.isNotEmpty);
    library.active = false;
    await database.close();
    await interrupted;

    final reopened = PowerSyncDatabase(schema: papyrusAccountSchema, path: path);
    await reopened.initialize();
    addTearDown(reopened.close);
    late final LibraryDatabase resumed;
    resumed = LibraryDatabase(
      reopened,
      () async {},
      profileId: 'owner',
      onRestoreFinished: () => resumed.enableTracking(),
    );
    final cleared = Completer<Set<String>>();
    await resumed.resumeAccountRestore((ids) async => cleared.complete(ids));
    await expectLater(resumed.books.upsert(_book('stale')), throwsStateError);
    await reopened.execute('DELETE FROM books');
    expect(await cleared.future.timeout(const Duration(seconds: 5)), {'old'});
    expect(resumed.trackingSupported, isTrue);
    await resumed.books.upsert(_book('new'));
  });

  test('an interrupted request is resolved before releasing writes or removing downloads', () async {
    final db = PowerSyncDatabase(schema: papyrusAccountSchema, path: path.join(directory.path, 'lost.db'));
    await db.initialize();
    addTearDown(db.close);
    final answer = Completer<bool>();
    final contacted = Completer<String>();
    final library = LibraryDatabase(
      db,
      () async {},
      profileId: 'owner',
      resolveRestore: (id) {
        contacted.complete(id);
        return answer.future;
      },
    );
    await library.books.upsert(_book('old'));
    final pending = library.replaceFromServer(
      prepare: (_) async => {'old'},
      replace: (attempt) async {
        expect((await db.get('SELECT attempt FROM account_restore'))['attempt'], attempt);
        return false;
      },
      clearDownloads: (_) async => fail('A cancelled upload must keep downloads'),
    );
    final id = await contacted.future;
    expect((await db.get('SELECT attempt FROM account_restore'))['attempt'], id);
    await expectLater(library.books.upsert(_book('blocked')), throwsStateError);
    answer.complete(false);
    await expectLater(pending, throwsStateError);
    expect(await db.getAll('SELECT * FROM account_restore'), isEmpty);
    await library.books.upsert(_book('writable'));

    await db.execute(
      "INSERT INTO account_restore (id, attempt, previous_rows, downloads) VALUES ('pending', ?, '[]', '[]')",
      [id],
    );
    final released = Completer<void>();
    final reopened = LibraryDatabase(
      db,
      () async {},
      profileId: 'owner',
      resolveRestore: (attempt) async {
        expect(attempt, id);
        return false;
      },
      onRestoreFinished: () async => released.complete(),
    );
    await reopened.resumeAccountRestore((_) async => fail('A cancelled upload must keep downloads'));
    await released.future.timeout(const Duration(seconds: 5));
    expect(reopened.restoring, isFalse);
    expect(await db.getAll('SELECT * FROM account_restore'), isEmpty);
  });

  test('clearAuthenticatedCache keeps references until downloaded books are removed', () async {
    final scope = MediaStorageScope(profileKey: 'official', userId: 'user-one');
    final seed = service();
    await seed.activateAuthenticated(scope.userId);
    await seed.upsert(_book('account-book').copyWith(fileMediaId: 'media'));
    await seed.upsert(_book('local-only'));
    await seed.upsert(_book('physical').copyWith(isPhysical: true, fileMediaId: 'old-media'));
    await seed.close();
    final database = PowerSyncDatabase(
      schema: papyrusAccountSchema,
      path: path.join(directory.path, 'account-official-user-one.db'),
    );
    await database.initialize();
    var transaction = await database.getNextCrudTransaction();
    while (transaction != null) {
      await transaction.complete();
      transaction = await database.getNextCrudTransaction();
    }
    await database.close();

    final first = service();
    await first.activateAuthenticated(scope.userId);
    await first.checkAccountBackup(scope);
    await expectLater(
      first.restoreAccountBackup(
        scope: scope,
        replace: (_) async => fail('Cannot restore without a sync connection'),
      ),
      throwsStateError,
    );
    await expectLater(
      first.clearAuthenticatedCache(scope: scope, deleteFiles: (_) async => throw StateError('Storage unavailable')),
      throwsStateError,
    );
    expect(await first.getById('account-book'), isNotNull);
    await first.clearAuthenticatedCache(
      scope: scope,
      deleteFiles: (ids) async => expect(ids, {'account-book', 'physical'}),
    );
    expect(first.mode, LibraryDatabaseMode.authenticated);
    expect(await first.getById('account-book'), isNull);
    await first.close();
  });

  test('reconnect requires an authenticated database', () async {
    final first = service();
    await first.activateGuest();
    expect(first.reconnect(), throwsStateError);
    await first.close();
  });

  test('authenticated cache is isolated by sync server profile', () async {
    final first = service();
    await first.activateAuthenticated('user-one', profileKey: 'official');
    await first.upsert(_book('official-book'));
    await first.activateAuthenticated('user-one', profileKey: 'custom-local');
    expect(await first.getById('official-book'), isNull);
    await first.upsert(_book('custom-book'));
    await first.activateAuthenticated('user-one', profileKey: 'official');
    expect((await first.getById('official-book'))?.title, 'Persistent guest book');
    expect(await first.getById('custom-book'), isNull);
    await first.close();
  });
}
