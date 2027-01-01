import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/data/repositories/library_repository.dart';
import 'package:papyrus/data/repositories/tracking_repository.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/models/annotation.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/book_shelf_relation.dart';
import 'package:papyrus/models/book_tag_relation.dart';
import 'package:papyrus/models/bookmark.dart';
import 'package:papyrus/models/note.dart';
import 'package:papyrus/models/shelf.dart';
import 'package:papyrus/models/tag.dart';
import 'package:papyrus/powersync/activity_history.dart';
import 'package:papyrus/powersync/activity_index.dart';
import 'package:papyrus/powersync/book_metadata_sync_state.dart';
import 'package:papyrus/powersync/library_database.dart';
import 'package:papyrus/powersync/library_row_mapper.dart';
import 'package:papyrus/powersync/papyrus_schema.dart';
import 'package:papyrus/powersync/powersync_book_mapper.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/powersync/tracking_schema_version.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:powersync/powersync.dart';
import 'package:sqlite_async/sqlite_async.dart' show SqliteReadContext;

typedef PowerSyncConnectorFactory = PowerSyncBackendConnector Function();
typedef LibraryDatabasePathResolver =
    Future<String> Function(LibraryDatabaseMode mode, String? profileKey, String? userId);

Stream<T> streamWithCurrentValue<T>({required T Function() currentValue, required Stream<T> updates}) {
  return Stream<T>.multi((listener) {
    final subscription = updates.listen(listener.addSync, onError: listener.addErrorSync, onDone: listener.closeSync);
    listener.addSync(currentValue());
    listener.onCancel = () => subscription.cancel();
  }, isBroadcast: true);
}

class SyncStateRevisionCoordinator {
  int _revision = 0;

  int beginTransportUpdate() => ++_revision;

  int observeForPendingRefresh() => _revision;

  bool isCurrent(int revision) => revision == _revision;

  void invalidate() => _revision++;
}

class PapyrusPowerSyncService implements BookRepository, LibraryRepository, TrackingRepositoryOwner, IndexedLibrary {
  final PowerSyncConnectorFactory connectorFactory;
  final Future<void> Function(LibraryDatabase)? recoverLocalFiles;
  final LibraryDatabasePathResolver? pathResolver;
  final bool connectAuthenticated;
  final Future<TrackingCapability> Function()? trackingCapability;
  final Future<void> Function(MediaStorageScope scope, String id)? deleteCachedCover;
  final Future<void> Function(MediaStorageScope scope, Set<String> ids)? clearReplacedDownloads;
  final Future<bool> Function(MediaStorageScope scope, String attempt)? resolveRestore;

  @override
  TrackingRepository get trackingRepository => _activeLibrary;

  final StreamController<List<Book>> _booksController = StreamController<List<Book>>.broadcast();
  final StreamController<SyncState> _syncStateController = StreamController<SyncState>.broadcast();

  final StreamController<BookMetadataSyncState> _bookMetadataSyncStateController =
      StreamController<BookMetadataSyncState>.broadcast();

  PowerSyncDatabase? _database;
  LibraryDatabase? _library;
  LibrarySnapshot? _snapshot;
  LibrarySnapshot? _databaseSnapshot;
  bool _waitingForFirstSync = false;
  bool get supportsCompactActivity => _library?.supportsCompactActivity == true;
  bool get supportsTracking => _library?.trackingSupported == true;
  bool get supportsStatisticsReset => _library?.supportsStatisticsReset == true;
  bool get supportsArchivedGoalDeletion => _library?.supportsArchivedGoalDeletion == true;
  int get trackingSchemaVersion => _library?.trackingSchemaVersion ?? 0;
  final _libraryController = StreamController<LibrarySnapshot>.broadcast();

  LibraryDatabase get _activeLibrary {
    final library = _library;

    if (library == null) {
      throw StateError('Library database is not active');
    }

    return library;
  }

  @override
  EditableBookRepository get scopedBooks => _activeLibrary.books;

  @override
  EntityRepository<Shelf> get shelves => _activeLibrary.shelves;

  @override
  EntityRepository<Tag> get tags => _activeLibrary.tags;

