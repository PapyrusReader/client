import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/media/media_cache_service.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/pages/book_details_page.dart';
import 'package:papyrus/pages/library_page.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/services/book_download_service.dart';
import 'package:papyrus/services/book_import_service_stub.dart'
    if (dart.library.js_interop) 'package:papyrus/services/book_import_service.dart';
import 'package:papyrus/utils/book_actions.dart';
import 'package:papyrus/utils/bulk_book_actions.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('details overflow delete removes the book and pending media uploads', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final mediaUploadQueue = MediaUploadQueue(prefs);
    await mediaUploadQueue.activateScope(MediaStorageScope(profileKey: 'official', userId: 'user-1'));
    final importService = _RecordingBookImportService();

    final book = Book(
      id: 'book-1',
      title: 'Delete Me',
      author: 'Author',
      coverMediaId: 'cover-1',
      addedAt: DateTime.utc(2026),
    );

    await repository.upsert(book);
    await tester.pump();
    await mediaUploadQueue.enqueueBookFile(book: book, filename: 'delete-me.epub', contentType: 'application/epub+zip');

    final router = GoRouter(
      initialLocation: '/library/books/${book.id}',
      routes: [
        GoRoute(
          path: '/library/books',
          builder: (context, state) => const Scaffold(body: Text('Library books')),
        ),
        GoRoute(
          path: '/library/books/:bookId',
          builder: (context, state) => BookDetailsPage(id: state.pathParameters['bookId']),
        ),
      ],
    );

    addTearDown(router.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DataStore>.value(value: dataStore),
          ChangeNotifierProvider<MediaUploadQueue>.value(value: mediaUploadQueue),
          Provider<BookImportService>.value(value: importService),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );

    await tester.pumpAndSettle();

    Future<void> confirmDelete() async {
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Delete book?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
    }

    dataStore.beforeBookDelete = (_) async => throw StateError('Write failed');
    await confirmDelete();
    expect(find.text('Could not delete this book. Please try again.'), findsOneWidget);
    expect(find.text('Library books'), findsNothing);
    expect(importService.deletedBookIds, isEmpty);
    expect(importService.deletedPendingCovers, isEmpty);
    expect(importService.deletedCachedCovers, isEmpty);
    expect(mediaUploadQueue.pendingTasks.single.bookId, book.id);
    expect(await repository.getById(book.id), isNotNull);
    dataStore.beforeBookDelete = null;
    await confirmDelete();
    expect(importService.deletedBookIds, [book.id]);
    expect(importService.deletedPendingCovers, ['official--user-1:${book.id}']);
    expect(importService.deletedGuestCovers, isEmpty);
    expect(importService.deletedCachedCovers, ['official--user-1:cover-1']);
    expect(mediaUploadQueue.pendingTasks, isEmpty);
    expect(await repository.getById(book.id), isNull);
    expect(find.text('Library books'), findsOneWidget);
  });

  testWidgets('bulk deletion removes books together and keeps progress visible through file cleanup', (
    tester,
  ) async {
    final store = DataStore();
    final queue = MediaUploadQueue(await SharedPreferences.getInstance());
    final files = _RecordingBookImportService();
    final library = LibraryProvider()..enterSelectionMode();
    addTearDown(library.dispose);
    final firstBook = Completer<void>();
    final secondBook = Completer<void>();

    for (final id in ['Alpha', 'Bravo', 'Charlie']) {
      await store.addBookAndWait(Book(id: id, title: id, author: 'Author', addedAt: DateTime.utc(2026)));

      if (id != 'Charlie') {
        library.toggleBookSelection(id);
      }
    }

    store.beforeBookDelete = (book) => book.id == 'Alpha' ? firstBook.future : secondBook.future;

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DataStore>.value(value: store),
          ChangeNotifierProvider<LibraryProvider>.value(value: library),
          ChangeNotifierProvider<MediaUploadQueue>.value(value: queue),
          Provider<BookImportService>.value(value: files),
        ],
        child: const MaterialApp(home: LibraryPage()),
      ),
    );

    await tester.pumpAndSettle();

    Rect bottomBar() {
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      return tester.getRect(find.byWidget(scaffold.bottomNavigationBar!));
    }

    final selectionBar = bottomBar();
    final sizes = <int>[];
    store.addListener(() => sizes.add(store.books.length));
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Deleting 1 of 2 books…'), findsOneWidget);
    expect(bottomBar(), selectionBar);
    firstBook.complete();

    for (final mode in LibraryViewMode.values) {
      library.setViewMode(mode);
      await tester.pumpAndSettle();
      expect(find.text('Deleting 2 of 2 books…'), findsOneWidget);
      expect(bottomBar(), selectionBar);
      expect(find.byTooltip('Delete'), findsNothing);
      expect(find.text('Alpha').hitTestable(), findsNothing);
      expect(find.text('Bravo').hitTestable(), findsNothing);
      expect(find.text('Charlie').hitTestable(), findsWidgets);
      expect(find.text('Alpha'), findsWidgets);
      expect(find.text('Bravo'), findsWidgets);
      expect(sizes, isEmpty);
    }

    secondBook.complete();
    await tester.pumpAndSettle();
    expect(sizes, [1]);
    expect(find.text('Alpha'), findsNothing);
    expect(find.text('Bravo'), findsNothing);
    expect(find.text('Charlie'), findsWidgets);
    expect(find.text('Deleting 2 of 2 books…'), findsOneWidget);
    expect(bottomBar(), selectionBar);
    expect(library.deletion, isNotNull);
    expect(files.deletedBookIds, ['Alpha', 'Bravo']);
    expect(files.deletedGuestCovers, isEmpty);
    files.cleanup.complete();
    await tester.pumpAndSettle();
    expect(files.deletedGuestCovers, ['Alpha', 'Bravo']);
    expect(library.deletion, isNull);
    expect(library.isSelectionMode, isFalse);
  }, variant: const TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.android}));

  testWidgets('bulk deletion keeps failed books, their uploads and their selection for retry', (tester) async {
    final store = DataStore();
    final queue = MediaUploadQueue(await SharedPreferences.getInstance());
    await queue.activateScope(MediaStorageScope(profileKey: 'official', userId: 'user-1'));
    final files = _RecordingBookImportService();
    final library = LibraryProvider()..enterSelectionMode();
    addTearDown(library.dispose);

    for (final id in ['failed', 'deleted']) {
      final book = Book(id: id, title: id, author: 'Author', addedAt: DateTime.utc(2026), coverMediaId: 'cover-$id');
      await store.addBookAndWait(book);
      await queue.enqueueBookFile(book: book, filename: '$id.epub', contentType: 'application/epub+zip');
      library.toggleBookSelection(id);
    }

    store.beforeBookDelete = (book) async {
      if (book.id == 'failed') {
        throw StateError('Write failed');
      }
    };

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DataStore>.value(value: store),
          ChangeNotifierProvider<MediaUploadQueue>.value(value: queue),
          Provider<BookImportService>.value(value: files),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => handleBulkDelete(context, library),
                child: const Text('Delete selection'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Delete selection'));
    await tester.pumpAndSettle();
    final originalScope = queue.activeScope;
    await queue.activateScope(MediaStorageScope(profileKey: 'official', userId: 'user-2'));
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(store.books, hasLength(2));
    expect(files.deletedBookIds, isEmpty);
    await queue.activateScope(originalScope);

    await tester.tap(find.text('Delete selection'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Could not delete 1 of 2 books. Please try again.'), findsOneWidget);
    expect(library.selectedBookIds, {'failed'});
    expect(store.getBook('failed'), isNotNull);
    expect(store.getBook('deleted'), isNull);
    expect(queue.pendingTasks.single.bookId, 'failed');
    expect(files.deletedBookIds, ['deleted']);
    expect(files.cleanupGuard?.call(), isTrue);
    expect(files.deletedPendingCovers, ['official--user-1:deleted']);
    expect(files.deletedCachedCovers, ['official--user-1:cover-deleted']);
    expect(files.deletedGuestCovers, isEmpty);

    store.beforeBookDelete = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('delete 1 book?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(library.isSelectionMode, isFalse);
    expect(files.deletedBookIds, ['deleted', 'failed']);
    expect(queue.pendingTasks, isEmpty);
  });

  testWidgets('a switch after commit preserves deleted IDs and only clears the original uploads', (tester) async {
    final store = DataStore();
    final queue = MediaUploadQueue(await SharedPreferences.getInstance());
    final first = MediaStorageScope(profileKey: 'official', userId: 'first');
    final second = MediaStorageScope(profileKey: 'official', userId: 'second');
    final files = _RecordingBookImportService();
    final book = Book(id: 'shared', title: 'Book', author: 'Author', fileHash: 'hash', addedAt: DateTime(2026));

    await store.addBookAndWait(book);
    await queue.activateScope(first);
    await queue.enqueueBookFile(book: book, filename: 'first.epub', contentType: 'application/epub+zip');
    store.withBookExclusions = (_, commit) async {
      await commit();
      await queue.activateScope(second);
      await queue.enqueueBookFile(book: book, filename: 'second.epub', contentType: 'application/epub+zip');
    };

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DataStore>.value(value: store),
          ChangeNotifierProvider<MediaUploadQueue>.value(value: queue),
          Provider<BookImportService>.value(value: files),
        ],
        child: const MaterialApp(home: Scaffold()),
      ),
    );

    final context = tester.element(find.byType(Scaffold));
    final deleted = await deleteLibraryBooks(context, captureBookDeleteScope(context), {book.id});
    expect(deleted, {book.id});
    expect(queue.pendingTasks.single.filename, 'second.epub');
    expect(files.deletedBookIds, isEmpty);

    await queue.activateScope(first);
    expect(queue.pendingTasks, isEmpty);
  });

  testWidgets('guest deletion removes only the permanent guest cover', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final mediaUploadQueue = MediaUploadQueue(prefs);
    final importService = _RecordingBookImportService();
    final book = Book(id: 'book-1', title: 'Delete Guest', author: 'Author', addedAt: DateTime.utc(2026));
    await repository.upsert(book);
    await tester.pump();

    final router = GoRouter(
      initialLocation: '/library/books/${book.id}',
      routes: [
        GoRoute(
          path: '/library/books',
          builder: (context, state) => const Scaffold(body: Text('Library books')),
        ),
        GoRoute(
          path: '/library/books/:bookId',
          builder: (context, state) => BookDetailsPage(id: state.pathParameters['bookId']),
        ),
      ],
    );

    addTearDown(router.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DataStore>.value(value: dataStore),
          ChangeNotifierProvider<MediaUploadQueue>.value(value: mediaUploadQueue),
          Provider<BookImportService>.value(value: importService),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );

    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(importService.deletedGuestCovers, [book.id]);
    expect(importService.deletedPendingCovers, isEmpty);
    expect(importService.deletedCachedCovers, isEmpty);
    expect(await repository.getById(book.id), isNull);
  });

  testWidgets('details overflow menu shows download before delete', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final mediaUploadQueue = MediaUploadQueue(prefs);
    final importService = _RecordingBookImportService();
    final book = Book(id: 'book-1', title: 'Download Me', author: 'Author', addedAt: DateTime.utc(2026));
    await repository.upsert(book);
    await tester.pump();

    final router = GoRouter(
      initialLocation: '/library/books/${book.id}',
      routes: [
        GoRoute(
          path: '/library/books',
          builder: (context, state) => const Scaffold(body: Text('Library books')),
        ),
        GoRoute(
          path: '/library/books/:bookId',
          builder: (context, state) => BookDetailsPage(id: state.pathParameters['bookId']),
        ),
      ],
    );

    addTearDown(router.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DataStore>.value(value: dataStore),
          ChangeNotifierProvider<MediaUploadQueue>.value(value: mediaUploadQueue),
          Provider<BookImportService>.value(value: importService),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );

    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    final downloadTop = tester.getTopLeft(find.text('Download')).dy;
    final deleteTop = tester.getTopLeft(find.text('Delete')).dy;
    expect(downloadTop, lessThan(deleteTop));
  });

  testWidgets('details overflow download saves the cached book file', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final mediaUploadQueue = MediaUploadQueue(prefs);
    final importService = _RecordingBookImportService();
    final downloadService = _RecordingBookDownloadService();
    final bytes = Uint8List.fromList('cached epub bytes'.codeUnits);

    final book = Book(
      id: 'book-1',
      title: 'Download Me',
      author: 'Author',
      fileFormat: BookFormat.epub,
      fileHash: MediaCacheService().sha256Hex(bytes),
      addedAt: DateTime.utc(2026),
    );

    importService.bookFiles[book.id] = bytes;
    await repository.upsert(book);
    await tester.pump();

    final router = GoRouter(
      initialLocation: '/library/books/${book.id}',
      routes: [
        GoRoute(
          path: '/library/books',
          builder: (context, state) => const Scaffold(body: Text('Library books')),
        ),
        GoRoute(
          path: '/library/books/:bookId',
          builder: (context, state) => BookDetailsPage(id: state.pathParameters['bookId']),
        ),
      ],
    );

    addTearDown(router.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<DataStore>.value(value: dataStore),
          ChangeNotifierProvider<MediaUploadQueue>.value(value: mediaUploadQueue),
          Provider<BookImportService>.value(value: importService),
          Provider<MediaCacheService>.value(
            value: MediaCacheService(
              hashFile: (candidate) async {
                expect(candidate, bytes);
                return book.fileHash!;
              },
            ),
          ),
          Provider<BookDownloadService>.value(value: downloadService),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );

    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(downloadService.savedBooks, [book.id]);
    expect(downloadService.savedBytes, bytes);
    expect(find.text('Downloaded "Download Me"'), findsOneWidget);
  });
}

