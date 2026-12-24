import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/widgets/library/collection_grid.dart';
import 'package:papyrus/opds/opds_downloads.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/services/book_import_result.dart';
import 'package:papyrus/services/book_import_session.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:papyrus/widgets/opds/opds_download_actions.dart';
import 'package:papyrus/widgets/opds/opds_download_panel.dart';
import 'package:papyrus/widgets/opds/opds_feed_view.dart';
import 'package:papyrus/widgets/opds/opds_publication_tile.dart';
import 'package:papyrus/widgets/opds/opds_publication_details.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:provider/provider.dart';

import 'relay_fixture_client.dart';

final _catalog = OpdsCatalog(id: 'catalog', name: 'Public library', uri: Uri.parse('https://books.test/feed'));
final _epub = OpdsLink(
  uri: Uri.parse('https://books.test/book.epub'),
  type: 'application/epub+zip',
  title: 'EPUB with images for current e-readers',
  length: 546816,
  rels: ['download'],
);
final _pdf = OpdsLink(uri: Uri.parse('https://books.test/book.pdf'), type: 'application/pdf', rels: ['download']);
final _gateway = OpdsHttpClient(clientFactory: () => MockRelayClient((_) async => http.Response('book', 200)));

OpdsPublication _publication({String id = 'one', String title = 'Pride and Prejudice', String? description}) =>
    OpdsPublication(
      id: id,
      title: title,
      authors: ['Jane Austen'],
      description: description,
      language: 'English',
      publisher: 'A publisher',
      links: [_epub, _pdf],
    );

Future<void> _mount(
  WidgetTester tester,
  Widget child, {
  required ThemeData theme,
  double width = 360,
  double height = 900,
  double textScale = 1,
  OpdsDownloads? downloads,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final transfers = downloads ?? OpdsDownloads(captureImport: () => throw StateError('Unused import'));

  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: transfers,
      child: MaterialApp(
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: AppMotionScope(
          reduceAnimations: true,
          child: Scaffold(body: SafeArea(child: child)),
        ),
      ),
    ),
  );

  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    transfers.dispose();
  });

  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

BookImportSession _unusedSession() => BookImportSession(
  process: (_, _) async => throw StateError('Import must not start'),
  deleteFile: (_) async {},
  commit: (_, _) async => throw StateError('Commit must not start'),
  isCurrent: () => true,
);

class _PendingHttp extends OpdsHttpClient {
  final response = Completer<OpdsResponse>();
  void Function(int, int?)? reportProgress;

  @override
  Future<OpdsResponse> get(
    OpdsCatalog catalog,
    Uri uri, {
    OpdsCredentials? credentials,
    OpdsCancellation? cancellation,
    void Function(int, int?)? onProgress,
    int maxBytes = 8 * 1024 * 1024,
  }) {
    reportProgress = onProgress;

    cancellation?.addListener(() {
      if (!response.isCompleted) {
        response.completeError(const OpdsCancelled());
      }
    });

    return response.future;
  }
}

Widget _panel(OpdsDownloads downloads, {ValueChanged<OpdsDownloadJob>? onRetry}) => AnimatedBuilder(
  animation: downloads,
  builder: (_, _) => Align(
    alignment: Alignment.bottomCenter,
    child: OpdsDownloadsButton(downloads: downloads, onRetry: onRetry ?? (_) {}),
  ),
);

