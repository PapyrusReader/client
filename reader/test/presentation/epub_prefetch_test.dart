import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:papyrus_reader/src/engine/epub/worker/epub_worker.dart';

import '../support/in_process_epub_worker.dart';
import '../support/synthetic_epub.dart';

void main() {
  Future<void> swipe(WidgetTester tester, int direction) async {
    final gesture = await tester.startGesture(
      Offset(direction > 0 ? 350 : 40, 350),
    );

    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(Offset(-30.0 * direction, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }

    await gesture.up();
    await tester.pump();
  }

  for (final boundary in [false, true]) {
    testWidgets('first swipe before read-ahead, chapter boundary $boundary', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final engine = testEpubEngine();

      await engine.load(
        ReaderDocument(
          id: 'early-swipe',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(
            longChapter: !boundary,
            firstChapterBody: boundary ? '<p>Cover.</p>' : null,
          ),
        ),
        preferences: const ReaderPreferences(),
      );

      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: engine.buildViewport)),
      );

      for (var i = 0; i < 100 && !engine.snapshot.contentReady; i++) {
        await tester.pump(const Duration(milliseconds: 1));
      }

      expect(engine.snapshot.contentReady, isTrue);
      await swipe(tester, 1);
      await tester.pumpAndSettle();
      expect(engine.locator.spineIndex, boundary ? 1 : 0);
      expect(
        engine.snapshot.locationLabel,
        contains(boundary ? 'Page 1 of' : 'Page 2 of'),
      );
    });
  }

  testWidgets(
    'a second swipe during settlement continues through two short chapters',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final engine = testEpubEngine();

      await engine.load(
        ReaderDocument(
          id: 'successive-swipes',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(
            firstChapterBody: '<p>Cover.</p>',
            secondChapterBody: '<p>Title.</p>',
          ),
        ),
        preferences: const ReaderPreferences(),
      );

      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: engine.buildViewport)),
      );
      await tester.pumpAndSettle();
      final chapters = <int>[];

      engine.addListener(() {
        expect(engine.snapshot.contentReady, isTrue);
        if (chapters.lastOrNull != engine.locator.spineIndex) {
          chapters.add(engine.locator.spineIndex);
        }
      });

      await swipe(tester, 1);
      await tester.pump(const Duration(milliseconds: 48));
      await swipe(tester, 1);
      await tester.pumpAndSettle();
      expect(chapters, [1, 2]);
      expect(engine.locator.spineIndex, 2);
    },
  );

  testWidgets('a chapter arriving under a held finger follows the live drag', (
    tester,
  ) async {
    final worker = _GatedNeighbor(1);
    final engine = EpubReaderEngine(workerFactory: () async => worker);
    addTearDown(engine.dispose);

    await engine.load(
      ReaderDocument(
        id: 'held-swipe',
        format: ReaderFormat.epub,
        loadBytes: () async => syntheticEpub(firstChapterBody: '<p>Cover.</p>'),
      ),
      preferences: const ReaderPreferences(),
    );

    await tester.pumpWidget(
      MaterialApp(home: Builder(builder: engine.buildViewport)),
    );
    await tester.pumpAndSettle();
    final cover = find.byKey(const ValueKey(('epub-spread', 0, 0)));
    final bounds = tester.getRect(cover);
    final gesture = await tester.startGesture(bounds.center);
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump();
    expect(tester.getRect(cover), bounds);
    await gesture.moveBy(const Offset(-60, 0));
    worker.gate.complete();
    await tester.pumpAndSettle();
    expect(tester.getRect(cover).left, closeTo(bounds.left - 100, .01));
    expect(engine.locator.spineIndex, 0);
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(cover), bounds);
    expect(engine.locator.spineIndex, 0);
  });

  for (final reverse in [false, true]) {
    testWidgets(
      'delayed chapter keeps its source readable, reversed $reverse',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final worker = _GatedNeighbor(1);
        final engine = EpubReaderEngine(workerFactory: () async => worker);
        addTearDown(engine.dispose);

        await engine.load(
          ReaderDocument(
            id: 'slow-swipe',
            format: ReaderFormat.epub,
            loadBytes: () async =>
                syntheticEpub(firstChapterBody: '<p>Cover.</p>'),
          ),
          preferences: const ReaderPreferences(),
        );

        await tester.pumpWidget(
          MaterialApp(home: Builder(builder: engine.buildViewport)),
        );
        await tester.pumpAndSettle();
        final cover = find.byKey(const ValueKey(('epub-spread', 0, 0)));
        final bounds = tester.getRect(cover);
        await swipe(tester, 1);
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.getRect(cover), bounds);
        expect(engine.locator.spineIndex, 0);

        if (reverse) await swipe(tester, -1);
        worker.gate.complete();
        await tester.pumpAndSettle();
        expect(engine.locator.spineIndex, reverse ? 0 : 1);
        expect(worker.reads[1], 1);
      },
    );
  }

  testWidgets('a blank opening chapter can turn to the next chapter', (
    tester,
  ) async {
    final engine = testEpubEngine();
    await engine.load(
      ReaderDocument(
        id: 'blank-cover',
        format: ReaderFormat.epub,
        loadBytes: () async => syntheticEpub(firstChapterBody: ''),
      ),
      preferences: const ReaderPreferences(pageTurnAnimation: false),
    );
    await tester.pumpWidget(
      MaterialApp(home: Builder(builder: engine.buildViewport)),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(engine.snapshot.contentReady, isTrue);
    expect(engine.snapshot.coverage, isEmpty);
    await pumpReaderCommand(tester, engine.goNext());
    expect(engine.locator.spineIndex, 1);
    expect(engine.snapshot.coverage, isNotEmpty);
  });

  testWidgets(
    'a queued turn beyond the final chapter still records completion',
    (tester) async {
      final worker = _GatedNeighbor(2);
      final engine = EpubReaderEngine(workerFactory: () async => worker);
      addTearDown(engine.dispose);
      await engine.load(
        ReaderDocument(
          id: 'queued-final-turn',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(),
        ),
        initialLocator: EpubReaderLocator(
          spineIndex: 1,
          localProgression: 0,
          totalProgression: .5,
        ),
        preferences: const ReaderPreferences(pageTurnAnimation: false),
      );
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: engine.buildViewport)),
      );
      await tester.pumpAndSettle();
      final turn = engine.goNext();
      final boundary = expectLater(
        engine.goNext(),
        throwsA(
          isA<ReaderException>().having(
            (error) => error.code,
            'code',
            ReaderErrorCode.navigationBoundary,
          ),
        ),
      );
      worker.gate.complete();
      await pumpReaderCommand(tester, turn);
      await boundary;
      expect(engine.locator.spineIndex, 2);
      expect(engine.snapshot.atEnd, isTrue);
      expect(engine.locator.totalProgression, 1);
    },
  );

  testWidgets(
    'a small font can fit the last two book pages on the final screen',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        ReaderDocument(
          id: 'final-screen',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(
            firstChapterBody: '<p>${'word ' * 294}</p>',
            secondChapterBody: '<p>Before</p>',
          ),
          pagination: (pageCount: null, onReady: (_) {}),
        ),
        initialLocator: EpubReaderLocator(
          spineIndex: 1,
          localProgression: 0,
          totalProgression: 0,
        ),
        preferences: const ReaderPreferences(
          fontSize: 8,
          pageTurnAnimation: false,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: engine.buildViewport)),
      );
      await tester.pumpAndSettle();
      expect(engine.snapshot.locationLabel, endsWith('Page 1 of 2'));

      await pumpReaderCommand(tester, engine.goNext());
      expect(engine.snapshot.atEnd, isTrue);
      expect(engine.locator.textOffset, 0);
      expect(engine.locator.totalProgression, 1);
      expect(engine.snapshot.locationLabel, endsWith('Page 2 of 2'));

      await pumpReaderCommand(tester, engine.goPrevious());
      expect(engine.snapshot.atEnd, isFalse);
      expect(engine.snapshot.locationLabel, endsWith('Page 1 of 2'));
    },
  );

  testWidgets(
    'prefetch reports completion when the entire book fits on one page',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        ReaderDocument(
          id: 'one-page',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(
            singleSpine: true,
            firstChapterBody: '<p>A complete short book.</p>',
          ),
        ),
        preferences: const ReaderPreferences(pageTurnAnimation: false),
      );
      final coverage = <ReaderContentCoverage>[];
      engine.addListener(() => coverage.addAll(engine.snapshot.coverage));
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: engine.buildViewport)),
      );
      await tester.pumpAndSettle();
      expect(engine.snapshot.contentReady, isTrue);
      expect(engine.snapshot.atEnd, isTrue);
      expect(engine.locator.totalProgression, 1);
      expect(engine.snapshot.coverage.single.end, 1);
      expect(engine.locator.textOffset, 0);
      expect(
        coverage.map((extent) => extent.end).toSet().length,
        greaterThan(1),
      );
      expect(coverage.map((extent) => extent.key).toSet(), hasLength(1));
    },
  );

  testWidgets(
    'an immediate turn can use a page prepared before the viewport grows',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        ReaderDocument(
          id: 'early-turn',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(longChapter: true),
        ),
        preferences: const ReaderPreferences(pageTurnAnimation: false),
      );
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: engine.buildViewport)),
      );
      for (
        var frame = 0;
        frame < 100 && !engine.snapshot.contentReady;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 1));
      }
      expect(engine.snapshot.contentReady, isTrue);
      final before = engine.locator.textOffset!;
      await pumpReaderCommand(tester, engine.goNext());
      expect(engine.snapshot.locationLabel, contains('Page 2 of'));
      expect(engine.locator.textOffset, greaterThan(before));
    },
  );

  for (final direction in [-1, 1]) {
    testWidgets(
      'a prepared chapter is mounted on the first frame at edge $direction',
      (tester) async {
        final engine = testEpubEngine();
        await engine.load(
          ReaderDocument(
            id: 'prepared-edge',
            format: ReaderFormat.epub,
            loadBytes: () async => syntheticEpub(
              firstChapterBody: '<p>Start.</p>',
              secondChapterBody: '<img src="../images/pixel.png"/>' * 3,
            ),
          ),
          initialLocator: EpubReaderLocator(
            spineIndex: 1,
            localProgression: .5,
            totalProgression: .5,
          ),
          preferences: const ReaderPreferences(pageTurnAnimation: false),
        );
        await tester.pumpWidget(
          MaterialApp(home: Builder(builder: engine.buildViewport)),
        );
        await tester.pumpAndSettle();
        expect(engine.snapshot.locationLabel, contains('Page 2 of 3'));
        final neighbor = find.byKey(
          ValueKey(('epub-spread', 1 + direction, 0)),
        );
        expect(neighbor, findsNothing);

        final turn = engine.turnPage(direction);
        await tester.pump();
        await turn;
        expect(engine.locator.spineIndex, 1);
        expect(neighbor, findsOneWidget);
        final prepared = tester.element(neighbor);
        final crossing = engine.turnPage(direction);
        await tester.pump();
        await crossing;
        expect(engine.locator.spineIndex, 1 + direction);
        expect(tester.element(neighbor), same(prepared));
        await tester.pumpAndSettle();
      },
    );
  }

  for (final blocked in [0, 2]) {
    testWidgets(
      'a slow neighbor $blocked does not block preloading the other direction',
      (tester) async {
        final worker = _GatedNeighbor(blocked);
        final engine = EpubReaderEngine(workerFactory: () async => worker);
        addTearDown(engine.dispose);
        await engine.load(
          ReaderDocument(
            id: 'neighbors',
            format: ReaderFormat.epub,
            loadBytes: () async => syntheticEpub(),
          ),
          initialLocator: EpubReaderLocator(
            spineIndex: 1,
            localProgression: 0,
            totalProgression: .5,
          ),
          preferences: const ReaderPreferences(pageTurnAnimation: false),
        );
        await tester.pumpWidget(
          MaterialApp(home: Builder(builder: engine.buildViewport)),
        );
        await tester.pumpAndSettle();
        expect(worker.reads[0], 1);
        expect(worker.reads[2], 1);
        expect(engine.locator.spineIndex, 1);
        final destination = blocked == 0 ? 2 : 0;
        await pumpReaderCommand(
          tester,
          blocked == 0 ? engine.goNext() : engine.goPrevious(),
        );
        expect(engine.locator.spineIndex, destination);
        expect(
          worker.reads[destination],
          1,
          reason: 'Use the already prepared neighbor',
        );
        worker.gate.complete();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'keeps five forward turns ready and retains pages for reversing direction',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        ReaderDocument(
          id: 'buffered',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(
            singleSpine: true,
            firstChapterBody: List.filled(
              1000,
              '<p>A long uninterrupted book keeps nearby pages ready.</p>',
            ).join(),
          ),
        ),
        preferences: const ReaderPreferences(pageTurnAnimation: false),
      );
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: engine.buildViewport)),
      );
      await tester.pumpAndSettle();
      final start = engine.locator.textOffset;
      for (var page = 1; page <= 5; page++) {
        final turn = engine.goNext();
        await tester.pump();
        expect(engine.snapshot.locationLabel, contains('Page ${page + 1} of'));
        await turn;
      }
      for (var page = 4; page >= 0; page--) {
        final turn = engine.goPrevious();
        await tester.pump();
        expect(engine.snapshot.locationLabel, contains('Page ${page + 1} of'));
        await turn;
      }
      expect(engine.locator.textOffset, start);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}

final class _GatedNeighbor implements EpubWorker {
  _GatedNeighbor(this.blocked);
  final int blocked;
  final delegate = InProcessEpubWorker();
  final gate = Completer<void>();
  final reads = <int, int>{};

  @override
  Future<Map<String, Object?>> request(String command, Object? argument) async {
    if (command == 'chapter') {
      final index = argument as int;
      reads.update(index, (count) => count + 1, ifAbsent: () => 1);
      if (index == blocked) await gate.future;
    }
    return delegate.request(command, argument);
  }

  @override
  void dispose() => delegate.dispose();
}