  @override
  EntityRepository<Note> get notes => _activeLibrary.notes;

  @override
  EntityRepository<Annotation> get annotations => _activeLibrary.annotations;

  @override
  EntityRepository<Bookmark> get bookmarks => _activeLibrary.bookmarks;

  @override
  EntityRepository<BookShelfRelation> get bookShelves => _activeLibrary.bookShelves;

  @override
  EntityRepository<BookTagRelation> get bookTags => _activeLibrary.bookTags;

  @override
  LibraryMembershipWriter get memberships => _activeLibrary;

  @override
  Stream<LibrarySnapshot> watchLibrary() => watchLibraryIndex().asyncMap((snapshot) {
    final history = snapshot.history;
    if (history is! LocalActivityHistory) return snapshot;
    if (snapshot.readBookIds.isEmpty && snapshot.statisticsResetAt == null) return snapshot;
    return _withLedger(snapshot, history);
  });

  Future<LibrarySnapshot> _withLedger(LibrarySnapshot snapshot, LocalActivityHistory history) async {
    // A profile switch can close this database while the stream is paused.
    if (_library?.database != history.database) return const LibrarySnapshot(isLoaded: false);
    try {
      final ledger = await history.rawLedger();
      return snapshot.withLoadState(isLoaded: snapshot.isLoaded, error: snapshot.loadError, ledger: ledger);
    } catch (_) {
      if (_library?.database == history.database) rethrow;
      return const LibrarySnapshot(isLoaded: false);
    }
  }

  @override
  Stream<LibrarySnapshot> watchLibraryIndex() => Stream<LibrarySnapshot>.multi((listener) {
    final subscription = _libraryController.stream.listen(listener.addSync, onError: listener.addErrorSync);
    final current = _snapshot;

    if (current != null) {
      listener.addSync(current);
    }

    listener.onCancel = subscription.cancel;
  }, isBroadcast: true);

  StreamSubscription? _booksSubscription;
  StreamSubscription? _statusSubscription;
  Future<void> _modeOperation = Future<void>.value();
  LibraryDatabaseMode? _mode;
  String? _authenticatedUserId;
  String? _authenticatedProfileKey;
  SyncState _syncState = const SyncState();
  BookMetadataSyncState _bookMetadataSyncState = const BookMetadataSyncState();
  final SyncStateRevisionCoordinator _syncStateRevisions = SyncStateRevisionCoordinator();

  PapyrusPowerSyncService({
    required this.connectorFactory,
    this.pathResolver,
    this.recoverLocalFiles,
    this.connectAuthenticated = true,
    this.trackingCapability,
    this.deleteCachedCover,
    this.clearReplacedDownloads,
    this.resolveRestore,
  });

  LibraryDatabaseMode? get mode => _mode;
  SyncState get syncState => _syncState;

  Stream<SyncState> get syncStates =>
      streamWithCurrentValue(currentValue: () => _syncState, updates: _syncStateController.stream);

  BookMetadataSyncState get bookMetadataSyncState => _bookMetadataSyncState;
  Stream<BookMetadataSyncState> get bookMetadataSyncStates => _bookMetadataSyncStateController.stream;

  Future<void> activateGuest() => _switchMode(LibraryDatabaseMode.guest);

  Future<void> activateAuthenticated(String userId, {String profileKey = 'official'}) {
    return _switchMode(
      LibraryDatabaseMode.authenticated,
      authenticatedUserId: userId,
      authenticatedProfileKey: profileKey,
    );
  }

  Future<void> setOnline(bool online) async {
    await _modeOperation;

    if (_mode != LibraryDatabaseMode.authenticated) {
      throw StateError('Only authenticated libraries can connect to PowerSync');
    }

    final database = _requireDatabase();

    if (online) {
      await _prepareTracking();
      await database.connect(connector: connectorFactory());
    } else {
      await database.disconnect();
    }
  }

  Future<void> reconnect() async {
    await _modeOperation;

    if (_mode != LibraryDatabaseMode.authenticated) {
      throw StateError('Only authenticated libraries can connect to PowerSync');
    }

    final database = _requireDatabase();
    _watchStatus(database);
    await database.disconnect();
    await _prepareTracking();
    await database.connect(connector: connectorFactory());
  }

