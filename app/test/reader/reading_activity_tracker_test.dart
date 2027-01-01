import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/repositories/tracking_repository.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/providers/statistics_provider.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/models/goal_period_record.dart';
import 'package:papyrus/reader/reading_activity_tracker.dart';
import 'package:papyrus/reader/reader_session.dart';
import 'package:papyrus_reader/papyrus_reader.dart';

class RecordingRepository implements TrackingRepository {
  @override
  bool isCurrent = true;

  int failures = 0;
  final records = <String, ReadingActivity>{};
  final attemptedIds = <List<String>>[];
  final patches = <Map<String, dynamic>>[];

  @override
  Future<void> commitTracking({
    List<ReadingGoal> goals = const [],
    List<ReadingActivity> activities = const [],
    List<GoalPeriodRecord> periods = const [],
    DateTime? statisticsResetAt,
    String? deleteGoalId,
    String? deleteArchivedPeriodId,
    Book? book,
    Book? previousBook,
    ReadingActivity? readerCompletion,
    String? readerBookId,
    String? readerSessionId,
    bool finishReaderInterval = false,
    Map<String, dynamic>? readerPatch,
  }) async {
    attemptedIds.add(activities.map((activity) => activity.id).toList());

    if (failures > 0) {
      failures--;
      throw StateError('Disk unavailable');
    }

    for (final activity in [...activities, ?readerCompletion]) {
      records[activity.id] = activity;
    }

    if (readerPatch != null) {
      patches.add(readerPatch);
    }
  }
}

