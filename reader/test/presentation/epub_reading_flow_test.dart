import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus_reader/papyrus_reader.dart';

import '../support/in_process_epub_worker.dart';
import '../support/synthetic_epub.dart';

void main() {
  for (final mode in ReaderLayoutMode.values) {
    testWidgets(
      'a saved passage waits for confirmation before moving in $mode',
      (tester) async {
        final engine = testEpubEngine();
        var requests = 0;
        var allow = false;

        await tester.pumpWidget(
          MaterialApp(
            home: PapyrusReader(
              registry: ReaderEngineRegistry([
                ReaderEngineRegistration(
                  formats: const {ReaderFormat.epub},
                  factory: () => engine,
                ),
              ]),
              initialPreferences: ReaderPreferences(layoutMode: mode),
              document: ReaderDocument(
                id: 'preview',
                format: ReaderFormat.epub,
                loadBytes: () async => syntheticEpub(longChapter: true),
              ),
              confirmNavigation: () async {
                requests++;
                return allow;
              },
            ),
          ),
        );

        await tester.pumpAndSettle();
        final initial = engine.locator;
        expect(requests, 0);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(requests, 1);
        expect(engine.locator, initial);
        await tester.sendEventToBinding(
          const PointerScrollEvent(
            position: Offset(400, 300),
            scrollDelta: Offset(0, 100),
          ),
        );
        await tester.pumpAndSettle();
        expect(requests, 2);
        expect(engine.locator, initial);

        Future<void> swipe() async {
          final paginated = mode == ReaderLayoutMode.paginated;
          await tester.dragFrom(
            const Offset(700, 500),
            paginated ? const Offset(-600, 0) : const Offset(0, -350),
          );
          await tester.pumpAndSettle();
        }

        await swipe();
        expect(requests, 3);
        expect(engine.locator, initial);
        allow = true;
        await swipe();
        expect(requests, 4);
        expect(engine.locator, isNot(initial));
      },
    );
  }

  for (final columns in [ReaderColumnMode.single, ReaderColumnMode.double]) {
    testWidgets(
      'reading coverage identifies each rendered page in $columns layout',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1280, 850);
        addTearDown(tester.view.reset);
        final engine = testEpubEngine();
        await tester.pumpWidget(
          MaterialApp(
            home: PapyrusReader(
              registry: ReaderEngineRegistry([
                ReaderEngineRegistration(
                  formats: const {ReaderFormat.epub},
                  factory: () => engine,
                ),
              ]),
              initialPreferences: ReaderPreferences(
                columnMode: columns,
                pageTurnAnimation: false,
              ),
              document: ReaderDocument(
                id: 'coverage',
                format: ReaderFormat.epub,
                loadBytes: () async => syntheticEpub(longChapter: true),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final first = engine.snapshot.coverage;
        expect(first.length, columns == ReaderColumnMode.double ? 2 : 1);
        expect(first.map((page) => page.key).toSet().length, first.length);
        expect(first.every((page) => page.end > page.start), isTrue);
        expect(first.every((page) => page.chapterCount == null), isTrue);
        if (first.length == 2) {
          expect(first.first.end, first.last.start);
        }
        await pumpReaderCommand(tester, engine.goNext());
        await tester.pumpAndSettle();
        expect(engine.snapshot.coverage.first.start, first.last.end);
        expect(
          engine.snapshot.coverage
              .map((page) => page.key)
              .toSet()
              .intersection(first.map((page) => page.key).toSet()),
          isEmpty,
        );
        await pumpReaderCommand(tester, engine.goPrevious());
        await tester.pumpAndSettle();
        expect(engine.snapshot.coverage, first);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('hiding chrome keeps a long EPUB on its current content offset', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 850);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final engine = testEpubEngine();
    await tester.pumpWidget(
      MaterialApp(
        home: PapyrusReader(
          registry: ReaderEngineRegistry([
            ReaderEngineRegistration(
              formats: const {ReaderFormat.epub},
              factory: () => engine,
            ),
          ]),
          document: ReaderDocument(
            id: 'focus',
            format: ReaderFormat.epub,
            loadBytes: () async => syntheticEpub(longChapter: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await pumpReaderCommand(tester, engine.goNext());
    await tester.pumpAndSettle();
    await pumpReaderCommand(tester, engine.goNext());
    await tester.pumpAndSettle();
    final before = await engine.currentLocator() as EpubReaderLocator;
    expect(before.textOffset, greaterThan(0));
    await tester.tapAt(
      tester.getRect(find.byKey(const ValueKey('reader-content'))).center,
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(
      (await engine.currentLocator() as EpubReaderLocator).textOffset,
      before.textOffset,
    );
    expect(
      tester.getRect(
        find.byKey(
          ValueKey(('epub-spread', before.spineIndex, before.textOffset!)),
        ),
      ),
      tester.getRect(find.byKey(const ValueKey('epub-pager'))),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Reading settings'), findsOneWidget);
    expect(
      (await engine.currentLocator() as EpubReaderLocator).textOffset,
      before.textOffset,
    );
    expect(
      tester.getRect(
        find.byKey(
          ValueKey(('epub-spread', before.spineIndex, before.textOffset!)),
        ),
      ),
      tester.getRect(find.byKey(const ValueKey('epub-pager'))),
    );
    semantics.dispose();
  });

  testWidgets('arrow navigation stays focused across consecutive chapters', (
    tester,
  ) async {
    final engine = testEpubEngine();
    final registry = ReaderEngineRegistry([
      ReaderEngineRegistration(
        formats: const {ReaderFormat.epub},
        factory: () => engine,
      ),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: PapyrusReader(
          registry: registry,
          document: ReaderDocument(
            id: 'keyboard',
            format: ReaderFormat.epub,
            loadBytes: () async => syntheticEpub(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect((await engine.currentLocator() as EpubReaderLocator).spineIndex, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect((await engine.currentLocator() as EpubReaderLocator).spineIndex, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect((await engine.currentLocator() as EpubReaderLocator).spineIndex, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect((await engine.currentLocator() as EpubReaderLocator).spineIndex, 0);
  });

  testWidgets(
    'page controls, reflow and chapter boundaries preserve the reading position',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final engine = testEpubEngine();
      await engine.load(
        ReaderDocument(
          id: 'long',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(longChapter: true),
        ),
        preferences: const ReaderPreferences(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: Builder(builder: engine.buildViewport)),
        ),
      );
      await tester.pumpAndSettle();

      await pumpReaderCommand(tester, engine.goNext());
      await tester.pumpAndSettle();
      final secondPage = await engine.currentLocator() as EpubReaderLocator;
      expect(
        secondPage.spineIndex,
        0,
        reason: 'Next turns a page instead of skipping a chapter',
      );
      expect(secondPage.textOffset, greaterThan(0));
      await engine.updatePreferences(const ReaderPreferences(fontSize: 25));
      await tester.pumpAndSettle();
      expect(
        (await engine.currentLocator() as EpubReaderLocator).textOffset,
        secondPage.textOffset,
      );

      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpAndSettle();
      expect(
        (await engine.currentLocator() as EpubReaderLocator).textOffset,
        secondPage.textOffset,
      );
      expect(tester.takeException(), isNull);
      await tester.binding.handleSystemMessage({'type': 'fontsChange'});
      await tester.pumpAndSettle();
      expect(
        (await engine.currentLocator() as EpubReaderLocator).textOffset,
        secondPage.textOffset,
        reason: 'Late font loading must remeasure without losing position',
      );
      await pumpReaderCommand(
        tester,
        engine.goTo(engine.snapshot.toc.first.children.first.locator),
      );
      await tester.pumpAndSettle();
      await pumpReaderCommand(tester, engine.goPrevious());
      await tester.pumpAndSettle();
      final previousChapterEnd =
          await engine.currentLocator() as EpubReaderLocator;
      expect(previousChapterEnd.spineIndex, 0);
      expect(previousChapterEnd.localProgression, 1);
      await pumpReaderCommand(tester, engine.goNext());
      await tester.pumpAndSettle();
      expect(
        (await engine.currentLocator() as EpubReaderLocator).spineIndex,
        1,
      );
    },
  );

  testWidgets(
    'single column stays readable beside a desktop panel and at large text sizes',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        ReaderDocument(
          id: 'long',
          format: ReaderFormat.epub,
          loadBytes: () async => syntheticEpub(longChapter: true),
        ),
        preferences: const ReaderPreferences(),
      );
      for (final size in [
        const Size(320, 480),
        const Size(700, 360),
        const Size(1200, 800),
      ]) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: Scaffold(
              body: Row(
                children: [
                  Expanded(child: Builder(builder: engine.buildViewport)),
                  if (size.width > 1000) const SizedBox(width: 320),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('epub-pager')), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    },
  );
}