  /// Serialize backup, restore and clear with profile changes and recovery.
  Future<T> withLocalLibrary<T>(Future<T> Function(LibraryDatabase) action) {
    final library = _library;

    return _runModeOperation(() async {
      if (library == null || _mode != LibraryDatabaseMode.guest) {
        throw StateError('The local library is no longer active.');
      }

      library.checkActive();
      await recoverLocalFiles?.call(library);
      await library.finishReaderIntervals();
      return action(library);
    });
  }

  /// Retains book records until their files are removed so failures can be retried.
  Future<void> clearGuestLibrary({required Future<void> Function(List<Book>) deleteFiles}) {
    return withLocalLibrary((library) async {
      final database = library.database;
      final snapshot = await library.snapshot(indexed: true);
      await deleteFiles(snapshot.books);

      await database.writeTransaction(LibraryDatabase.clearLocalData);

      _databaseSnapshot = const LibrarySnapshot();
      _publishLibrarySnapshot(_databaseSnapshot!, database);
      _setSyncState(const SyncState());
      _setBookMetadataSyncState(const BookMetadataSyncState());
    });
  }

  Future<void> checkAccountBackup(MediaStorageScope scope) => _runModeOperation(() async {
    _checkAccount(scope);
    await _activeLibrary.finishReaderIntervals();
    await _requireDatabase().readTransaction(_checkBackupReady);
  });

  Future<void> _checkBackupReady(SqliteReadContext tx) async {
    if (_activeLibrary.restoring) {
      throw StateError('Wait for your restored library to finish syncing.');
    }
    if (await _hasPendingChanges(tx) ||
        await tx.getOptional("SELECT id FROM reading_timers WHERE status = 'active' LIMIT 1") != null) {
      throw StateError('Finish your reading timer and sync pending changes before backing up or restoring.');
    }
  }

  Future<void> restoreAccountBackup({
    required MediaStorageScope scope,
    required Future<bool> Function(String attempt) replace,
  }) => _runModeOperation(() async {
    _checkAccount(scope);
    final library = _activeLibrary;
    final database = library.database;
    await library.finishReaderIntervals();
    await library.replaceFromServer(
      prepare: (tx) async {
        await _checkBackupReady(tx);
        final status = database.currentStatus;
        if (!status.connected || status.hasSynced != true || status.downloading || status.downloadError != null) {
          throw StateError('Connect and finish syncing before restoring your library.');
        }
        return _downloadableBooks(tx);
      },
      replace: replace,
      clearDownloads: (ids) async => clearReplacedDownloads?.call(scope, ids),
    );
  });

  void _checkAccount(MediaStorageScope scope) {
    if (_mode != LibraryDatabaseMode.authenticated ||
        _authenticatedUserId != scope.userId ||
        _authenticatedProfileKey != scope.profileKey) {
      throw StateError('The active library changed. Reopen Storage and try again.');
    }
  }

  /// Keep the active account and its file references intact until cleanup succeeds.
  Future<void> clearAuthenticatedCache({
    required MediaStorageScope scope,
    required Future<void> Function(Set<String> bookIds) deleteFiles,
  }) {
    return _runModeOperation(() async {
      _checkAccount(scope);

      final database = _requireDatabase();
      await database.readTransaction(_checkCacheCanBeCleared);
      await deleteFiles(await database.readTransaction(_downloadableBooks));

      // Drain in-flight writes and stop new ones before releasing the writer lock.
      final library = _activeLibrary;
      try {
        await database.writeTransaction((tx) async {
          await _checkCacheCanBeCleared(tx);
          library.active = false;
        });
      } catch (_) {
        library.active = true;
        rethrow;
      }

      await _performModeSwitch(
        LibraryDatabaseMode.authenticated,
        scope.userId,
        scope.profileKey,
        clearAuthenticated: true,
      );
    });
  }

  Future<Set<String>> _downloadableBooks(SqliteReadContext tx) async {
    final rows = await tx.getAll(
      "SELECT id FROM books WHERE trim(file_media_id) <> ''",
    );
    return {for (final row in rows) row['id'] as String};
  }

