import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:papyrus_reader/src/engine/epub/epub_rich_layout.dart';

import '../support/in_process_epub_worker.dart';
import '../support/synthetic_epub.dart';

final _pager = find.byKey(const ValueKey('epub-pager'));

Finder _spread(EpubReaderEngine engine) => find.byKey(
  ValueKey((
    'epub-spread',
    engine.locator.spineIndex,
    engine.locator.textOffset!,
  )),
);

double _displacement(WidgetTester tester, EpubReaderEngine engine) =>
    tester.getTopLeft(_pager).dx - tester.getTopLeft(_spread(engine)).dx;

void main() {
  Future<EpubReaderEngine> openPhoneReader(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final engine = testEpubEngine();

    await engine.load(
      ReaderDocument(
        id: 'phone-swipes',
        format: ReaderFormat.epub,
        loadBytes: () async => syntheticEpub(longChapter: true),
      ),
      preferences: const ReaderPreferences(),
    );

    await tester.pumpWidget(
      MaterialApp(home: Builder(builder: engine.buildViewport)),
    );
    await tester.pumpAndSettle();
    return engine;
  }

  testWidgets(
    'a phone drag follows early horizontal motion and ignores vertical drift',
    (tester) async {
      final engine = await openPhoneReader(tester);
      final initial = engine.locator;
      final start = tester.getCenter(_pager);
      final drag = await tester.startGesture(start);
      await drag.moveBy(const Offset(-6, 1));
      await tester.pump();
      expect(_displacement(tester, engine), closeTo(6, .01));
      await drag.up();
      await tester.pumpAndSettle();
      expect(engine.locator, initial);

      final vertical = await tester.startGesture(start);
      await vertical.moveBy(const Offset(-44, 120));
      await tester.pump();
      expect(_displacement(tester, engine), 0);
      await vertical.up();
      await tester.pumpAndSettle();
      expect(engine.locator, initial);
    },
  );

  testWidgets(
    'short phone swipes survive sparse sampling and lift-off jitter in both directions',
    (tester) async {
      final engine = await openPhoneReader(tester);

      for (final direction in [1, -1]) {
        for (final samples in [
          [(60, 42.0)],
          [(12, 8.0), (28, 23.0), (48, 44.0), (56, 43.0)],
          [(36, 20.0), (90, 51.0), (156, 80.0), (180, 81.0)],
        ]) {
          final before = engine.locator.textOffset!;
          final start = tester.getCenter(_pager);
          final gesture = await tester.startGesture(start);

          for (final (millis, distance) in samples) {
            await gesture.moveTo(
              start + Offset(-distance * direction, 3),
              timeStamp: Duration(milliseconds: millis),
            );

            await tester.pump(const Duration(milliseconds: 16));
          }

          await gesture.up(
            timeStamp: Duration(milliseconds: samples.last.$1 + 8),
          );
          await tester.pumpAndSettle();
          expect(
            (engine.locator.textOffset! - before).sign,
            direction,
            reason: '$samples',
          );
        }
      }

      expect(engine.locator.textOffset, 0);
    },
  );

  testWidgets(
    'a second swipe carries motion past the settling page without queuing a replay',
    (tester) async {
      final engine = await openPhoneReader(tester);
      final start = tester.getCenter(_pager);
      final first = await tester.startGesture(start);
      await first.moveBy(const Offset(-100, 0));
      await first.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final remaining =
          tester.getSize(_pager).width - _displacement(tester, engine);
      expect(remaining, inExclusiveRange(0, 100));

      final next = await tester.startGesture(start);
      await next.moveBy(const Offset(-100, 0));
      await tester.pump();
      expect(engine.snapshot.locationLabel, contains('Page 2 of'));
      expect(_displacement(tester, engine), closeTo(100 - remaining, .01));
      await next.up();
      await tester.pumpAndSettle();
      expect(engine.snapshot.locationLabel, contains('Page 3 of'));
      expect(_displacement(tester, engine), 0);
    },
  );

  testWidgets(
    'small EPUB wheel turns cross chapters instantly with animations enabled',
    (tester) async {
      final engine = testEpubEngine();
      addTearDown(engine.dispose);
      await engine.load(
        ReaderDocument(
          id: 'wheel-chapters',
          format: ReaderFormat.epub,
          loadBytes: () async =>
              syntheticEpub(firstChapterBody: '<p>First page.</p>'),
        ),
        preferences: const ReaderPreferences(),
      );
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: engine.buildViewport)),
      );
      await tester.pumpAndSettle();
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(400, 300),
          scrollDelta: Offset(0, -1),
        ),
      );
      await tester.pumpAndSettle();
      expect(engine.locator.spineIndex, 0);
      expect(tester.takeException(), isNull);
      for (final direction in [1, -1]) {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: const Offset(400, 300),
            scrollDelta: Offset(0, direction.toDouble()),
          ),
        );
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            _displacement(tester, engine),
            0,
            reason: 'Wheel turns must never animate',
          );
        }
        expect(engine.locator.spineIndex, direction > 0 ? 1 : 0);
        expect(engine.preferences.pageTurnAnimation, isTrue);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('clipped EPUB text cannot block a reverse drag in the margin', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final engine = testEpubEngine();
    await engine.load(
      ReaderDocument(
        id: 'clipped-margin',
        format: ReaderFormat.epub,
        loadBytes: () async => syntheticEpub(longChapter: true),
      ),
      preferences: const ReaderPreferences(),
    );
    await tester.pumpWidget(
      MaterialApp(home: Builder(builder: engine.buildViewport)),
    );
    await tester.pumpAndSettle();
    final viewport = _pager;
    final bounds = tester.getRect(viewport);
    await pumpReaderCommand(tester, engine.goNext());
    await tester.pump();
    final margin = Rect.fromLTRB(0, 0, bounds.left, 800);
    final clippedText = tester
        .stateList<EpubSelectionFragmentState>(
          find.byType(EpubSelectionFragment),
        )
        .expand(
          (fragment) => fragment.rectangles(
            0,
            fragment.widget.fragment.end - fragment.widget.fragment.start,
          ),
        )
        .map((rectangle) => rectangle.intersect(margin))
        .where((rectangle) => !rectangle.isEmpty);
    expect(
      clippedText,
      isNotEmpty,
      reason: 'The previous page extends behind the clipped left margin',
    );
    final gesture = await tester.startGesture(
      clippedText.first.center,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    final before = _displacement(tester, engine);
    await gesture.moveBy(const Offset(150, 0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(_displacement(tester, engine), closeTo(before - 150, 1));
    await gesture.moveBy(const Offset(450, 0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(engine.locator.textOffset, 0);
    expect(tester.takeException(), isNull);
  });

  for (final animation in [true, false]) {
    testWidgets(
      'EPUB mouse turns start in outer window margins, animation $animation',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1440, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final engine = testEpubEngine();
        addTearDown(engine.dispose);
        await engine.load(
          ReaderDocument(
            id: 'outer-margins',
            format: ReaderFormat.epub,
            loadBytes: () async =>
                syntheticEpub(firstChapterBody: '<p>First page.</p>'),
          ),
          preferences: ReaderPreferences(pageTurnAnimation: animation),
        );
        await tester.pumpWidget(
          MaterialApp(home: Builder(builder: engine.buildViewport)),
        );
        await tester.pumpAndSettle();
        final bounds = tester.getRect(_pager);
        expect(bounds.width, 800);
        for (final direction in [1, -1]) {
          final before = engine.locator;
          final start = Offset(direction > 0 ? 1360 : 80, 450);
          expect(bounds.contains(start), isFalse);
          final gesture = await tester.startGesture(
            start,
            kind: PointerDeviceKind.mouse,
          );
          await gesture.moveBy(Offset(-30.0 * direction, 0));
          await tester.pump();
          final position = _displacement(tester, engine);
          await gesture.moveBy(Offset(-120.0 * direction, 0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            _displacement(tester, engine),
            closeTo(position + (animation ? 120 * direction : 0), 1),
          );
          expect(tester.getRect(_pager), bounds);
          await gesture.moveBy(Offset(-450.0 * direction, 0));
          await gesture.up();
          await tester.pumpAndSettle();
          expect(engine.locator.spineIndex, before.spineIndex + direction);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    for (final facing in [false, true]) {
      testWidgets(
        'chapter edges follow $kind in both directions, facing $facing',
        (tester) async {
          await tester.binding.setSurfaceSize(Size(facing ? 1000 : 600, 600));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final engine = testEpubEngine();
          addTearDown(engine.dispose);
          await engine.load(
            ReaderDocument(
              id: 'drag-boundaries',
              format: ReaderFormat.epub,
              loadBytes: () async =>
                  syntheticEpub(firstChapterBody: '<p>First page.</p>'),
            ),
            preferences: const ReaderPreferences(),
          );
          await tester.pumpWidget(
            MaterialApp(home: Builder(builder: engine.buildViewport)),
          );
          await tester.pumpAndSettle();

          Finder spread(int spine) =>
              find.byKey(ValueKey(('epub-spread', spine, 0)));
          for (final direction in [1, -1]) {
            final viewport = _pager;
            final before = engine.snapshot.locator;
            final bounds = tester.getRect(viewport);
            final outgoing = spread(direction > 0 ? 0 : 1);
            final incoming = spread(direction > 0 ? 1 : 0);
            final mounted = tester.element(incoming);
            final gesture = await tester.startGesture(
              bounds.center,
              kind: kind,
            );
            await gesture.moveBy(Offset(-30.0 * direction, 0));
            await tester.pump();
            for (final distance in [80.0, 90.0, 70.0]) {
              final oldLeft = tester.getTopLeft(outgoing).dx;
              await gesture.moveBy(Offset(-distance * direction, 0));
              await tester.pump(const Duration(milliseconds: 16));
              final current = tester.getRect(outgoing);
              final next = tester.getRect(incoming);
              expect(
                tester.getRect(viewport),
                bounds,
                reason: 'The viewport itself must never translate',
              );
              expect(current.left, closeTo(oldLeft - distance * direction, 1));
              expect(
                direction > 0 ? current.right : next.right,
                closeTo(direction > 0 ? next.left : current.left, .01),
                reason:
                    'Adjacent pages share one edge throughout the drag, with no overlap',
              );
              expect(current.width, bounds.width);
              expect(next.width, bounds.width);
              expect(engine.snapshot.locator, before);
            }
            await gesture.moveBy(Offset(240.0 * direction, 0));
            await tester.pump(const Duration(milliseconds: 16));
            await gesture.up();
            await tester.pumpAndSettle();
            expect(tester.getRect(outgoing), bounds);
            expect(engine.snapshot.locator, before);

            final turn = await tester.startGesture(bounds.center, kind: kind);
            await turn.moveBy(Offset(-30.0 * direction, 0));
            await tester.pump();
            await turn.moveBy(Offset(-bounds.width * .65 * direction, 0));
            await tester.pump(const Duration(milliseconds: 16));
            expect(engine.snapshot.locator, before);
            await turn.up();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 16));
            expect(engine.snapshot.locator, before);
            final held = await tester.startGesture(bounds.center, kind: kind);
            await tester.pump(const Duration(milliseconds: 100));
            expect(
              engine.snapshot.locator,
              before,
              reason: 'Holding a partially turned chapter must not commit it',
            );
            await held.up();
            await tester.pumpAndSettle();
            expect(
              (engine.snapshot.locator as EpubReaderLocator).spineIndex,
              direction > 0 ? 1 : 0,
            );
            expect(tester.getRect(incoming), bounds);
            expect(tester.element(incoming), same(mounted));
          }

          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('instant turns do not slide on commands or $kind drags', (
      tester,
    ) async {
      final engine = testEpubEngine();
      await engine.load(
        ReaderDocument(
          id: 'instant',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(longChapter: true),
        ),
        preferences: const ReaderPreferences(),
      );
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: engine.buildViewport)),
      );
      await tester.pumpAndSettle();
      await pumpReaderCommand(tester, engine.goNext());
      final mounted = tester.element(_spread(engine));
      final location = engine.locator;
      final revision = engine.restorationRevision;
      await engine.updatePreferences(
        engine.preferences.copyWith(pageTurnAnimation: false),
      );
      await tester.pump();
      expect(engine.restorationRevision, revision);
      expect(engine.locator, location);
      expect(tester.element(_spread(engine)), same(mounted));
      final next = engine.goNext();
      await tester.pump();
      expect(engine.snapshot.locationLabel, contains('Page 3 of'));
      await next;
      final gesture = await tester.startGesture(
        tester.getBottomLeft(_pager) + const Offset(10, -10),
        kind: kind,
      );
      await gesture.moveBy(const Offset(-150, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        _displacement(tester, engine),
        0,
        reason: 'No sliding while a finger is down',
      );
      await gesture.up();
      await tester.pump();
      expect(engine.snapshot.locationLabel, contains('Page 4 of'));
      await tester.pumpAndSettle();
      await tester.dragFrom(
        tester.getBottomLeft(_pager) + const Offset(10, -10),
        const Offset(150, 0),
        kind: kind,
      );
      await tester.pump();
      expect(engine.snapshot.locationLabel, contains('Page 3 of'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  for (final (reducedMotion, pageTurnAnimation) in [
    (false, true),
    (true, true),
    (false, false),
  ]) {
    testWidgets(
      'boundary turns preserve the committed location until visible, reduced motion $reducedMotion, animation $pageTurnAnimation',
      (tester) async {
        final engine = testEpubEngine();
        await engine.load(
          ReaderDocument(
            id: 'boundaries',
            format: ReaderFormat.epub,
            loadBytes: () async =>
                syntheticEpub(firstChapterBody: '<p>First page.</p>'),
          ),
          preferences: ReaderPreferences(pageTurnAnimation: pageTurnAnimation),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reducedMotion),
              child: Builder(builder: engine.buildViewport),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final turn = engine.goNext();
        await tester.pump();
        await tester.pump();
        for (var frame = 0; frame < 6; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }

        if (!reducedMotion && pageTurnAnimation) {
          expect(
            _displacement(tester, engine).abs(),
            inExclusiveRange(0, tester.getSize(_pager).width),
          );
          expect((engine.snapshot.locator as EpubReaderLocator).spineIndex, 0);
        }

        await pumpReaderCommand(tester, turn);
        expect((engine.snapshot.locator as EpubReaderLocator).spineIndex, 1);
        expect(engine.snapshot.contentReady, isTrue);
        final previous = engine.goPrevious();
        await tester.pump();
        await tester.pump();
        for (var frame = 0; frame < 6; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
        }

        if (!reducedMotion && pageTurnAnimation) {
          expect(
            _displacement(tester, engine).abs(),
            inExclusiveRange(0, tester.getSize(_pager).width),
          );
          expect((engine.snapshot.locator as EpubReaderLocator).spineIndex, 1);
        }

        await pumpReaderCommand(tester, previous);
        expect((engine.snapshot.locator as EpubReaderLocator).spineIndex, 0);
        await pumpReaderCommand(
          tester,
          Future.wait([engine.goNext(), engine.goNext(), engine.goPrevious()]),
        );
        expect((engine.snapshot.locator as EpubReaderLocator).spineIndex, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    for (final direction in [-1, 1]) {
      testWidgets(
        'interrupted $kind page animation records the visible page (direction $direction)',
        (tester) async {
          final engine = testEpubEngine();
          await engine.load(
            ReaderDocument(
              id: 'interrupted-turn',
              format: ReaderFormat.epub,
              loadBytes: () async => syntheticEpub(longChapter: true),
            ),
            preferences: const ReaderPreferences(),
          );
          await tester.pumpWidget(
            MaterialApp(home: Builder(builder: engine.buildViewport)),
          );
          await tester.pumpAndSettle();
          await pumpReaderCommand(tester, engine.goNext());
          expect(engine.snapshot.locationLabel, contains('Page 2 of'));
          final before = engine.snapshot;
          final turn = direction > 0 ? engine.goNext() : engine.goPrevious();
          await tester.pump();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            _displacement(tester, engine).abs(),
            inExclusiveRange(0, tester.getSize(_pager).width / 2),
          );
          final gesture = await tester.startGesture(
            tester.getBottomLeft(_pager) + const Offset(10, -10),
            kind: kind,
          );
          await gesture.moveBy(Offset(40.0 * direction, 0));
          await tester.pump(const Duration(milliseconds: 200));
          await gesture.up();
          await pumpReaderCommand(tester, turn);
          expect(engine.snapshot.locationLabel, contains('Page 2 of'));
          expect(engine.snapshot.locator, before.locator);
          expect(engine.snapshot.locationLabel, before.locationLabel);
          expect(
            engine.snapshot.coverage.single.start,
            before.coverage.single.start,
          );
          expect(
            engine.snapshot.coverage.single.end,
            before.coverage.single.end,
          );
          await pumpReaderCommand(tester, engine.goNext());
          expect(
            engine.snapshot.locationLabel,
            contains('Page 3 of'),
            reason: 'The next command must not skip a page',
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'crossing the midpoint keeps both spreads mounted and progress unchanged',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        ReaderDocument(
          id: 'retained',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(longChapter: true),
        ),
        preferences: const ReaderPreferences(),
      );

      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: engine.buildViewport)),
      );
      await tester.pumpAndSettle();
      final before = engine.snapshot;
      final layers = find.byType(EpubSpreadSelection);
      final outgoing = tester.element(layers.first);
      final incoming = tester.element(layers.last);
      expect(incoming, isNot(same(outgoing)));
      final gesture = await tester.startGesture(const Offset(700, 300));
      await gesture.moveBy(const Offset(-500, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_displacement(tester, engine), closeTo(500, 1));
      expect(tester.element(layers.first), same(outgoing));
      expect(tester.element(layers.last), same(incoming));
      expect(engine.locator, before.locator);
      expect(engine.snapshot.coverage, before.coverage);
      await gesture.moveBy(const Offset(470, 0));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(engine.locator, before.locator);
      expect(_displacement(tester, engine), 0);

      final cancelled = await tester.startGesture(const Offset(700, 300));
      await cancelled.moveBy(const Offset(-500, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await cancelled.cancel();
      await tester.pumpAndSettle();
      expect(engine.locator, before.locator);
      expect(_displacement(tester, engine), 0);
      await pumpReaderCommand(tester, engine.goNext());
      expect(tester.element(layers.at(1)), same(incoming));
    },
  );

  testWidgets('queued turns continue visually into a multipage destination', (
    tester,
  ) async {
    final engine = testEpubEngine();
    await engine.load(
      ReaderDocument(
        id: 'queued',
        format: ReaderFormat.epub,
        loadBytes: () async => syntheticEpub(
          firstChapterBody: '<p>Start.</p>',
          secondChapterBody: List.filled(
            100,
            '<p>A longer passage fills the following pages with continuous text.</p>',
          ).join(),
        ),
      ),
      preferences: const ReaderPreferences(),
    );
    await tester.pumpWidget(
      MaterialApp(home: Builder(builder: engine.buildViewport)),
    );
    await tester.pumpAndSettle();
    await pumpReaderCommand(
      tester,
      Future.wait([engine.goNext(), engine.goNext(), engine.goNext()]),
    );
    expect(engine.locator.spineIndex, 1);
    expect(engine.locator.textOffset, greaterThan(0));
    expect(engine.snapshot.locationLabel, contains('Page 3 of'));
    expect(_displacement(tester, engine), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('page counts stay present and settle without moving the reader', (
    tester,
  ) async {
    final engine = testEpubEngine();
    final labels = <String>[];
    engine.addListener(() {
      if (engine.snapshot.contentReady &&
          engine.snapshot.locationLabel != null) {
        labels.add(engine.snapshot.locationLabel!);
      }
    });
    await engine.load(
      ReaderDocument(
        id: 'page-counts',
        format: ReaderFormat.epub,
        loadBytes: () async => syntheticEpub(longChapter: true),
      ),
      preferences: const ReaderPreferences(),
    );
    await tester.pumpWidget(
      MaterialApp(home: Builder(builder: engine.buildViewport)),
    );
    await tester.pumpAndSettle();
    final location = engine.locator;
    for (
      var frame = 0;
      frame < 100 && engine.snapshot.locationLabel!.contains('≈');
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      engine.snapshot.locationLabel,
      matches(r'Chapter 1 of 3 · Page 1 of [0-9]+$'),
    );
    expect(engine.locator, location);
    expect(labels, isNotEmpty);
    expect(
      labels.every(
        (label) => RegExp(r' · Page [0-9]+ of ≈?[0-9]+$').hasMatch(label),
      ),
      isTrue,
    );
    await pumpReaderCommand(
      tester,
      engine.goTo(
        EpubReaderLocator(
          spineIndex: 1,
          localProgression: 0,
          totalProgression: 0,
        ),
      ),
    );
    expect(
      engine.snapshot.locationLabel,
      matches(r'Chapter 2 of 3 · Page 1 of ≈?[0-9]+$'),
    );
    await engine.updatePreferences(const ReaderPreferences(fontSize: 28));
    await tester.pumpAndSettle();
    expect(
      engine.snapshot.locationLabel,
      matches(r'Chapter 2 of 3 · Page 1 of ≈?[0-9]+$'),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a single long spine item reads ahead by pages and restores distant offsets',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        ReaderDocument(
          id: 'unchaptered',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(
            singleSpine: true,
            firstChapterBody: List.generate(
              2000,
              (index) =>
                  '<p>Passage $index. A continuous book with no chapter divisions keeps turning smoothly.</p>',
            ).join(),
          ),
        ),
        preferences: const ReaderPreferences(),
      );
      await tester.pumpWidget(
        MaterialApp(home: Builder(builder: engine.buildViewport)),
      );
      await tester.pumpAndSettle();
      expect(engine.chapterCount, 1);
      expect(engine.snapshot.contentReady, isTrue);
      expect(engine.snapshot.atEnd, isFalse);
      expect(find.byType(EpubSpreadSelection), findsNWidgets(2));

      for (var i = 0; i < 8; i++) {
        await pumpReaderCommand(tester, engine.goNext());
      }

      expect(engine.locator.spineIndex, 0);
      expect(engine.locator.textOffset, greaterThan(0));
      expect(engine.snapshot.atEnd, isFalse);
      await pumpReaderCommand(
        tester,
        engine.goTo(
          EpubReaderLocator(
            spineIndex: 0,
            textOffset: 60000,
            localProgression: 0,
            totalProgression: 0,
          ),
        ),
      );
      expect(engine.locator.textOffset, 60000);
      final page = RegExp(
        r'Page (\d+) of',
      ).firstMatch(engine.snapshot.locationLabel!)!;
      expect(int.parse(page[1]!), greaterThan(8));
      expect(find.byType(EpubSpreadSelection), findsNWidgets(3));
      await engine.updatePreferences(const ReaderPreferences(fontSize: 22));
      await tester.pumpAndSettle();
      expect(engine.locator.textOffset, 60000);
      await pumpReaderCommand(tester, engine.goToProgress(1));
      expect(engine.snapshot.atEnd, isTrue);
      await pumpReaderCommand(tester, engine.goPrevious());
      expect(engine.snapshot.atEnd, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
