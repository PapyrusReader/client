import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/data/repositories/library_repository.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/annotation.dart';
import 'package:papyrus/media/media_cache_service.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/auth/auth_models.dart';
import 'package:papyrus/services/book_import_service_stub.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:papyrus/pages/reader_page.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_helpers.dart';

void main() {
  for (final format in BookFormat.values) {
    testWidgets('explicit $format location takes precedence over resume position', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final preferences = PreferencesProvider(await SharedPreferences.getInstance());
      final ReaderLocator target =
          const [BookFormat.epub, BookFormat.mobi, BookFormat.azw3, BookFormat.txt].contains(format)
          ? EpubReaderLocator(spineIndex: 3, textOffset: 456, localProgression: .25, totalProgression: .4)
          : PdfReaderLocator(pageIndex: 7, pageOffset: .35, totalProgression: .4);
      final ReaderLocator resume =
          const [BookFormat.epub, BookFormat.mobi, BookFormat.azw3, BookFormat.txt].contains(format)
          ? EpubReaderLocator(spineIndex: 1, textOffset: 0, localProgression: 0, totalProgression: .1)
          : PdfReaderLocator(pageIndex: 1, pageOffset: 0, totalProgression: .1);
      final book = buildTestBook(
        id: 'location-book',
        fileFormat: format,
        customMetadata: {'reader_locator': resume.toJson()},
      );
      final store = DataStore()..loadData(books: [book]);
      addTearDown(store.dispose);
      final cache = _ReaderMediaCache();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: store),
            ChangeNotifierProvider.value(value: preferences),
            Provider<MediaCacheService>.value(value: cache),
            Provider<BookImportService>(create: (_) => BookImportService()),
            ChangeNotifierProvider<AuthProvider>(create: (_) => _ReaderAuth()),
          ],
          child: MaterialApp(
            home: ReaderPage(bookId: book.id, location: jsonEncode(target.toJson())),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final reader = tester.widget<PapyrusReader>(find.byType(PapyrusReader));
      expect(reader.initialLocator, target);
      expect(reader.onNote, isNull);
      reader.onLocatorChanged!(target);
      reader.onActivity!(
        ReaderActivityEvent(ready: true, visible: true, cause: ReaderNavigationCause.restore, locator: target),
      );
      reader.document.onPdfViewChanged?.call(
        const PdfViewState(pageIndex: 7, zoom: 1.5, centerX: .5, centerY: .5, fitMode: PdfFitMode.custom),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(preferences.pdfView('guest', book.id), isEmpty);
      expect(cache.loads, 1);
      expect(store.getBook(book.id)!.customMetadata!['reader_locator'], resume.toJson());
      final readerContext = tester.element(find.byType(PapyrusReader));

      showDialog<void>(
        context: readerContext,
        builder: (context) => Dialog(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: reader.builders.toolbarActions!(
              context,
              ReaderToolbarContext(
                document: reader.document,
                // A page turn is in flight. The toolbar still shows the committed location.
                isBusy: true,
                snapshot: ReaderReadySnapshot(
                  document: reader.document,
                  preferences: const ReaderPreferences(),
                  capabilities: const ReaderCapabilities(),
                  locator: target,
                ),
                openTableOfContents: () {},
                openSettings: () {},
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        tester.getCenter(find.byTooltip('New note')).dx,
        greaterThan(tester.getCenter(find.byTooltip('Add bookmark')).dx),
      );
      await tester.tap(find.byTooltip('Add bookmark'));
      await tester.pump();
      expect(store.getBookmarksForBook(book.id).single.readerLocator, target.toJson());
      await tester.tap(find.byTooltip('New note'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.widgetWithText(TextFormField, 'Title'), 'Freehand thought');
      await tester.enterText(find.byKey(const Key('note-content-field')), 'Independent of the reading position');
      await tester.tap(find.text('Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(store.notes.single.bookId, book.id);
      expect(store.notes.single.content, 'Independent of the reading position');
      expect(store.notes.single.location, isNull);
      Navigator.of(readerContext).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final cancelled = reader.confirmNavigation!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Update reading position?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(await cancelled, isFalse);
      expect(store.getBook(book.id)!.customMetadata!['reader_locator'], resume.toJson());

      final confirmed = reader.confirmNavigation!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Continue reading'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(await confirmed, isTrue);
      expect(tester.widget<PapyrusReader>(find.byType(PapyrusReader)).confirmNavigation, isNull);

      final ReaderLocator continued = target is EpubReaderLocator
          ? EpubReaderLocator(spineIndex: 3, textOffset: 600, localProgression: .5, totalProgression: .5)
          : PdfReaderLocator(pageIndex: 8, pageOffset: 0, totalProgression: .5);
      reader.onLocatorChanged!(continued);
      reader.onActivity!(
        ReaderActivityEvent(
          ready: true,
          visible: true,
          cause: ReaderNavigationCause.turn,
          locator: continued,
        ),
      );
      const view = PdfViewState(pageIndex: 8, zoom: 1.5, centerX: .5, centerY: .5, fitMode: PdfFitMode.custom);
      reader.document.onPdfViewChanged?.call(view);
      await tester.pump(const Duration(seconds: 1));
      expect(store.getBook(book.id)!.customMetadata!['reader_locator'], continued.toJson());
      expect(preferences.pdfView('guest', book.id), view.toJson());
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('reopening uses the committed locator while the library snapshot is one page behind', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = PreferencesProvider(await SharedPreferences.getInstance());
    final previous = EpubReaderLocator(spineIndex: 1, textOffset: 120, localProgression: .7, totalProgression: .05);
    final saved = EpubReaderLocator(spineIndex: 2, textOffset: 0, localProgression: 0, totalProgression: .06);

    final book = buildTestBook(
      id: 'reopening',
      fileFormat: BookFormat.epub,
      customMetadata: {'reader_locator': saved.toJson()},
    );

    final repository = InMemoryBookRepository();
    await repository.upsert(book);
    final store = DataStore(bookRepository: repository);
    addTearDown(store.dispose);
    await tester.pump();

    store.replaceBooksFromSync([
      book.copyWith(customMetadata: {'reader_locator': previous.toJson()}),
    ]);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: store),
          ChangeNotifierProvider.value(value: preferences),
          Provider<MediaCacheService>.value(value: _ReaderMediaCache()),
          Provider<BookImportService>(create: (_) => BookImportService()),
          ChangeNotifierProvider<AuthProvider>(create: (_) => _ReaderAuth()),
        ],
        child: MaterialApp(home: ReaderPage(bookId: book.id)),
      ),
    );

    await tester.pump();
    final reader = tester.widget<PapyrusReader>(find.byType(PapyrusReader));
    expect(reader.initialLocator, saved);
    store.replaceBooksFromSync([book]);
    await tester.pump();
    expect(tester.widget<PapyrusReader>(find.byType(PapyrusReader)), same(reader));

    final selection = ReaderSelection(text: 'Quote', start: previous, end: saved);

    final annotation = Annotation(
      id: 'selection',
      bookId: book.id,
      selectedText: selection.text,
      location: BookLocation(pageNumber: 1, selection: selection.toJson()),
      createdAt: DateTime.utc(2026),
    );

    store.loadData(books: [book], annotations: [annotation]);
    await tester.pump();
    expect(tester.widget<PapyrusReader>(find.byType(PapyrusReader)).highlights.single.id, annotation.id);
  });

  testWidgets('invalid requested location does not fall back to the resume position', (tester) async {
    final store = DataStore()
      ..loadData(
        books: [buildTestBook(id: 'epub-book', fileFormat: BookFormat.epub)],
      );
    addTearDown(store.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: store,
        child: const MaterialApp(
          home: ReaderPage(bookId: 'epub-book', location: '[]'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('This saved location could not be opened.'), findsOneWidget);
    expect(find.byType(PapyrusReader), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('host theme changes keep the same open document and avoid rereading media', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 668);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final preferences = PreferencesProvider(await SharedPreferences.getInstance());

    final dataStore = DataStore()
      ..loadData(
        books: [buildTestBook(id: 'epub-book', fileFormat: BookFormat.epub)],
      );

    final gate = Completer<void>();
    final cache = _ReaderMediaCache(gate: gate);
    addTearDown(dataStore.dispose);
    late StateSetter updateTheme;
    var dark = false;

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: dataStore),
          ChangeNotifierProvider.value(value: preferences),
          Provider<MediaCacheService>.value(value: cache),
          Provider<BookImportService>(create: (_) => BookImportService()),
          ChangeNotifierProvider<AuthProvider>(create: (_) => _ReaderAuth()),
        ],
        child: StatefulBuilder(
          builder: (context, setState) {
            updateTheme = setState;

            return MaterialApp(
              theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light),
              home: const ReaderPage(bookId: 'epub-book'),
            );
          },
        ),
      ),
    );

    expect(find.byTooltip('Back'), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    final openingIcon = tester.getRect(find.byType(BackButtonIcon));
    expect(openingIcon.center, const Offset(40, 32), reason: 'Match the mobile Book Details toolbar');
    final iconContext = tester.element(find.byType(BackButtonIcon));
    expect(IconTheme.of(iconContext).color, Theme.of(iconContext).colorScheme.onSurface);
    final openingTarget = tester.getRect(find.byType(BackButton));
    expect(openingTarget.size, const Size.square(kMinInteractiveDimension));
    final loaderCenter = tester.getCenter(find.byType(CircularProgressIndicator));
    expect(loaderCenter, tester.view.physicalSize.center(Offset.zero));
    gate.complete();

    for (var frame = 0; frame < 8 && find.byType(PapyrusReader).evaluate().isEmpty; frame++) {
      await tester.pump();
    }

    expect(cache.loads, 1, reason: tester.widgetList<Text>(find.byType(Text)).map((text) => text.data).join(' / '));
    expect(find.byType(PapyrusReader), findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(tester.getRect(find.byType(BackButtonIcon)), openingIcon);
    expect(tester.getRect(find.byType(BackButton)), openingTarget);
    expect(tester.getCenter(find.byType(CircularProgressIndicator)), loaderCenter);
    final before = tester.widget<PapyrusReader>(find.byType(PapyrusReader)).document;
    updateTheme(() => dark = true);
    await tester.pump();
    await tester.pump();
    expect(tester.widget<PapyrusReader>(find.byType(PapyrusReader)).document, same(before));
    expect(cache.loads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Back leaves a pending media load and ignores its late completion', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = PreferencesProvider(await SharedPreferences.getInstance());
    final store = DataStore()
      ..loadData(
        books: [buildTestBook(id: 'large-book', fileFormat: BookFormat.epub)],
      );
    final gate = Completer<void>();
    final cache = _ReaderMediaCache(gate: gate);
    final router = GoRouter(
      initialLocation: '/library',
      routes: [
        GoRoute(
          path: '/library',
          builder: (context, state) => Scaffold(
            body: TextButton(onPressed: () => context.push('/reader'), child: const Text('Open book')),
          ),
        ),
        GoRoute(
          path: '/reader',
          builder: (_, _) => const ReaderPage(bookId: 'large-book'),
        ),
      ],
    );
    addTearDown(store.dispose);
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: store),
          ChangeNotifierProvider.value(value: preferences),
          Provider<MediaCacheService>.value(value: cache),
          Provider<BookImportService>(create: (_) => BookImportService()),
          ChangeNotifierProvider<AuthProvider>(create: (_) => _ReaderAuth()),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );

    await tester.tap(find.text('Open book'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(cache.loads, 1);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Open book'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(PapyrusReader), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile switch during media loading ends the spinner without opening the old book', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = PreferencesProvider(await SharedPreferences.getInstance());
    final book = buildTestBook(id: 'shared-id', fileFormat: BookFormat.epub);
    final originalProfile = _ReaderBookRepository();
    final dataStore = DataStore(bookRepository: originalProfile)..loadData(books: [book]);
    final gate = Completer<void>();
    final cache = _ReaderMediaCache(gate: gate);
    addTearDown(dataStore.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: dataStore),
          ChangeNotifierProvider.value(value: preferences),
          Provider<MediaCacheService>.value(value: cache),
          Provider<BookImportService>(create: (_) => BookImportService()),
          ChangeNotifierProvider<AuthProvider>(create: (_) => _ReaderAuth()),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(builder: (_) => const ReaderPage(bookId: 'shared-id')),
                ),
                child: const Text('Open book'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open book'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(cache.loads, 1);
    originalProfile.isCurrent = false;
    dataStore.loadData(books: [book.copyWith(title: 'Other profile book')]);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(PapyrusReader), findsNothing);
    expect(find.text('Your library changed. Reopen this book from the library.'), findsOneWidget);
    expect(dataStore.getBook(book.id)!.title, 'Other profile book');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Open book'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('Opening a book', _openingTests);
}

void _openingTests() {
  testWidgets('a direct reader link waits for Retry after a failed download', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = PreferencesProvider(await SharedPreferences.getInstance());
    final book = buildTestBook(id: 'remote', fileFormat: BookFormat.epub);
    final store = DataStore()..loadData(books: [book]);
    final gate = Completer<void>();
    final cache = _ReaderMediaCache(gate: gate);
    addTearDown(store.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: store),
          ChangeNotifierProvider.value(value: preferences),
          Provider<MediaCacheService>.value(value: cache),
          Provider<BookImportService>(create: (_) => BookImportService()),
          ChangeNotifierProvider<AuthProvider>(create: (_) => _ReaderAuth()),
        ],
        child: MaterialApp(home: ReaderPage(bookId: book.id)),
      ),
    );

    await tester.pump();
    gate.completeError(TimeoutException('unreachable'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Reconnect to download'), findsOneWidget);
    expect(cache.loads, 1);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(cache.loads, 2);
    expect(find.byType(PapyrusReader), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('explains when a book format is not supported', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = PreferencesProvider(await SharedPreferences.getInstance());

    final dataStore = DataStore()
      ..loadData(
        books: [buildTestBook(id: 'mobi-book', fileFormat: null)],
      );

    addTearDown(dataStore.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: dataStore),
          ChangeNotifierProvider.value(value: preferences),
        ],
        child: const MaterialApp(home: ReaderPage(bookId: 'mobi-book')),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('This book format is not supported yet.'), findsOneWidget);
  });
}

class _ReaderMediaCache extends MediaCacheService {
  _ReaderMediaCache({this.gate});

  final Completer<void>? gate;
  int loads = 0;

  @override
  Future<Uint8List> ensureBookFileCached(
    Book book, {
    required LocalBookFileReader readLocalBookFile,
    required LocalBookFileWriter writeLocalBookFile,
    required MediaDownloader downloadMedia,
  }) async {
    loads++;
    if (loads == 1) {
      await gate?.future;
    }

    return Uint8List.fromList([1, 2, 3]);
  }
}

class _ReaderAuth extends ChangeNotifier implements AuthProvider {
  @override
  PapyrusUser? get user => null;

  @override
  Future<Uint8List> downloadMedia(String assetId) async => Uint8List(0);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ReaderBookRepository extends InMemoryBookRepository implements EditableBookRepository {
  @override
  bool isCurrent = true;

  @override
  Future<void> update(Book book, {required Book previous}) => upsert(book);
}