  Future<bool> _hasPendingChanges(SqliteReadContext tx) async =>
      await tx.getOptional('SELECT 1 FROM ps_crud UNION ALL SELECT 1 FROM tracking_staging LIMIT 1') != null;

  Future<void> _checkCacheCanBeCleared(SqliteReadContext tx) async {
    if (_activeLibrary.restoring) {
      throw StateError('Wait for your restored library to finish syncing.');
    }
    if (await _hasPendingChanges(tx)) {
      throw StateError('Sync pending changes before clearing local data.');
    }
  }

  Future<void> deactivate({bool clearAuthenticated = true}) async {
    await _modeOperation;
    await _closeActive(clearAuthenticated: clearAuthenticated);
    _mode = null;
    _authenticatedUserId = null;
    _authenticatedProfileKey = null;
    _booksController.add(const []);
    _setSyncState(const SyncState());
    _setBookMetadataSyncState(const BookMetadataSyncState());
  }

  @override
  Stream<List<Book>> watchAll() => _booksController.stream;

  @override
  Future<Book?> getById(String id) async {
    await _modeOperation;
    final database = _requireDatabase();
    final row = await database.getOptional('SELECT * FROM books WHERE id = ?', [id]);
    return row == null ? null : PowerSyncBookMapper.fromRow(Map<String, Object?>.from(row));
  }

  @override
  Future<void> upsert(Book book) async {
    await scopedBooks.upsert(book);
  }

  @override
  Future<void> delete(String id) async {
    await scopedBooks.delete(id);
  }

  Future<void> close() async {
    await _modeOperation;
    await _closeActive(clearAuthenticated: false);
    await _booksController.close();
    await _libraryController.close();
    await _syncStateController.close();
    await _bookMetadataSyncStateController.close();
  }

  Future<void> _switchMode(LibraryDatabaseMode mode, {String? authenticatedUserId, String? authenticatedProfileKey}) {
    return _runModeOperation(() async {
      if (_mode == mode &&
          _database != null &&
          (mode == LibraryDatabaseMode.guest ||
              (_authenticatedUserId == authenticatedUserId && _authenticatedProfileKey == authenticatedProfileKey))) {
        return;
      }

      await _performModeSwitch(mode, authenticatedUserId, authenticatedProfileKey);
    });
  }

  Future<T> _runModeOperation<T>(Future<T> Function() action) {
    final operation = _modeOperation.then((_) => action());
    // Report failure to the original caller while allowing queued account changes to proceed.
    _modeOperation = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }

  Future<void> _performModeSwitch(
    LibraryDatabaseMode mode,
    String? authenticatedUserId,
    String? authenticatedProfileKey, {
    bool clearAuthenticated = false,
  }) async {
    await _closeActive(clearAuthenticated: clearAuthenticated);
    _setSyncState(const SyncState());
    _setBookMetadataSyncState(const BookMetadataSyncState());
    _mode = mode;
    _authenticatedUserId = authenticatedUserId;
    _authenticatedProfileKey = authenticatedProfileKey;

    final database = PowerSyncDatabase(
      schema: mode == LibraryDatabaseMode.guest ? papyrusGuestSchema : papyrusAccountSchema,
      path: await _databasePath(mode),
    );

    await database.initialize();
    final scope = mode == LibraryDatabaseMode.authenticated
        ? MediaStorageScope(profileKey: authenticatedProfileKey!, userId: authenticatedUserId!)
        : null;
    final library = LibraryDatabase(
      database,
      _refreshPendingWrites,
      profileId: authenticatedUserId,
      resolveRestore: scope == null || resolveRestore == null ? null : (attempt) => resolveRestore!(scope, attempt),
      onRestoreFinished: connectAuthenticated ? _prepareTracking : null,
    );

    if (mode == LibraryDatabaseMode.guest) {
      try {
        await recoverLocalFiles?.call(library);
      } catch (_) {
        await database.close();
        rethrow;
      }
    }

    _database = database;
    _library = library;
    _library!.supportsStatisticsReset = mode == LibraryDatabaseMode.guest;
    _library!.supportsArchivedGoalDeletion = mode == LibraryDatabaseMode.guest;
    _library!.trackingSupported = mode == LibraryDatabaseMode.guest;
    await _library!.migrateTimer();
    if (scope != null) {
      await library.resumeAccountRestore((ids) async => clearReplacedDownloads?.call(scope, ids));
    }
    if (!library.restoring) {
      await library.recoverReaderIntervals();
    }
    _watchBooks(database);

    if (mode == LibraryDatabaseMode.authenticated && connectAuthenticated) {
      _watchStatus(database);
      await _prepareTracking();
      await database.connect(connector: connectorFactory());
    } else {
      _setSyncState(const SyncState());
      _setBookMetadataSyncState(const BookMetadataSyncState());
    }

    await _refreshPendingWrites();
  }