class _RecordingBookImportService extends BookImportService {
  final List<String> deletedBookIds = [];
  bool Function()? cleanupGuard;
  final cleanup = Completer<void>();

  @override
  Future<void> deleteBookFiles(Set<String> bookIds, {bool Function()? isCurrent}) async {
    cleanupGuard = isCurrent;
    deletedBookIds.addAll(bookIds);
    if (bookIds.length > 1) {
      await cleanup.future;
    }
  }

  final List<String> deletedPendingCovers = [];
  final List<String> deletedGuestCovers = [];
  final List<String> deletedCachedCovers = [];
  final Map<String, Uint8List> bookFiles = {};

  @override
  Future<void> deletePendingCoverFile(MediaStorageScope scope, String bookId) async {
    deletedPendingCovers.add('${scope.persistenceKey}:$bookId');
  }

  @override
  Future<void> deleteGuestCoverFile(String bookId) async {
    deletedGuestCovers.add(bookId);
  }

  @override
  Future<void> deleteCoverFile(MediaStorageScope scope, String mediaId) async {
    deletedCachedCovers.add('${scope.persistenceKey}:$mediaId');
  }

  @override
  Future<Uint8List?> getBookFile(String bookId) async {
    return bookFiles[bookId];
  }

  @override
  Future<void> storeBookFile(String bookId, String extension, Uint8List bytes) async {
    bookFiles[bookId] = bytes;
  }
}

class _RecordingBookDownloadService extends BookDownloadService {
  final List<String> savedBooks = [];
  Uint8List? savedBytes;

  @override
  Future<BookDownloadResult> saveBookFile({required Book book, required Uint8List bytes}) async {
    savedBooks.add(book.id);
    savedBytes = bytes;
    return const BookDownloadResult.saved('/downloads/download-me.epub');
  }
}