void main() {
  final start = DateTime.utc(2026, 10, 6, 12);

  const pages = [
    ReaderContentCoverage(key: 'pdf:0', start: 0, end: 1, pdfPageIndex: 0),
    ReaderContentCoverage(key: 'pdf:1', start: 0, end: 1, pdfPageIndex: 1),
  ];

  ReaderActivityEvent event({bool ready = true, bool visible = true, List<ReaderContentCoverage> coverage = pages}) =>
      ReaderActivityEvent(ready: ready, visible: visible, cause: ReaderNavigationCause.viewport, coverage: coverage);

  testWidgets('rapid turns save one batch with the latest locator and keep page exposure boundaries', (tester) async {
    var now = start;
    final repository = RecordingRepository();
    final book = Book(id: 'book', title: 'Book', author: '', addedAt: start);

    final tracker = ReadingActivityTracker(
      repository: repository,
      book: book,
      shelfIds: [],
      deviceId: 'one',
      now: () => now,
      onError: (error) => fail('$error'),
    );

    final session = ReaderSession(book: book, tracker: tracker, saveBook: (_) => fail('Unexpected fallback'));

    for (var index = 0; index < 5; index++) {
      final locator = EpubReaderLocator(
        spineIndex: 0,
        textOffset: index * 100,
        localProgression: index / 10,
        totalProgression: index / 10,
      );

      session.updateLocator(locator);

      session.onActivity(
        ReaderActivityEvent(
          ready: true,
          visible: true,
          locator: locator,
          cause: ReaderNavigationCause.turn,
          coverage: [ReaderContentCoverage(key: 'epub:0:$index', start: 0, end: 1)],
        ),
      );

      now = now.add(index == 0 ? const Duration(seconds: 12) : const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
    }

    expect(repository.attemptedIds, isEmpty);
    await tester.pump(session.debounceDuration);
    expect(repository.attemptedIds, hasLength(1));
    expect(repository.records, hasLength(4));
    expect(repository.records.values.expand((row) => row.coverage).single.key, 'book:epub:0:0');
    expect(repository.patches.single['current_position'], .4);
    session.setForeground(false);
    await tester.pump();
    expect(repository.records, hasLength(5));
    session.dispose();
    await tester.pump();
  });

  test('annotation inspection records activity without overwriting the resume location', () async {
    var now = start;
    final repository = RecordingRepository();
    final book = Book(id: 'book', title: 'Book', author: '', addedAt: start, currentPosition: .8);
    final tracker = ReadingActivityTracker(
      repository: repository,
      book: book,
      shelfIds: [],
      deviceId: 'one',
      onError: (_) {},
      now: () => now,
      checkpointInterval: const Duration(days: 1),
    );
    final session = ReaderSession(
      book: book,
      tracker: tracker,
      preserveLocation: true,
      saveBook: (_) => fail('Tracking must own persistence'),
    );
    final target = PdfReaderLocator(pageIndex: 1, pageOffset: 0, totalProgression: .1);
    session.updateLocator(target);
    session.onActivity(
      ReaderActivityEvent(
        ready: true,
        visible: true,
        cause: ReaderNavigationCause.restore,
        atEnd: true,
        locator: target,
        coverage: pages,
      ),
    );
    now = now.add(const Duration(seconds: 20));
    await session.flush();
    expect(repository.records, isNotEmpty);
    expect(repository.patches, isEmpty);
    expect(repository.records.values.any((item) => item.kind == 'completion'), isFalse);
    final continued = PdfReaderLocator(pageIndex: 2, pageOffset: 0, totalProgression: .2);
    session.confirmNavigation();
    session.updateLocator(continued);
    session.onActivity(
      ReaderActivityEvent(
        ready: true,
        visible: true,
        cause: ReaderNavigationCause.turn,
        locator: continued,
        coverage: pages,
      ),
    );
    await session.flush();
    expect(repository.patches.last['reader_locator'], continued.toJson());
    session.beginLocationVisit();
    session.updateLocator(target);
    session.onActivity(
      ReaderActivityEvent(
        ready: true,
        visible: true,
        cause: ReaderNavigationCause.jump,
        locator: target,
        coverage: pages,
      ),
    );
    now = now.add(const Duration(seconds: 20));
    await tracker.close();
    session.dispose();
    expect(repository.patches.every((patch) => patch['current_position'] == .2), isTrue);
  });

  test('final-page resume waits for foreground and commits once on immediate close', () async {
    final repository = RecordingRepository()..failures = 1;
    final book = Book(id: 'last', title: 'Last page', author: '', addedAt: start);
    final tracker = ReadingActivityTracker(
      repository: repository,
      book: book,
      shelfIds: [],
      deviceId: 'one',
      now: () => start,
      onError: (_) {},
    );
    final session = ReaderSession(book: book, tracker: tracker, saveBook: (_) => fail('Unexpected fallback'));
    final last = ReaderActivityEvent(
      ready: true,
      visible: true,
      atEnd: true,
      cause: ReaderNavigationCause.restore,
      locator: PdfReaderLocator(pageIndex: 0, pageOffset: 0, totalProgression: 0),
    );
    session.setForeground(false);
    session.onActivity(last);
    await session.flush();
    expect(repository.records, isEmpty);
    session.setForeground(true);
    session.onActivity(last);
    await tracker.close();
    expect(repository.records.values.single.kind, 'completion');
    expect(repository.records.values.single.source, 'reader');
    expect(repository.patches.last['current_position'], 0);
    session.dispose();
  });

  test('ready foreground time includes no inactivity timeout; panels and lifecycle pause', () async {
    var now = start;
    final repository = RecordingRepository();

    final tracker = ReadingActivityTracker(
      repository: repository,
      book: Book(id: 'book', title: 'Book', author: '', addedAt: start),
      shelfIds: ['shelf'],
      deviceId: 'one',
      onError: (_) {},
      now: () => now,
      checkpointInterval: const Duration(days: 1),
    );

    tracker.onActivity(event(ready: false));
    now = now.add(const Duration(minutes: 2));
    await tracker.flush();
    expect(repository.records, isEmpty);
    tracker.onActivity(event());
    now = now.add(const Duration(minutes: 20));
    tracker.setForeground(false);
    await tracker.flush();
    expect(repository.records.values.single.seconds, 1200);
    expect(repository.records.values.single.coverage.length, 2);
    tracker.updateScope(['new shelf']);
    now = now.add(const Duration(minutes: 4));
    tracker.setForeground(true);
    now = now.add(const Duration(seconds: 4));
    tracker.onActivity(event(visible: false));
    now = now.add(const Duration(minutes: 3));
    await tracker.close();
    expect(repository.records.values.fold<int>(0, (total, activity) => total + activity.seconds), 1204);
    expect(repository.records.values.last.coverage, isEmpty);
    expect(repository.records.values.first.shelfIds, ['shelf']);
    expect(repository.records.values.last.shelfIds, ['new shelf']);
  });

  test('jumps only credit actual exposed pages after ten seconds', () async {
    var now = start;
    final repository = RecordingRepository();

    final tracker = ReadingActivityTracker(
      repository: repository,
      book: Book(id: 'book', title: 'Book', author: '', addedAt: start),
      shelfIds: [],
      deviceId: 'one',
      onError: (_) {},
      now: () => now,
      checkpointInterval: const Duration(days: 1),
    );

    tracker.onActivity(event());
    now = now.add(const Duration(seconds: 9));
    await tracker.flush();
    expect(repository.records.values.single.coverage, isEmpty);

    tracker.onActivity(
      event(coverage: const [ReaderContentCoverage(key: 'pdf:99', start: 0, end: 1, pdfPageIndex: 99)]),
    );

    now = now.add(const Duration(seconds: 10));
    await tracker.close();

    expect(repository.records.values.expand((activity) => activity.coverage).map((item) => item.key).toSet(), {
      'book:pdf:99',
    });
  });

  test('scrolling within a rendered page retains its exposure timer', () async {
    var now = start;
    final repository = RecordingRepository();
    final tracker = ReadingActivityTracker(
      repository: repository,
      book: Book(id: 'book', title: 'Book', author: '', addedAt: start),
      shelfIds: [],
      deviceId: 'one',
      onError: (_) {},
      now: () => now,
      checkpointInterval: const Duration(days: 1),
    );

    tracker.onActivity(
      event(
        coverage: const [
          ReaderContentCoverage(key: 'epub:0:100:1000', start: .1, end: .2),
        ],
      ),
    );
    now = now.add(const Duration(seconds: 6));
    tracker.onActivity(
      event(
        coverage: const [
          ReaderContentCoverage(key: 'epub:0:100:1000', start: .15, end: .3),
        ],
      ),
    );
    now = now.add(const Duration(seconds: 4));
    await tracker.close();
    expect(repository.records.values.first.coverage, isEmpty);
    expect(repository.records.values.last.coverage.single.pagesPerUnit, 1);
  });

  test('write retries reuse UUIDs and captured profiles cannot write into another library', () async {
    var now = start;
    final repository = RecordingRepository()..failures = 1;
    final errors = <Object>[];

    final tracker = ReadingActivityTracker(
      repository: repository,
      book: Book(id: 'book', title: 'Book', author: '', addedAt: start),
      shelfIds: [],
      deviceId: 'one',
      onError: errors.add,
      now: () => now,
      checkpointInterval: const Duration(days: 1),
    );

    tracker.onActivity(event());
    now = now.add(const Duration(seconds: 10));
    await tracker.flush();
    expect(errors.length, 1);
    await tracker.flush();
    expect(repository.attemptedIds.first, repository.attemptedIds.last);
    expect(repository.records.length, 1);
    repository.isCurrent = false;
    now = now.add(const Duration(seconds: 20));
    await tracker.close();
    expect(repository.records.length, 1);
  });

  test('chapter coverage preserves calibrated ranges and resets exposure on a turn', () async {
    for (final pageCount in [null, 200]) {
      var now = start;
      final repository = RecordingRepository();
      final tracker = ReadingActivityTracker(
        repository: repository,
        book: Book(id: 'book', title: 'Book', author: '', addedAt: start, pageCount: pageCount),
        shelfIds: [],
        deviceId: 'one',
        onError: (_) {},
        now: () => now,
        checkpointInterval: const Duration(days: 1),
      );

      for (final (from, to, seconds) in [(0.0, .1, 10), (.1, .2, 9), (.2, .3, 10)]) {
        tracker.onActivity(
          event(
            coverage: [
              ReaderContentCoverage(key: 'epub:0:1000', start: from, end: to, chapterCount: 10),
            ],
          ),
        );
        now = now.add(Duration(seconds: seconds));
      }

      await tracker.close();
      final coverage = repository.records.values.expand((activity) => activity.coverage).toList();

      if (pageCount == null) {
        expect(coverage, isEmpty);
      } else {
        expect(coverage.map((extent) => (extent.start, extent.end)), [(0.0, .1), (.2, .3)]);
        expect(coverage.every((extent) => extent.estimated && extent.pagesPerUnit == 20), isTrue);
      }
    }
  });

  test('EPUB rendered pages count without metadata and checkpoints do not duplicate them', () async {
    for (final count in [null, 200]) {
      var now = start;
      final repository = RecordingRepository();

      final tracker = ReadingActivityTracker(
        repository: repository,
        book: Book(id: 'book', title: 'Book', author: '', addedAt: start, pageCount: count),
        shelfIds: [],
        deviceId: 'one',
        onError: (_) {},
        now: () => now,
        checkpointInterval: const Duration(days: 1),
      );

      tracker.onActivity(
        event(
          coverage: const [
            ReaderContentCoverage(key: 'epub:0:100:1000', start: .1, end: .3),
            ReaderContentCoverage(key: 'epub:0:300:1000', start: .3, end: .5),
          ],
        ),
      );

      now = now.add(const Duration(seconds: 10));
      await tracker.flush();
      now = now.add(const Duration(seconds: 10));
      await tracker.close();
      expect(repository.records.values.first.coverage.length, 2);
      expect(repository.records.values.every((activity) => !activity.isEstimated), isTrue);
      final store = DataStore()..loadData();
      addTearDown(store.dispose);
      await store.commitTracking(activities: repository.records.values.toList());
      final statistics = StatisticsProvider(now: () => now)..attach(store);
      addTearDown(statistics.dispose);
      expect(statistics.totalReadingSeconds, 20);
      expect(statistics.pagesRead, 2);
      expect(statistics.hasEstimatedPages, isFalse);
      expect(statistics.readingTimeData.fold<double>(0, (sum, day) => sum + day.pages), 2);
    }
  });
}