  Future<void>? _trackingPreparation;
  LibraryDatabase? _trackingLibrary;

  Future<void> retryTrackingDiscovery() async {
    if (_mode == LibraryDatabaseMode.authenticated && _library?.trackingDiscoveryFailed == true) {
      await _prepareTracking();
    }
  }

  Future<void> _prepareTracking() {
    final library = _activeLibrary;
    if (library.restoring) return Future.value();
    final pending = _trackingPreparation;

    if (pending != null && identical(_trackingLibrary, library)) {
      return pending;
    }

    final operation = _refreshTracking(library);
    _trackingLibrary = library;
    _trackingPreparation = operation;

    return operation.whenComplete(() {
      if (identical(_trackingPreparation, operation)) {
        _trackingPreparation = null;
        _trackingLibrary = null;
      }
    });
  }

  Future<void> _refreshTracking(LibraryDatabase library) async {
    try {
      final capability =
          await trackingCapability?.call() ??
          (version: 0, statisticsReset: false, archivedGoalDeletion: false, compactActivity: false);

      if (library.active &&
          (capability.version != library.trackingSchemaVersion ||
              capability.compactActivity != library.supportsCompactActivity ||
              capability.statisticsReset != library.supportsStatisticsReset ||
              capability.archivedGoalDeletion != library.supportsArchivedGoalDeletion)) {
        await library.enableTracking(
          schemaVersion: capability.version,
          compactActivity: capability.compactActivity,
          statisticsReset: capability.statisticsReset,
          archivedGoalDeletion: capability.archivedGoalDeletion,
        );
      }

      if (library.active && library.trackingDiscoveryFailed) {
        library.trackingDiscoveryFailed = false;
        await _refreshPendingWrites();
      }
    } catch (_) {
      // Discovery failure keeps tracking local and does not prevent library sync.
      if (library.active) {
        library.trackingDiscoveryFailed = true;
        library.trackingSchemaVersion = 0;
        library.supportsStatisticsReset = false;
        library.supportsArchivedGoalDeletion = false;
        await _refreshPendingWrites();
      }
    }
  }

  Future<void> _clearHistoryCovers(LibrarySnapshot snapshot, MediaStorageScope scope) async {
    final remove = deleteCachedCover;
    final previous = _databaseSnapshot;
    if (remove == null || previous == null) return;

    for (final book in previous.removedBooks.values) {
      final id = book.coverMediaId;
      if (id == null || snapshot.removedBooks.containsKey(book.id)) continue;
      try {
        await remove(scope, id);
      } catch (_) {
        // A cache error must not prevent the reset from reaching the UI.
      }
    }
  }