void main() {
  for (final (size, textScale) in [
    (const Size(375, 667), 1.0),
    (const Size(320, 568), 1.0),
    (const Size(375, 667), 1.5),
  ]) {
    testWidgets('catalog details fit $size at text scale $textScale with bottom navigation', (tester) async {
      final downloads = OpdsDownloads(captureImport: _unusedSession);

      await _mount(
        tester,
        Scaffold(
          appBar: AppBar(title: const Text('Catalog header')),
          bottomNavigationBar: NavigationBar(
            destinations: const [
              NavigationDestination(icon: Icon(Icons.dashboard), label: 'Dashboard'),
              NavigationDestination(icon: Icon(Icons.book), label: 'Library'),
            ],
          ),
          body: OpdsPublicationDetails(
            catalog: _catalog,
            publication: _publication(
              title: "Alice's Adventures in Wonderland",
              description: List.filled(50, 'A long book description.').join('\n\n'),
            ),
            httpClient: _gateway,
            downloads: downloads,
            onDownload: (_) {},
            onNavigate: (_) {},
          ),
        ),
        theme: AppTheme.dark,
        width: size.width,
        height: size.height,
        textScale: textScale,
        downloads: downloads,
      );

      expect(tester.takeException(), isNull);

      final navigationTop = tester.getTopLeft(find.byType(NavigationBar)).dy;
      final viewport = find.byType(SingleChildScrollView);
      expect(tester.getBottomLeft(viewport).dy, navigationTop);
      await tester.dragFrom(Offset(size.width / 2, navigationTop - 30), const Offset(0, -1000));
      await _settle(tester);
      expect(find.text('Add to library').hitTestable(), findsNothing);
      expect(find.byType(TabBar), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final width in [360.0, 424.0]) {
    testWidgets('mobile $width details scroll continuously and expose alternate formats', (tester) async {
      final downloads = OpdsDownloads(captureImport: _unusedSession);

      await _mount(
        tester,
        Scaffold(
          appBar: AppBar(title: const Text('Catalog header')),
          body: OpdsPublicationDetails(
            catalog: _catalog,
            publication: _publication(description: List.filled(50, 'A long book description.').join('\n\n')),
            httpClient: _gateway,
            downloads: downloads,
            onDownload: (_) {},
            onNavigate: (_) {},
          ),
        ),
        theme: AppTheme.dark,
        width: width,
        downloads: downloads,
      );

      final description = find.byKey(const Key('opds-description'));
      await tester.dragFrom(Offset(width / 2, 750), const Offset(0, -650));
      await _settle(tester);
      expect(tester.getTopLeft(description).dx, 16);
      expect(find.text('Add to library').hitTestable(), findsNothing);
      final descriptionTop = tester.getTopLeft(description).dy;
      await tester.dragFrom(Offset(width / 2, 750), const Offset(0, -200));
      await _settle(tester);
      expect(tester.getTopLeft(description).dy, lessThan(descriptionTop));
      await tester.dragFrom(Offset(width / 2, 200), const Offset(0, 1800));
      await _settle(tester);
      expect(find.text('Add to library').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('Choose format'));
      await _settle(tester);
      expect(find.byType(MenuItemButton), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('phone cards keep author next to title and preserve equal cover sizes', (tester) async {
    await _mount(
      tester,
      OpdsFeedView(
        catalog: _catalog,
        feed: OpdsFeed(
          uri: _catalog.uri,
          title: 'Pride and Prejudice by Jane Austen',
          publications: [
            _publication(title: 'Short title'),
            _publication(id: 'two', title: 'A much longer title that needs two lines'),
          ],
        ),
        httpClient: _gateway,
        onNavigate: (_, _) {},
        onOpenPublication: (_) {},
        libraryBookId: (_) => 'saved-book',
        isGridView: true,
        onPage: (_, _) {},
      ),
      theme: AppTheme.dark,
      width: 424,
    );

    final card = find.byKey(const ValueKey('one'));
    final title = find.descendant(of: card, matching: find.text('Short title'));
    expect(tester.getSize(title).height, lessThan(26));
    final author = find.descendant(of: card, matching: find.text('Jane Austen'));
    expect(tester.getTopLeft(author).dy - tester.getBottomLeft(title).dy, lessThanOrEqualTo(8));
    expect(tester.widget<Text>(find.descendant(of: card, matching: find.text('EPUB, PDF'))).maxLines, 1);
    final cover = tester.getRect(find.descendant(of: card, matching: find.byType(OpdsCover)));

    final other = tester.getRect(
      find.descendant(of: find.byKey(const ValueKey('two')), matching: find.byType(OpdsCover)),
    );

    final libraryGrid = CollectionGrid.geometry(
      tester.element(card),
      424,
      preferredWidth: CollectionGridSize.defaultWidth,
    );
    expect(tester.getSize(card).height, libraryGrid.delegate.mainAxisExtent);
    expect(cover.size, other.size);
    expect(find.text('In library'), findsNothing);

    final badge = tester.getRect(find.descendant(of: card, matching: find.text('EPUB, PDF')));
    expect(cover.contains(badge.topLeft), isTrue);
    expect(cover.contains(badge.bottomRight), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('relay failure offers retry without a manual browser download', (tester) async {
    final downloads = OpdsDownloads(
      captureImport: _unusedSession,
      httpClient: OpdsHttpClient(
        clientFactory: () => MockRelayClient((_) async {
          throw http.ClientException('Relay unavailable');
        }),
      ),
    );

    await downloads.start(_catalog, _publication(), _epub);
    await _mount(tester, _panel(downloads), theme: AppTheme.light, downloads: downloads);
    await tester.tap(find.byTooltip('Downloads'));
    await _settle(tester);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.textContaining('Papyrus catalog server'), findsOneWidget);
    expect(find.text('Download in browser'), findsNothing);
    expect(find.textContaining('Library → Add book'), findsNothing);
  });

  final themes = [('light', AppTheme.light), ('dark', AppTheme.dark), ('eink', AppTheme.eink)];

  for (final (name, theme) in themes) {
    for (final width in [360.0, 1280.0]) {
      testWidgets('$name $width feed switches grid/list and keeps navigation and pagination usable', (tester) async {
        final grid = ValueNotifier(true);
        addTearDown(grid.dispose);
        Uri? navigated;
        Uri? paged;

        final feed = OpdsFeed(
          uri: _catalog.uri,
          title: 'Popular books',
          currentPage: 2,
          itemsPerPage: 25,
          totalItems: 51,
          navigation: [
            OpdsLink(
              uri: Uri.parse('https://books.test/author'),
              title: 'An author collection',
              description: 'Jane Austen · novels and stories',
              imageUri: Uri.parse('data:image/png;base64,AA=='),
            ),
          ],
          publications: [
            _publication(),
            _publication(id: 'two', title: 'Short'),
          ],
          links: [
            OpdsLink(uri: Uri.parse('https://books.test/feed?page=1'), rels: ['previous']),
            OpdsLink(uri: Uri.parse('https://books.test/feed?page=3'), rels: ['next']),
          ],
        );

        await _mount(
          tester,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ValueListenableBuilder<bool>(
              valueListenable: grid,
              builder: (_, isGrid, _) => OpdsFeedView(
                catalog: _catalog,
                feed: feed,
                httpClient: _gateway,
                isGridView: isGrid,
                onNavigate: (uri, _) => navigated = uri,
                onPage: (uri, _) => paged = uri,
                onOpenPublication: (_) {},
              ),
            ),
          ),
          theme: theme,
          width: width,
        );

        expect(find.text('Jane Austen · novels and stories'), findsOneWidget);
        expect(find.byIcon(Icons.folder_outlined), findsNothing);
        final first = find.byKey(const ValueKey('one'));
        final second = find.byKey(const ValueKey('two'));
        expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
        expect(tester.getTopLeft(second).dx, greaterThan(tester.getTopLeft(first).dx));

        expect(
          tester.getBottomLeft(find.descendant(of: first, matching: find.byType(OpdsCover))).dy,
          tester.getBottomLeft(find.descendant(of: second, matching: find.byType(OpdsCover))).dy,
          reason: 'Grid covers align when titles occupy different numbers of lines.',
        );

        await tester.tap(find.text('An author collection'));
        expect(navigated, Uri.parse('https://books.test/author'));
        expect(find.byType(SegmentedButton<bool>), findsNothing);
        grid.value = false;
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(first).dx, tester.getTopLeft(second).dx);
        expect(tester.getTopLeft(second).dy, greaterThan(tester.getTopLeft(first).dy));
        grid.value = true;
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
        await tester.scrollUntilVisible(find.byTooltip('Next page'), 200, scrollable: find.byType(Scrollable).first);
        final previous = find.byTooltip('Previous page');
        final next = find.byTooltip('Next page');
        expect(find.text('Page 2 of 3'), findsOneWidget);
        expect(tester.getCenter(find.text('Page 2 of 3')).dx, closeTo(width / 2, 1));
        expect(tester.getRect(previous).overlaps(tester.getRect(next)), isFalse);
        expect(tester.getSize(next).width, lessThan(160));
        expect(tester.getRect(previous).left, greaterThanOrEqualTo(16));
        expect(tester.getRect(next).right, lessThanOrEqualTo(width - 16));
        await tester.tap(next);
        expect(paged, feed.nextLink!.uri);
        await tester.tap(previous);
        expect(paged, feed.previousLink!.uri);
        expect(tester.takeException(), isNull);
      });
    }

    for (final width in [360.0, 1280.0]) {
      testWidgets('$name $width full details preserve paragraphs and offer formats in an anchored menu', (
        tester,
      ) async {
        final description = List.generate(
          12,
          (index) =>
              'Paragraph ${index + 1}. This edition includes notes about the story, its characters, and the original publication.',
        ).join('\n\n');

        final selected = <OpdsLink>[];
        final downloads = OpdsDownloads(captureImport: _unusedSession);

        await _mount(
          tester,
          Padding(
            padding: const EdgeInsets.all(16),
            child: OpdsPublicationDetails(
              catalog: _catalog,
              publication: _publication(description: description),
              httpClient: _gateway,
              downloads: downloads,
              onNavigate: (_) {},
              onDownload: selected.add,
            ),
          ),
          theme: theme,
          width: width,
          downloads: downloads,
        );

        expect(find.byType(Dialog), findsNothing);
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.text(_catalog.name), findsNothing);
        final text = tester.widget<Text>(find.byKey(const Key('opds-description')));
        expect(text.maxLines, isNull);
        expect(text.data, description);
        await tester.tap(find.text('Add to library'));
        await _settle(tester);
        expect(selected, [_epub]);
        expect(find.byType(BottomSheet), findsNothing);
        await tester.tap(find.byTooltip('Choose format'));
        await _settle(tester);
        expect(find.byType(MenuItemButton), findsNWidgets(2));
        expect(find.text('Recommended'), findsNothing);
        expect(find.text(_epub.title!), findsOneWidget);
        expect(find.text('534 KB'), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.byType(Dialog), findsNothing);
        await tester.tap(find.widgetWithText(MenuItemButton, 'PDF'));
        await _settle(tester);
        expect(selected, [_epub, _pdf]);

        expect(find.byType(MenuItemButton), findsNothing);
        expect(find.byType(BottomSheet), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('an unsupported ZIP alongside an EPUB leaves a single add action', (tester) async {
    final downloads = OpdsDownloads(captureImport: _unusedSession);
    final zip = OpdsLink(uri: _catalog.uri.resolve('/book.zip'), type: 'application/zip', rels: ['download']);
    final selected = <OpdsLink>[];
    await _mount(
      tester,
      OpdsPublicationDetails(
        catalog: _catalog,
        publication: OpdsPublication(id: 'one', title: 'Book', links: [_epub, zip]),
        httpClient: _gateway,
        downloads: downloads,
        onDownload: selected.add,
        onNavigate: (_) {},
      ),
      theme: AppTheme.dark,
      downloads: downloads,
    );
    expect(find.byTooltip('Choose format'), findsNothing);
    await tester.tap(find.text('Add to library'));
    expect(selected, [_epub]);
  });

  testWidgets('choosing another format keeps the details in place as progress arrives', (tester) async {
    final gateway = _PendingHttp();
    final downloads = OpdsDownloads(httpClient: gateway, captureImport: _unusedSession);
    final book = _publication();
    await _mount(
      tester,
      OpdsPublicationDetails(
        catalog: _catalog,
        publication: book,
        httpClient: gateway,
        downloads: downloads,
        onDownload: (link) => downloads.start(_catalog, book, link),
        onNavigate: (_) {},
      ),
      theme: AppTheme.eink,
      downloads: downloads,
    );
    await tester.tap(find.byTooltip('Choose format'));
    await _settle(tester);
    final information = find.text('Information');
    final before = tester.getRect(information);
    await tester.tap(find.widgetWithText(MenuItemButton, 'PDF'));
    await _settle(tester);
    expect(find.byType(MenuItemButton), findsNothing);
    expect(downloads.jobs.single.link, _pdf);
    expect(tester.getRect(information), before);
    final progress = find.byType(OpdsTransferProgress);
    final author = find.text('Jane Austen');
    expect(tester.getCenter(progress).dx, tester.getCenter(author).dx);

    tester.view.physicalSize = const Size(1200, 900);
    await _settle(tester);
    expect(tester.getTopLeft(progress).dx, tester.getTopLeft(author).dx);

    tester.view.physicalSize = const Size(360, 900);
    await _settle(tester);
    final position = tester.getRect(progress);
    gateway.reportProgress!(25, null);
    await tester.pump();
    final ring = find.byType(AppCircularProgressIndicator);
    expect(tester.widget<AppCircularProgressIndicator>(ring).value, isNull);

    gateway.reportProgress!(37, 100);
    await tester.pump();
    expect(tester.getRect(progress), position);
    expect(tester.getCenter(find.text('37%')), position.center);
    expect(tester.widget<AppCircularProgressIndicator>(ring).value, 0.37);
    expect(tester.getRect(information), before);

    expect(find.descendant(of: progress, matching: find.byType(IconButton)), findsNothing);
    await downloads.cancelAndWait();
    await _settle(tester);
    expect(tester.getRect(information), before);
  });

  testWidgets('360 download panel stays compact and protects active transfers', (tester) async {
    final gateway = _PendingHttp();
    final downloads = OpdsDownloads(httpClient: gateway, captureImport: _unusedSession);
    final operation = downloads.start(_catalog, _publication(), _epub);
    await _mount(tester, _panel(downloads), theme: AppTheme.eink, downloads: downloads);
    expect(find.byType(Badge), findsOneWidget);
    expect(find.text('Pride and Prejudice'), findsNothing);
    expect(tester.getSize(find.byType(OpdsDownloadsButton)).height, lessThan(80));
    downloads.dismiss(downloads.jobs.single.key);
    expect(downloads.jobs, hasLength(1));
    await tester.tap(find.byTooltip('Downloads'));
    await tester.pumpAndSettle();
    expect(find.text('Downloading…'), findsOneWidget);
    final ring = find.byType(AppCircularProgressIndicator);
    expect(find.text('0%'), findsOneWidget);
    gateway.reportProgress!(_epub.length! ~/ 2, null);
    await tester.pump();
    expect(find.text('50%'), findsOneWidget);
    expect(tester.widget<AppCircularProgressIndicator>(ring).value, 0.5);
    expect(tester.getCenter(find.text('50%')), tester.getCenter(ring));
    expect(find.byTooltip('Dismiss download'), findsNothing);
    expect(find.byTooltip('Cancel download'), findsNothing);
    downloads.reset();
    await operation;
    await tester.pumpAndSettle();
    expect(downloads.jobs, isEmpty);
    expect(find.textContaining('Downloads ·'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360 collapsed download panel announces errors and exposes retry and dismiss', (tester) async {
    final gateway = _PendingHttp();
    final downloads = OpdsDownloads(httpClient: gateway, captureImport: _unusedSession);
    final operation = downloads.start(_catalog, _publication(), _epub);
    final retried = <OpdsDownloadJob>[];

    await _mount(
      tester,
      _panel(downloads, onRetry: retried.add),
      theme: AppTheme.dark,
      downloads: downloads,
    );

    gateway.response.completeError(const OpdsException('The catalog could not send this book.'));
    await operation;
    await _settle(tester);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.text('The catalog could not send this book.'), findsNothing);
    await tester.tap(find.byTooltip('Downloads'));
    await tester.pumpAndSettle();
    expect(find.text('The catalog could not send this book.'), findsOneWidget);
    expect(find.byType(AppCircularProgressIndicator), findsNothing);
    await tester.tap(find.text('Retry'));
    expect(retried.single, same(downloads.jobs.single));
    await tester.tap(find.byTooltip('Dismiss download'));
    await tester.pumpAndSettle();
    expect(downloads.jobs, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final width in [360.0, 424.0, 1280.0]) {
    testWidgets('$width download panel keeps completed actions beside the book and protects commit', (tester) async {
      final finish = Completer<Book>();

      final downloads = OpdsDownloads(
        httpClient: _gateway,
        captureImport: () => BookImportSession(
          process: (Uint8List _, String _) async => const BookImportResult(
            bookId: 'imported',
            title: 'Book',
            author: 'Author',
            fileSize: 4,
            fileHash: 'hash',
            fileExtension: 'epub',
          ),
          deleteFile: (_) async {},
          isCurrent: () => true,
          commit: (_, _) => finish.future,
        ),
      );

      final operation = downloads.start(_catalog, _publication(), _epub);
      await _mount(tester, _panel(downloads), theme: AppTheme.light, width: width, downloads: downloads);
      expect(downloads.jobs.single.status, OpdsDownloadStatus.committing);
      await tester.tap(find.byTooltip('Downloads'));
      await tester.pumpAndSettle();
      expect(find.text('Adding to library…'), findsOneWidget);
      expect(find.byTooltip('Cancel download'), findsNothing);
      expect(find.byTooltip('Dismiss download'), findsNothing);
      downloads.dismiss(downloads.jobs.single.key);
      expect(downloads.jobs, hasLength(1));
      finish.complete(Book(id: 'imported', title: 'Book', author: 'Author', addedAt: DateTime(2026)));
      await operation;
      await _settle(tester);
      expect(find.text('Added to library'), findsOneWidget);
      expect(find.text('Open book'), findsOneWidget);

      expect(
        tester.getCenter(find.text('Open book')).dy,
        lessThan(tester.getBottomLeft(find.text('Added to library')).dy),
      );

      expect(
        tester.getCenter(find.text('Open book')).dy,
        greaterThan(tester.getTopLeft(find.text('Pride and Prejudice')).dy),
      );

      await tester.tap(find.byTooltip('Dismiss download'));
      await tester.pumpAndSettle();
      expect(downloads.jobs, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}
