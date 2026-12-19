import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/reader/reading_activity_tracker.dart';
import 'package:papyrus/reader/reader_session.dart';
import 'package:papyrus/reader/reader_book_adapter.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/providers/statistics_provider.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:papyrus_reader/src/engine/epub/epub_progress_index.dart';
import 'package:papyrus_reader/src/engine/epub/worker/epub_processor.dart';
import 'package:papyrus_reader/src/engine/epub/worker/epub_worker.dart';

import 'reading_activity_tracker_test.dart' show RecordingRepository;

void main() {
  test('page count edits only affect new text, including when switching to text-based pages', () async {
    final start = DateTime.utc(2026, 11, 2, 12);
    var now = start;
    final repository = RecordingRepository();
    final goal = ReadingGoal(
      id: 'goal',
      type: GoalType.pages,
      targetValue: 200,
      period: GoalPeriod.custom,
      startDate: start,
      createdAt: start,
      endDate: start.add(const Duration(days: 1)),
      timezone: 'UTC',
    );

    Future<void> read(int? count, double from, double to, double expected, double credit) async {
      final tracker = ReadingActivityTracker(
        repository: repository,
        book: Book(id: 'book', title: 'Book', author: '', addedAt: start, pageCount: count),
        shelfIds: [],
        deviceId: 'one',
        onError: (error) => fail('$error'),
        now: () => now,
      )..pages = EpubProgressIndex([1600], pageCount: count);

      tracker.onActivity(
        ReaderActivityEvent(
          ready: true,
          visible: true,
          cause: ReaderNavigationCause.viewport,
          locator: EpubReaderLocator(spineIndex: 0, localProgression: from, totalProgression: from),
          coverage: [ReaderContentCoverage(key: 'epub:0', start: from, end: to)],
        ),
      );
      now = now.add(const Duration(seconds: 10));
      await tracker.close();
      final ledger = repository.records.values;
      final progress = projectGoal(goal, ledger, now, collectContributions: true);
      expect(progress.pages, closeTo(expected, 1e-9));
      expect(progress.pagesFor(ledger.last), closeTo(credit, 1e-9));
      expect(projectGoal(goal.copyWith(type: GoalType.minutes), ledger, now).pages, closeTo(expected, 1e-9));
    }

    await read(100, 0, .1, 10, 10);
    await read(200, .1, .2, 30, 20);
    await read(100, .15, .25, 35, 5);
    await read(100, .5, 1, 85, 50);
    await read(null, .5, 1, 85, 0);
    await read(null, .25, .5, 85 + 400 / 1500, 400 / 1500);
    await read(200000, 0, 1, 85 + 400 / 1500, 0);
  });

  test('large page counts keep coverage within sync limits across a unit boundary', () async {
    var now = DateTime.utc(2026, 11, 2, 12);
    final repository = RecordingRepository();
    final tracker = ReadingActivityTracker(
      repository: repository,
      book: Book(id: 'book', title: 'Book', author: '', addedAt: now, pageCount: 200000),
      shelfIds: [],
      deviceId: 'one',
      onError: (error) => fail('$error'),
      now: () => now,
    )..pages = EpubProgressIndex([1000000], pageCount: 200000);

    tracker.onActivity(
      ReaderActivityEvent(
        ready: true,
        visible: true,
        cause: ReaderNavigationCause.viewport,
        locator: EpubReaderLocator(spineIndex: 0, localProgression: .499995, totalProgression: .499995),
        coverage: const [ReaderContentCoverage(key: 'epub:0', start: .499995, end: .500005)],
      ),
    );
    now = now.add(const Duration(seconds: 10));
    await tracker.close();
    final ranges = repository.records.values.single.coverage;
    expect(ranges.map((range) => range.key).toSet(), hasLength(2));
    expect(ranges.every((range) => range.pagesPerUnit <= 100000 && range.start >= 0 && range.end <= 1), isTrue);
    expect(ranges.fold(0.0, (sum, range) => sum + (range.end - range.start) * range.pagesPerUnit), closeTo(2, 1e-9));
  });

  for (final marked in [true, false]) {
    testWidgets('page positions and credit survive turns and reflow, publisher markers $marked', (tester) async {
      var now = DateTime.utc(2026, 11, 2, 12);
      final repository = RecordingRepository();
      final tracker = ReadingActivityTracker(
        repository: repository,
        book: Book(id: 'book', title: 'Book', author: '', addedAt: now, fileFormat: BookFormat.epub, pageCount: 4),
        shelfIds: [],
        deviceId: 'one',
        onError: (_) {},
        now: () => now,
        checkpointInterval: const Duration(days: 1),
      );
      final session = ReaderSession(book: tracker.book, tracker: tracker, saveBook: (_) => fail('Unexpected save'));
      final engine = EpubReaderEngine(workerFactory: () async => _InProcessWorker());
      addTearDown(engine.dispose);
      await engine.load(
        ReaderDocument(
          id: 'book',
          format: ReaderFormat.epub,
          loadBytes: () async => _book(marked),
          pagination: (pageCount: tracker.book.pageCount, onReady: session.setPageMap),
        ),
        preferences: const ReaderPreferences(columnMode: ReaderColumnMode.single, pageTurnAnimation: false),
      );
      await tester.pumpWidget(MaterialApp(home: Builder(builder: engine.buildViewport)));
      await tester.pumpAndSettle();

      final label = marked ? 'Page 1 of 2' : 'Page 1 of 4';
      expect(engine.snapshot.locationLabel, contains(label));
      final first = engine.snapshot.coverage.single;
      session.onActivity(_event(engine));
      now = now.add(const Duration(seconds: 10));
      await session.flush();
      final firstPages = repository.records.values.single.coverage.single;
      expect(firstPages.estimated, !marked);
      expect(firstPages.pagesPerUnit, marked ? 2 : 4);
      expect(firstPages.end * firstPages.pagesPerUnit, inExclusiveRange(0, 1));
      var turned = false;
      final turn = engine.goNext().then((_) => turned = true);

      for (var frame = 0; !turned && frame < 100; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      expect(turned, isTrue);
      await turn;
      await tester.pumpAndSettle();
      final second = engine.snapshot.coverage.single;
      expect(second.start, greaterThan(first.start));
      expect(engine.snapshot.locationLabel, contains(label));
      session.onActivity(_event(engine));
      now = now.add(const Duration(seconds: 10));
      await session.flush();
      final before = repository.records.values.last.coverage.single;
      expect(before.start, firstPages.end);
      expect(before.key, firstPages.key);

      await engine.updatePreferences(engine.preferences.copyWith(fontSize: 28));
      await tester.pumpAndSettle();
      expect(engine.snapshot.locationLabel, contains(label));
      session.onActivity(_event(engine));
      now = now.add(const Duration(seconds: 10));
      await tracker.close();
      final after = repository.records.values.last.coverage.single;
      expect(after.key, firstPages.key);
      final store = DataStore()..loadData();
      addTearDown(store.dispose);
      await store.commitTracking(activities: repository.records.values.toList());
      final statistics = StatisticsProvider(now: () => now)..attach(store);
      addTearDown(statistics.dispose);
      final end = after.end > before.end ? after.end : before.end;
      expect(
        statistics.readingTimeData.fold<double>(0, (sum, day) => sum + day.pages),
        closeTo(end * firstPages.pagesPerUnit, .000001),
      );
      expect(statistics.hasEstimatedPages, !marked);
      final saved = tracker.book.copyWith(
        currentPosition: engine.locator.totalProgression,
        customMetadata: {'reader_pages': repository.patches.last['reader_pages']},
      );
      expect(ReaderBookAdapter.displayPages(saved), (number: 1, count: marked ? 2 : 4, estimated: !marked));
    });
  }
}

ReaderActivityEvent _event(EpubReaderEngine engine) => ReaderActivityEvent(
  ready: engine.snapshot.contentReady,
  visible: true,
  cause: ReaderNavigationCause.viewport,
  coverage: engine.snapshot.coverage,
  locator: engine.locator,
);

Uint8List _book(bool marked) {
  final passage = List.filled(
    100,
    '<p>Reading across pages must preserve the amount of content actually viewed.</p>',
  ).join();
  String marker(int number) => marked ? '<span epub:type="pagebreak" title="$number"></span>' : '';

  final files = {
    'mimetype': 'application/epub+zip',
    'META-INF/container.xml':
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
    'content.opf':
        '<package version="2.0" unique-identifier="book-id" xmlns="http://www.idpf.org/2007/opf">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="book-id">book</dc:identifier>'
        '<dc:title>Book</dc:title><dc:language>en</dc:language></metadata><manifest>'
        '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
        '<item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>'
        '</manifest><spine toc="ncx"><itemref idref="chapter"/></spine></package>',
    'toc.ncx':
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
        '<head><meta name="dtb:uid" content="book"/></head><docTitle><text>Book</text></docTitle><navMap/></ncx>',
    'chapter.xhtml':
        '<html xmlns="http://www.w3.org/1999/xhtml"><body>'
        '${marker(1)}$passage${marker(2)}$passage'
        '</body></html>',
  };
  final archive = Archive();

  for (final entry in files.entries) {
    final bytes = utf8.encode(entry.value);
    archive.addFile(ArchiveFile(entry.key, bytes.length, bytes));
  }

  return Uint8List.fromList(ZipEncoder().encode(archive));
}

class _InProcessWorker implements EpubWorker {
  final _processor = EpubProcessor();

  @override
  Future<Map<String, Object?>> request(String command, Object? argument) async {
    final response = await processEpubMessage(_processor, {'id': 1, 'command': command, 'argument': argument});

    if (response['error'] != null) {
      throw StateError('${response['error']}: ${response['message']}');
    }

    return Map<String, Object?>.from(response['result'] as Map);
  }

  @override
  void dispose() {}
}