  void _watchBooks(PowerSyncDatabase database) {
    unawaited(_booksSubscription?.cancel());
    final library = _activeLibrary;

    _booksSubscription = database
        .watch('SELECT count(*) FROM books', triggerOnTables: libraryTableNames)
        .asyncMap((_) async {
          final syncedBeforeRead = database.currentStatus.hasSynced == true;
          final snapshot = await library.snapshot(indexed: true);
          final cutoff = snapshot.statisticsResetAt;
          if (library.active &&
              library.profileId != null &&
              cutoff != null &&
              cutoff != _databaseSnapshot?.statisticsResetAt) {
            final scope = MediaStorageScope(profileKey: _authenticatedProfileKey!, userId: library.profileId!);
            final previous = _databaseSnapshot;
            await database.writeTransaction((tx) => library.removedBooks.prune(tx, cutoff));
            if (library.active && identical(previous, _databaseSnapshot)) {
              await _clearHistoryCovers(snapshot, scope);
            }
          }
          return (snapshot: snapshot, syncedBeforeRead: syncedBeforeRead);
        })
        .listen(
          (result) {
            if (!library.active) {
              return;
            }

            final snapshot = result.snapshot;

            if (snapshot.books.isEmpty && !result.syncedBeforeRead && database.currentStatus.hasSynced == true) {
              // A transaction opened before the checkpoint may still see the old empty cache.
              _watchBooks(database);
              return;
            }

            final history = snapshot.history;
            if (history is LocalActivityHistory) {
              unawaited(
                history.refresh(GoalCalendar.systemTimezone).catchError((Object error) {
                  if (library.active) debugPrint('Could not refresh activity summaries: $error');
                }),
              );
            }

            _databaseSnapshot = snapshot;
            _publishLibrarySnapshot(snapshot, database);
          },
          onError: (Object error, StackTrace stack) {
            if (library.active) {
              _libraryController.addError(error, stack);
            }
          },
        );
  }

  void _watchStatus(PowerSyncDatabase database) {
    unawaited(_statusSubscription?.cancel());

    _statusSubscription = database.statusStream.listen((status) async {
      if (!identical(_database, database)) {
        return;
      }

      final snapshot = _databaseSnapshot;

      if (_waitingForFirstSync && snapshot != null) {
        if (status.hasSynced == true) {
          // Read after the first checkpoint before exposing an empty library.
          _waitingForFirstSync = false;
          _databaseSnapshot = null;
          _watchBooks(database);
        } else {
          _publishLibrarySnapshot(snapshot, database);
        }
      }

      await _setStatusFromPowerSync(status);
    });

    unawaited(_setStatusFromPowerSync(database.currentStatus));
  }

  void _publishLibrarySnapshot(LibrarySnapshot snapshot, PowerSyncDatabase database) {
    final status = database.currentStatus;
    _waitingForFirstSync =
        _mode == LibraryDatabaseMode.authenticated &&
        connectAuthenticated &&
        snapshot.books.isEmpty &&
        status.hasSynced != true;

    final published = snapshot.withLoadState(
      isLoaded: !_waitingForFirstSync,
      error: _waitingForFirstSync ? status.downloadError : null,
    );

    _snapshot = published;
    _booksController.add(published.books);
    _libraryController.add(published);
  }

  Future<void> _setStatusFromPowerSync(SyncStatus status) async {
    if (status.connected && !_syncState.connected) {
      unawaited(_prepareTracking());
    }

    final revision = _syncStateRevisions.beginTransportUpdate();
    final pending = await _readPendingWrites();

    if (!_syncStateRevisions.isCurrent(revision)) {
      return;
    }

    _setBookMetadataSyncState(
      BookMetadataSyncState(
        pendingBookIds: pending.bookIds,
        failedBookIds: status.uploadError == null ? const {} : pending.bookIds,
      ),
    );

    _setSyncState(
      SyncState(
        connected: status.connected,
        connecting: status.connecting,
        uploading: status.uploading,
        downloading: status.downloading,
        hasPendingWrites: pending.any,
        trackingDiscoveryFailed: _library?.trackingDiscoveryFailed ?? false,
        lastSyncedAt: status.lastSyncedAt,
        uploadError: status.uploadError,
        downloadError: status.downloadError,
      ),
    );
  }

  Future<void> _refreshPendingWrites() async {
    final revision = _syncStateRevisions.observeForPendingRefresh();
    final pending = await _readPendingWrites();

    if (!_syncStateRevisions.isCurrent(revision)) {
      return;
    }

    final current = _syncState;

    _setBookMetadataSyncState(
      BookMetadataSyncState(
        pendingBookIds: pending.bookIds,
        failedBookIds: current.uploadError == null ? const {} : pending.bookIds,
      ),
    );

    _setSyncState(
      SyncState(
        connected: current.connected,
        connecting: current.connecting,
        uploading: current.uploading,
        downloading: current.downloading,
        hasPendingWrites: pending.any,
        trackingDiscoveryFailed: _library?.trackingDiscoveryFailed ?? false,
        lastSyncedAt: current.lastSyncedAt,
        uploadError: current.uploadError,
        downloadError: current.downloadError,
      ),
    );
  }

