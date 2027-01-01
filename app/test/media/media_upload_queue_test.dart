import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/providers/acquisition_availability_provider.dart';
import 'package:papyrus/providers/connectivity_provider.dart';
import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/media/media_models.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/models/book.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../auth/pending_verification_test.dart' show repository, response;

class _FailingPreferences extends InMemorySharedPreferencesStore {
  _FailingPreferences() : super.empty();
  bool failWrites = true;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    return failWrites ? false : super.setValue(valueType, key, value);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('processPending does not rewrite book metadata after server upload', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final book = _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash');
    await repository.upsert(book);
    await pumpEventQueue();
    final queue = await _activeQueue(prefs);
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');
    final uploadStarted = Completer<void>();
    final uploadResult = Completer<MediaAsset>();

    final processing = queue.processPending(
      dataStore: dataStore,
      readBookFile: (bookId) async => Uint8List.fromList('epub bytes'.codeUnits),
      readPendingCover: (_, _) async => null,
      uploadMedia: (payload) async {
        expect(payload.bookId, book.id);
        expect(payload.kind, MediaKind.bookFile);
        expect(payload.bytes, Uint8List.fromList('epub bytes'.codeUnits));
        uploadStarted.complete();
        return uploadResult.future;
      },
    );

    await uploadStarted.future;

    // A downloaded server snapshot can replace the in-memory copy while the
    // media request is in flight. Upload completion must not write that
    // transient copy back over the complete metadata already in PowerSync.
    dataStore.replaceBooksFromSync([Book(id: book.id, title: book.title, author: book.author, addedAt: book.addedAt)]);
    uploadResult.complete(_asset(assetId: 'file-asset', bookId: book.id, kind: MediaKind.bookFile));
    await processing;
    await pumpEventQueue();
    expect(queue.pendingTasks, isEmpty);
    final persisted = await repository.getById(book.id);
    expect(persisted?.fileFormat, BookFormat.epub);
    expect(persisted?.fileSize, 10);
    expect(persisted?.fileHash, 'hash');
    expect(persisted?.fileMediaId, isNull);
  });

  testWidgets('a failed media upload recovers without new metadata or sync events', (tester) async {
    final queue = await _activeQueue(await SharedPreferences.getInstance());
    final data = DataStore();
    final book = _book();
    final repo = repository((_) async => response({'status': 'healthy'}));
    final availability = AcquisitionAvailabilityProvider(loadCapabilities: (_) => throw StateError('unexpected'));
    addTearDown(availability.dispose);
    var attempts = 0;

    Future<void> process() => queue.processPending(
      dataStore: data,
      readBookFile: (_) async => Uint8List.fromList([1]),
      readPendingCover: (_, _) async => null,
      uploadMedia: (payload) async {
        attempts++;

        if (attempts == 1) {
          throw TimeoutException('Network timeout');
        }

        return _asset(assetId: 'file', bookId: book.id, kind: payload.kind);
      },
    );

    final connectivity = ConnectivityProvider(uploads: queue, availability: availability, recover: process);
    addTearDown(connectivity.dispose);
    connectivity.activate(queue.activeScope!, repo, Stream.value(const SyncState(connected: true)));
    await tester.pump();
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');
    await process();
    expect(queue.needsRetry, isTrue);
    await tester.pump(const Duration(seconds: 4));
    expect(attempts, 1);
    await tester.pump(const Duration(seconds: 2));
    expect(queue.pendingTasks, isEmpty);
    expect(connectivity.issue, isNull);
    await tester.pump(const Duration(minutes: 2));
    expect(attempts, 2);
  });

  test('processPending keeps quota failures visible without dropping local media', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final book = _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash');
    await repository.upsert(book);
    await pumpEventQueue();
    final queue = await _activeQueue(prefs);
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');

    await queue.processPending(
      dataStore: dataStore,
      readBookFile: (bookId) async => Uint8List.fromList('epub bytes'.codeUnits),
      readPendingCover: (_, _) async => null,
      uploadMedia: (payload) async => throw const MediaUploadException.storageFull(),
    );

    expect(queue.pendingTasks.single.status, MediaUploadTaskStatus.failed);
    expect(queue.pendingTasks.single.errorMessage, 'Storage full');
    expect(queue.uploadProblem, MediaUploadProblem.storage);
    expect(queue.needsRetry, isFalse);
    expect(dataStore.getBook(book.id)?.fileMediaId, isNull);
    expect(dataStore.getBook(book.id)?.filePath, 'book-1');
  });

  test('retryFailed returns failed upload tasks to pending', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final book = _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash');
    await repository.upsert(book);
    await pumpEventQueue();
    final queue = await _activeQueue(prefs);
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');

    await queue.processPending(
      dataStore: dataStore,
      readBookFile: (bookId) async => Uint8List.fromList('epub bytes'.codeUnits),
      readPendingCover: (_, _) async => null,
      uploadMedia: (payload) async => throw const MediaUploadException.storageFull(),
    );

    await queue.retryFailed();
    expect(queue.pendingTasks.single.status, MediaUploadTaskStatus.pending);
    expect(queue.pendingTasks.single.errorMessage, isNull);
  });

  test('removeTasksForBook removes queued book file and cover uploads', () async {
    final prefs = await SharedPreferences.getInstance();
    final queue = await _activeQueue(prefs);
    final book = _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash');
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');
    await queue.enqueueCover(book: book, filename: 'cover.jpg', contentType: 'image/jpeg');
    await queue.removeTasksForBook(book.id);
    expect(queue.pendingTasks, isEmpty);
    expect(prefs.getString('media_upload_queue:official--user-1'), '[]');
  });

  test('enqueueCover persists metadata without cover bytes', () async {
    final prefs = await SharedPreferences.getInstance();
    final queue = await _activeQueue(prefs);
    final book = _book(filePath: 'book-1');
    await queue.enqueueCover(book: book, filename: 'cover.jpg', contentType: 'image/jpeg');
    final stored = jsonDecode(prefs.getString('media_upload_queue:official--user-1')!) as List<dynamic>;
    final task = stored.single as Map<String, dynamic>;
    expect(task, isNot(contains('cover_base64')));
    expect(prefs.getString('media_upload_queue:official--user-1'), isNot(contains(base64Encode('cover'.codeUnits))));
  });

  test('failed single-media enqueue stays absent until its retry is persisted', () async {
    final platform = _FailingPreferences();
    SharedPreferencesStorePlatform.instance = platform;
    final prefs = await SharedPreferences.getInstance();
    final queue = MediaUploadQueue(prefs);
    final scope = MediaStorageScope(profileKey: 'official', userId: 'user-1');
    await queue.activateScope(scope);
    final book = _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash');

    Future<void> enqueue() =>
        queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');

    await expectLater(enqueue(), throwsStateError);
    expect(queue.pendingTasks, isEmpty);
    expect(prefs.getString('media_upload_queue:${scope.persistenceKey}'), isNull);
    await queue.activateScope(null);
    await queue.activateScope(scope);
    expect(queue.pendingTasks, isEmpty);
    platform.failWrites = false;
    await enqueue();
    final restored = MediaUploadQueue(prefs);
    await restored.activateScope(scope);
    expect(restored.pendingTasks.single.bookId, book.id);
    queue.dispose();
    restored.dispose();
  });

  test('restored cover task reads scoped pending file and drains the task', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final book = _book(filePath: 'book-1');
    await repository.upsert(book);
    await pumpEventQueue();
    final scope = MediaStorageScope(profileKey: 'official', userId: 'user-1');
    final originalQueue = MediaUploadQueue(prefs);
    await originalQueue.activateScope(scope);
    await originalQueue.enqueueCover(book: book, filename: 'cover.jpg', contentType: 'image/jpeg');
    final restoredQueue = MediaUploadQueue(prefs);
    await restoredQueue.activateScope(scope);
    final coverBytes = Uint8List.fromList('cover file'.codeUnits);

    await restoredQueue.processPending(
      dataStore: dataStore,
      readBookFile: (_) async => null,
      readPendingCover: (requestedScope, bookId) async {
        expect(requestedScope, scope);
        expect(bookId, book.id);
        return coverBytes;
      },
      uploadMedia: (payload) async {
        expect(payload.kind, MediaKind.coverImage);
        expect(payload.bytes, coverBytes);
        return _asset(assetId: 'cover-asset', bookId: book.id, kind: MediaKind.coverImage);
      },
    );

    expect(restoredQueue.pendingTasks, isEmpty);
  });

  test('missing pending cover needs an explicit retry and keeps its local file error', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final book = _book(filePath: 'book-1');
    await repository.upsert(book);
    await pumpEventQueue();
    final queue = await _activeQueue(prefs);
    await queue.enqueueCover(book: book, filename: 'cover.jpg', contentType: 'image/jpeg');
    var uploads = 0;

    await queue.processPending(
      dataStore: dataStore,
      readBookFile: (_) async => null,
      readPendingCover: (_, _) async => null,
      uploadMedia: (_) async {
        uploads++;
        return _asset(assetId: 'cover-asset', bookId: book.id, kind: MediaKind.coverImage);
      },
    );

    expect(uploads, 0);
    expect(queue.pendingTasks.single.errorMessage, 'Local file not found');
    expect(queue.uploadProblem, MediaUploadProblem.file);
    expect(queue.needsRetry, isFalse);
  });

  test('pending cover read failure does not block later uploads', () async {
    final prefs = await SharedPreferences.getInstance();
    final dataStore = DataStore();
    final coverBook = _book(id: '11111111-1111-1111-1111-111111111111', filePath: 'cover-book');
    final fileBook = _book(id: '22222222-2222-2222-2222-222222222222', filePath: 'file-book');
    final queue = await _activeQueue(prefs);
    await queue.enqueueCover(book: coverBook, filename: 'cover.jpg', contentType: 'image/jpeg');
    await queue.enqueueBookFile(book: fileBook, filename: 'book.epub', contentType: 'application/epub+zip');
    final uploadedBookIds = <String>[];

    await queue.processPending(
      dataStore: dataStore,
      readBookFile: (_) async => Uint8List.fromList([1, 2, 3]),
      readPendingCover: (_, _) async => throw StateError('pending cover read failed'),
      uploadMedia: (payload) async {
        uploadedBookIds.add(payload.bookId);
        return _asset(assetId: 'file-asset', bookId: payload.bookId, kind: payload.kind);
      },
    );

    expect(uploadedBookIds, [fileBook.id]);
    expect(queue.pendingTasks.single.status, MediaUploadTaskStatus.failed);
    expect(queue.pendingTasks.single.bookId, coverBook.id);
  });

  test('scoped cover uploads retain the queued task after failure and drain on retry', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final book = _book(filePath: 'book-1');
    await repository.upsert(book);
    await pumpEventQueue();
    final scope = MediaStorageScope(profileKey: 'official', userId: 'user-1');
    final coverBytes = Uint8List.fromList('cover'.codeUnits);

    final queue = MediaUploadQueue(prefs);
    await queue.activateScope(scope);
    await queue.enqueueCover(book: book, filename: 'cover.jpg', contentType: 'image/jpeg');
    var attempts = 0;

    Future<void> process() => queue.processPending(
      dataStore: dataStore,
      readBookFile: (_) async => null,
      readPendingCover: (requestedScope, bookId) async {
        expect(requestedScope, scope);
        expect(bookId, book.id);
        return coverBytes;
      },
      uploadMedia: (payload) async {
        attempts++;
        expect(payload.bytes, coverBytes);

        if (attempts == 1) {
          throw const MediaUploadException.storageFull();
        }

        return _asset(assetId: 'cover-asset', bookId: book.id, kind: MediaKind.coverImage);
      },
    );

    await process();

    final failedTask =
        (jsonDecode(prefs.getString('media_upload_queue:${scope.persistenceKey}')!) as List<dynamic>).single
            as Map<String, dynamic>;

    expect(failedTask['book_id'], book.id);
    expect(failedTask, isNot(contains('cover_base64')));
    await queue.retryFailed();
    await process();
    expect(attempts, 2);
    expect(queue.pendingTasks, isEmpty);
  });

  test('pending uploads are isolated and restored per media scope', () async {
    final prefs = await SharedPreferences.getInstance();
    final queue = MediaUploadQueue(prefs);
    final first = MediaStorageScope(profileKey: 'official', userId: 'user-1');
    final second = MediaStorageScope(profileKey: 'custom-a', userId: 'user-2');
    final book = _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash');
    await queue.activateScope(first);
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');
    await queue.activateScope(second);
    expect(queue.pendingTasks, isEmpty);
    await queue.activateScope(first);
    expect(queue.pendingTasks, hasLength(1));
    expect(queue.pendingTasks.single.bookId, book.id);
  });

  test('signed out queue exposes no authenticated tasks', () async {
    final prefs = await SharedPreferences.getInstance();
    final queue = MediaUploadQueue(prefs);
    final scope = MediaStorageScope(profileKey: 'official', userId: 'user-1');
    final book = _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash');
    await queue.activateScope(scope);
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');
    await queue.activateScope(null);
    expect(queue.activeScope, isNull);
    expect(queue.pendingTasks, isEmpty);
  });

  test('overlapping processPending calls share one upload operation', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final book = _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash');
    await repository.upsert(book);
    await pumpEventQueue();
    final queue = MediaUploadQueue(prefs);
    await queue.activateScope(MediaStorageScope(profileKey: 'official', userId: 'user-1'));
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');
    final gate = Completer<MediaAsset>();
    var uploads = 0;

    Future<void> process() {
      return queue.processPending(
        dataStore: dataStore,
        readBookFile: (_) async => Uint8List.fromList([1, 2, 3]),
        readPendingCover: (_, _) async => null,
        uploadMedia: (_) {
          uploads++;
          return gate.future;
        },
      );
    }

    final first = process();
    final second = process();
    expect(identical(first, second), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(uploads, 1);
    gate.complete(_asset(assetId: 'file-asset', bookId: book.id, kind: MediaKind.bookFile));
    await Future.wait([first, second]);
    expect(uploads, 1);
  });

  test('processing requested during a failed upload runs another pass', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final book = _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash');
    await repository.upsert(book);
    await pumpEventQueue();
    final queue = await _activeQueue(prefs);
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');
    final firstAttemptStarted = Completer<void>();
    final releaseFirstAttempt = Completer<void>();
    var attempts = 0;

    Future<void> process() => queue.processPending(
      dataStore: dataStore,
      readBookFile: (_) async => Uint8List.fromList([1]),
      readPendingCover: (_, _) async => null,
      uploadMedia: (payload) async {
        attempts++;

        if (attempts == 1) {
          firstAttemptStarted.complete();
          await releaseFirstAttempt.future;
          throw StateError('book has not synced yet');
        }

        return _asset(assetId: 'file-asset', bookId: payload.bookId, kind: payload.kind);
      },
    );

    final first = process();
    await firstAttemptStarted.future;
    final retrySignal = process();
    releaseFirstAttempt.complete();
    await Future.wait([first, retrySignal]);
    expect(attempts, 2);
    expect(queue.pendingTasks, isEmpty);
  });

  test('enqueue during an upload is persisted and drained before processing completes', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final firstBook = _book(id: '11111111-1111-1111-1111-111111111111', filePath: 'book-1');
    final secondBook = _book(id: '22222222-2222-2222-2222-222222222222', filePath: 'book-2');
    await repository.upsert(firstBook);
    await repository.upsert(secondBook);
    await pumpEventQueue();
    final firstUploadStarted = Completer<void>();
    final releaseFirstUpload = Completer<void>();
    final uploadedBookIds = <String>[];
    late MediaUploadQueue queue;

    Future<void> process() => queue.processPending(
      dataStore: dataStore,
      readBookFile: (_) async => Uint8List.fromList([1]),
      readPendingCover: (_, _) async => null,
      uploadMedia: (payload) async {
        uploadedBookIds.add(payload.bookId);

        if (payload.bookId == firstBook.id) {
          firstUploadStarted.complete();
          await releaseFirstUpload.future;
        }

        return _asset(assetId: 'asset-${payload.bookId}', bookId: payload.bookId, kind: payload.kind);
      },
    );

    queue = MediaUploadQueue(prefs, onWorkAvailable: process);
    await queue.activateScope(MediaStorageScope(profileKey: 'official', userId: 'user-1'));

    final firstEnqueue = queue.enqueueBookFile(
      book: firstBook,
      filename: 'first.epub',
      contentType: 'application/epub+zip',
    );

    await firstUploadStarted.future;

    final secondEnqueue = queue.enqueueBookFile(
      book: secondBook,
      filename: 'second.epub',
      contentType: 'application/epub+zip',
    );

    await pumpEventQueue();
    releaseFirstUpload.complete();
    await Future.wait([firstEnqueue, secondEnqueue]);
    expect(uploadedBookIds, [firstBook.id, secondBook.id]);
    expect(queue.pendingTasks, isEmpty);
    expect(prefs.getString('media_upload_queue:official--user-1'), '[]');
  });

  test('bulk removal invalidates both the file being read and later uploads in the same pass', () async {
    final queue = await _activeQueue(await SharedPreferences.getInstance());
    final ids = {'first', 'second'};
    final reads = <String>[];
    final uploads = <String>[];

    for (final id in ids) {
      await queue.enqueueBookFile(
        book: _book(id: id, filePath: id),
        filename: '$id.epub',
        contentType: 'application/epub+zip',
      );
    }

    await queue.processPending(
      dataStore: DataStore(),
      readBookFile: (id) async {
        reads.add(id);
        await queue.removeTasksForBooks(ids);
        return Uint8List.fromList([1]);
      },
      readPendingCover: (_, _) async => null,
      uploadMedia: (payload) async {
        uploads.add(payload.bookId);
        return _asset(assetId: 'asset', bookId: payload.bookId, kind: payload.kind);
      },
    );

    expect(reads, ['first']);
    expect(uploads, isEmpty);
    expect(queue.pendingTasks, isEmpty);
  });

  test('removing a book during a failed upload does not resurrect its task', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final book = _book(filePath: 'book-1');
    await repository.upsert(book);
    await pumpEventQueue();
    final uploadStarted = Completer<void>();
    final releaseUpload = Completer<void>();
    final queue = await _activeQueue(prefs);
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');

    final processing = queue.processPending(
      dataStore: dataStore,
      readBookFile: (_) async => Uint8List.fromList([1]),
      readPendingCover: (_, _) async => null,
      uploadMedia: (_) async {
        uploadStarted.complete();
        await releaseUpload.future;
        throw const MediaUploadException('network failure');
      },
    );

    await uploadStarted.future;
    await queue.removeTasksForBook(book.id);
    releaseUpload.complete();
    await processing;
    expect(queue.pendingTasks, isEmpty);
    expect(prefs.getString('media_upload_queue:official--user-1'), '[]');
  });

  test('enqueue invokes work callback after scoped tasks are persisted', () async {
    final prefs = await SharedPreferences.getInstance();
    final scope = MediaStorageScope(profileKey: 'official', userId: 'user-1');
    String? storedAtCallback;

    final queue = MediaUploadQueue(
      prefs,
      onWorkAvailable: () async {
        storedAtCallback = prefs.getString('media_upload_queue:${scope.persistenceKey}');
      },
    );

    await queue.activateScope(scope);

    await queue.enqueueBookFile(
      book: _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash'),
      filename: 'book.epub',
      contentType: 'application/epub+zip',
    );

    expect(storedAtCallback, isNotNull);
    expect(jsonDecode(storedAtCallback!) as List<dynamic>, hasLength(1));
  });

  test('enqueueImportedBookMedia persists both tasks under captured scope before one callback', () async {
    final prefs = await SharedPreferences.getInstance();
    final scope = MediaStorageScope(profileKey: 'official', userId: 'user-1');
    var callbacks = 0;
    List<dynamic>? storedAtCallback;

    final queue = MediaUploadQueue(
      prefs,
      onWorkAvailable: () async {
        callbacks++;
        storedAtCallback = jsonDecode(prefs.getString('media_upload_queue:${scope.persistenceKey}')!) as List<dynamic>;
      },
    );

    await queue.activateScope(scope);

    await queue.enqueueImportedBookMedia(
      scope: scope,
      book: _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash'),
      filename: 'book.epub',
      contentType: 'application/epub+zip',
      coverFilename: 'book-cover.jpg',
      coverContentType: 'image/jpeg',
    );

    expect(callbacks, 1);
    expect(storedAtCallback, hasLength(2));
    expect(queue.pendingTasks.map((task) => task.kind), [MediaKind.bookFile, MediaKind.coverImage]);
  });

  test('enqueueImportedBookMedia rejects a switched scope without writing tasks', () async {
    final prefs = await SharedPreferences.getInstance();
    final capturedScope = MediaStorageScope(profileKey: 'official', userId: 'user-1');
    final switchedScope = MediaStorageScope(profileKey: 'official', userId: 'user-2');
    var callbacks = 0;
    final queue = MediaUploadQueue(prefs, onWorkAvailable: () async => callbacks++);
    await queue.activateScope(capturedScope);
    await queue.activateScope(switchedScope);

    await expectLater(
      queue.enqueueImportedBookMedia(
        scope: capturedScope,
        book: _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash'),
        filename: 'book.epub',
        contentType: 'application/epub+zip',
        coverFilename: 'book-cover.jpg',
        coverContentType: 'image/jpeg',
      ),
      throwsStateError,
    );

    expect(queue.pendingTasks, isEmpty);
    expect(prefs.getString('media_upload_queue:${capturedScope.persistenceKey}'), isNull);
    expect(prefs.getString('media_upload_queue:${switchedScope.persistenceKey}'), isNull);
    expect(callbacks, 0);
  });

  test('enqueueImportedBookMedia reports callback failure without rolling back durable tasks', () async {
    final prefs = await SharedPreferences.getInstance();
    final scope = MediaStorageScope(profileKey: 'official', userId: 'user-1');
    final failure = StateError('processor unavailable');
    final reportedErrors = <FlutterErrorDetails>[];
    final previousOnError = FlutterError.onError;
    FlutterError.onError = reportedErrors.add;
    addTearDown(() => FlutterError.onError = previousOnError);
    final queue = MediaUploadQueue(prefs, onWorkAvailable: () async => throw failure);
    await queue.activateScope(scope);

    await queue.enqueueImportedBookMedia(
      scope: scope,
      book: _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash'),
      filename: 'book.epub',
      contentType: 'application/epub+zip',
      coverFilename: 'book-cover.jpg',
      coverContentType: 'image/jpeg',
    );

    expect(queue.pendingTasks, hasLength(2));
    final stored = jsonDecode(prefs.getString('media_upload_queue:${scope.persistenceKey}')!) as List<dynamic>;
    expect(stored, hasLength(2));
    expect(reportedErrors, hasLength(1));
    expect(reportedErrors.single.exception, same(failure));
  });

  test('retry invokes work callback only when failed tasks become pending', () async {
    final prefs = await SharedPreferences.getInstance();
    var callbacks = 0;
    final queue = MediaUploadQueue(prefs, onWorkAvailable: () async => callbacks++);
    await queue.activateScope(MediaStorageScope(profileKey: 'official', userId: 'user-1'));
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final book = _book(filePath: 'book-1', fileSize: 10, fileHash: 'hash');
    await repository.upsert(book);
    await pumpEventQueue();
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');
    callbacks = 0;

    await queue.processPending(
      dataStore: dataStore,
      readBookFile: (_) async => Uint8List.fromList([1]),
      readPendingCover: (_, _) async => null,
      uploadMedia: (_) async => throw const MediaUploadException.storageFull(),
    );

    await queue.retryFailed();
    await queue.retryFailed();
    expect(callbacks, 1);
  });
}

Book _book({String id = '11111111-1111-1111-1111-111111111111', String? filePath, int? fileSize, String? fileHash}) {
  return Book(
    id: id,
    title: 'Book',
    author: 'Author',
    filePath: filePath,
    fileSize: fileSize,
    fileHash: fileHash,
    fileFormat: BookFormat.epub,
    addedAt: DateTime.utc(2026, 6, 27),
  );
}

MediaAsset _asset({required String assetId, required String bookId, required MediaKind kind}) {
  return MediaAsset(
    assetId: assetId,
    ownerUserId: 'user-id',
    bookId: bookId,
    kind: kind,
    originalFilename: 'book.epub',
    contentType: 'application/epub+zip',
    extension: 'epub',
    sizeBytes: 10,
    sha256: 'hash',
    storagePath: 'path',
  );
}

Future<MediaUploadQueue> _activeQueue(SharedPreferences prefs) async {
  final queue = MediaUploadQueue(prefs);
  await queue.activateScope(MediaStorageScope(profileKey: 'official', userId: 'user-1'));
  return queue;
}