  Future<void> refreshBookMetadataSyncState() => _refreshPendingWrites();

  Future<_PendingWrites> _readPendingWrites() async {
    final database = _database;

    if (database == null || _mode != LibraryDatabaseMode.authenticated) {
      return const _PendingWrites();
    }

    // A non-book mutation still counts as pending. Return one null row for
    // those writes instead of decoding every queued payload on the UI isolate.
    final rows = await database.getAll(r"""
      SELECT DISTINCT CASE WHEN json_valid(data) THEN
        CASE WHEN json_extract(data, '$.type') = 'books' THEN json_extract(data, '$.id') END
      END AS book_id
      FROM ps_crud
      UNION SELECT NULL WHERE EXISTS (
        SELECT 1 FROM tracking_staging WHERE table_name != 'reader_draft'
      )
    """);

    final bookIds = rows.map((row) => row['book_id']).whereType<String>().toSet();
    return _PendingWrites(any: rows.isNotEmpty, bookIds: bookIds);
  }

  void _setSyncState(SyncState state) {
    _syncState = state;

    if (!_syncStateController.isClosed) {
      _syncStateController.add(state);
    }
  }

  void _setBookMetadataSyncState(BookMetadataSyncState state) {
    _bookMetadataSyncState = state;

    if (!_bookMetadataSyncStateController.isClosed) {
      _bookMetadataSyncStateController.add(state);
    }
  }

  PowerSyncDatabase _requireDatabase() {
    final database = _database;

    if (database == null) {
      throw StateError('Library database is not active');
    }

    return database;
  }

  Future<void> _closeActive({required bool clearAuthenticated}) async {
    _syncStateRevisions.invalidate();
    final library = _library;

    if (library != null) {
      if (library.active && !library.restoring) await library.finishReaderIntervals();
      library.active = false;
      _library = null;
      _snapshot = const LibrarySnapshot(isLoaded: false);
      _databaseSnapshot = null;
      _waitingForFirstSync = false;
      _booksController.add(const []);
      _libraryController.add(_snapshot!);
    }

    await _booksSubscription?.cancel();
    await _statusSubscription?.cancel();
    _booksSubscription = null;
    _statusSubscription = null;
    final database = _database;
    final mode = _mode;
    _database = null;

    if (database == null) {
      return;
    }

    if (mode == LibraryDatabaseMode.authenticated && clearAuthenticated) {
      await database.disconnectAndClear(clearLocal: true);
      await database.writeTransaction(ActivityIndex.clear);
    } else if (mode == LibraryDatabaseMode.authenticated) {
      await database.disconnect();
    }

    await database.close();
  }

  Future<String> _databasePath(LibraryDatabaseMode mode) async {
    final customResolver = pathResolver;

    if (customResolver != null) {
      return customResolver(mode, _authenticatedProfileKey, _authenticatedUserId);
    }

    final fileName = mode == LibraryDatabaseMode.guest
        ? 'papyrus-guest.db'
        : accountDatabaseName(_authenticatedProfileKey!, _authenticatedUserId!);

    if (kIsWeb) {
      return fileName;
    }

    final directory = await getApplicationSupportDirectory();
    return path.join(directory.path, fileName);
  }

  @visibleForTesting
  static String accountDatabaseName(String profileKey, String userId) {
    // Keep existing databases and pending writes for Papyrus server identities.
    final knownProfile = profileKey == 'official' || RegExp(r'^custom-[0-9a-f]{16}$').hasMatch(profileKey);
    final uuid = RegExp(r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$');

    if (knownProfile && uuid.hasMatch(userId)) {
      return 'papyrus-account-$profileKey-$userId.db';
    }

    final identity = sha256.convert(utf8.encode(jsonEncode([profileKey, userId])));
    return 'papyrus-account-v2-$identity.db';
  }
}

class _PendingWrites {
  final bool any;
  final Set<String> bookIds;

  const _PendingWrites({this.any = false, this.bookIds = const {}});
}
