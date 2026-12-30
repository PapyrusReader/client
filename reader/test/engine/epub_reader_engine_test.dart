import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:papyrus_reader/papyrus_reader.dart';

import '../support/synthetic_epub.dart';
import '../support/in_process_epub_worker.dart';

void main() {
  ReaderDocument document(Uint8List bytes, {String id = 'epub'}) {
    return ReaderDocument(
      id: id,
      format: ReaderFormat.epub,
      loadBytes: () async => bytes,
    );
  }

  group('EpubReaderEngine', () {
    test('spine order is independent of a reordered TOC', () async {
      final engine = testEpubEngine();
      await engine.load(
        document(syntheticEpub(reversedToc: true)),
        preferences: const ReaderPreferences(),
      );
      expect(engine.currentChapterHtml, contains('Chapter One'));
      expect(
        (engine.snapshot.toc.first.locator as EpubReaderLocator).spineIndex,
        2,
      );
      await engine.goNext();
      expect(engine.currentChapterHtml, contains('Chapter Two'));
      await engine.goTo(engine.snapshot.toc.first.locator);
      expect(engine.currentChapterHtml, contains('Chapter Three'));
    });

    test('resumes the same text when a mixed spine gains a chapter', () async {
      final engine = testEpubEngine();
      const preferences = ReaderPreferences();
      final filtered = document(
        syntheticEpub(
          spineItems: '<itemref idref="chapter1"/><itemref idref="chapter3"/>',
        ),
      );
      final complete = document(
        syntheticEpub(
          spineItems: '''
            <itemref idref="chapter1"/>
            <itemref idref="chapter2" linear="yes"/>
            <itemref idref="chapter3"/>''',
        ),
      );

      await engine.load(filtered, preferences: preferences);
      await engine.goNext();
      engine.viewportPositionChanged(5 / engine.contentLength, textOffset: 5);
      final saved = ReaderLocator.fromJson(engine.locator.toJson());

      await engine.load(
        complete,
        initialLocator: saved,
        preferences: preferences,
      );
      expect(engine.currentChapterHtml, contains('Chapter Three'));
      expect(engine.locator.spineIndex, 2);
      expect(engine.locator.textOffset, 5);

      await engine.goPrevious();
      engine.viewportPositionChanged(5 / engine.contentLength, textOffset: 5);
      final current = engine.locator;

      await engine.load(
        complete,
        initialLocator: current,
        preferences: preferences,
      );
      expect(engine.currentChapterHtml, contains('Chapter Two'));
      expect(engine.locator, current);
    });

    test('TOC fragment anchors restore a position inside the chapter', () async {
      final engine = testEpubEngine();
      await engine.load(
        document(
          syntheticEpub(
            secondChapterBody:
                '<p>Text before the target.</p><h2 id="part-a">Part A</h2><p>After the target.</p>',
          ),
        ),
        preferences: const ReaderPreferences(),
      );
      await engine.goTo(engine.snapshot.toc.first.children.single.locator);
      final locator = await engine.currentLocator() as EpubReaderLocator;
      expect(locator.spineIndex, 1);
      expect(locator.textOffset, greaterThan(0));
      final section =
          engine.snapshot.toc.first.children.single.locator
              as EpubReaderLocator;
      expect(section.textOffset, locator.textOffset);
      expect(section.localProgression, greaterThan(0));
      final chapter = engine.snapshot.toc.first.locator as EpubReaderLocator;
      expect(chapter.spineIndex, 0);
      expect(chapter.textOffset, 0);
      expect(chapter.localProgression, 0);
      await engine.goPrevious();
      expect(
        (engine.snapshot.toc.first.children.single.locator as EpubReaderLocator)
            .textOffset,
        section.textOffset,
      );
    });
    test(
      'lazily loads a valid EPUB and builds nested table of contents',
      () async {
        var loads = 0;
        final book = ReaderDocument(
          id: 'book',
          format: ReaderFormat.epub,
          loadBytes: () async {
            loads++;
            return syntheticEpub();
          },
        );
        final engine = testEpubEngine();

        expect(loads, 0);
        await engine.load(book, preferences: const ReaderPreferences());

        expect(loads, 1);
        expect(engine.snapshot, isA<ReaderReadySnapshot>());
        expect(engine.snapshot.toc.map((entry) => entry.title), [
          'Chapter One',
          'Chapter Two',
        ]);
        expect(engine.snapshot.toc.first.children.single.title, 'Part A');
        expect(engine.currentChapterHtml, contains('Chapter One'));
      },
    );

    test('restores, navigates, and publishes CFI locators', () async {
      final engine = testEpubEngine();
      final book = document(syntheticEpub());
      final restored = EpubReaderLocator(
        spineIndex: 1,
        localProgression: 0.2,
        totalProgression: 0.6,
      );

      await engine.load(
        book,
        initialLocator: restored,
        preferences: const ReaderPreferences(),
      );
      final restoredPosition =
          await engine.currentLocator() as EpubReaderLocator;
      expect(restoredPosition.spineIndex, restored.spineIndex);
      expect(restoredPosition.localProgression, restored.localProgression);
      expect(
        restoredPosition.totalProgression,
        isNot(restored.totalProgression),
      );
      expect(engine.currentChapterHtml, contains('Chapter Two'));

      await engine.goPrevious();
      expect(
        (await engine.currentLocator() as EpubReaderLocator).spineIndex,
        0,
      );
      await engine.goNext();
      expect(
        (await engine.currentLocator() as EpubReaderLocator).spineIndex,
        1,
      );

      await engine.goTo(
        EpubReaderLocator(
          spineIndex: 2,
          localProgression: 0,
          totalProgression: 1,
        ),
      );
      await expectLater(
        engine.goNext(),
        throwsA(
          isA<ReaderException>().having(
            (error) => error.code.name,
            'code name',
            'navigationBoundary',
          ),
        ),
      );
      await expectLater(
        engine.goTo(
          PdfReaderLocator(pageIndex: 0, pageOffset: 0, totalProgression: 0),
        ),
        throwsA(
          isA<ReaderException>().having(
            (error) => error.code,
            'code',
            ReaderErrorCode.invalidDocument,
          ),
        ),
      );
    });

    test('maps continuous progress across spine and local progress', () async {
      final engine = testEpubEngine();
      await engine.load(
        document(syntheticEpub()),
        preferences: const ReaderPreferences(),
      );

      await engine.goToProgress(0.5);

      final middle = await engine.currentLocator() as EpubReaderLocator;
      expect(middle.spineIndex, 1);
      expect(middle.textOffset, greaterThan(0));
      expect(middle.totalProgression, closeTo(0.5, .01));
      expect(engine.currentChapterHtml, contains('Chapter Two'));

      await engine.goToProgress(1);

      final end = await engine.currentLocator() as EpubReaderLocator;
      expect(end.spineIndex, 2);
      expect(end.localProgression, 1);
      expect(end.totalProgression, 1);
    });

    test('rejects invalid continuous progress', () async {
      final engine = testEpubEngine();
      await engine.load(
        document(syntheticEpub()),
        preferences: const ReaderPreferences(),
      );

      await expectLater(engine.goToProgress(-0.1), throwsArgumentError);
      await expectLater(engine.goToProgress(1.1), throwsArgumentError);
      await expectLater(
        engine.goToProgress(double.infinity),
        throwsArgumentError,
      );
    });

    test('rejects an out-of-bounds restored locator', () async {
      final engine = testEpubEngine();

      await expectLater(
        engine.load(
          document(syntheticEpub()),
          initialLocator: EpubReaderLocator(
            spineIndex: 8,
            localProgression: 0,
            totalProgression: 1,
          ),
          preferences: const ReaderPreferences(),
        ),
        throwsA(
          isA<ReaderException>().having(
            (error) => error.code,
            'code',
            ReaderErrorCode.invalidDocument,
          ),
        ),
      );
    });

    test('maps malformed and fixed-layout books to stable errors', () async {
      final malformed = testEpubEngine();
      await expectLater(
        malformed.load(
          document(Uint8List.fromList([1, 2, 3])),
          preferences: const ReaderPreferences(),
        ),
        throwsA(
          isA<ReaderException>().having(
            (error) => error.code,
            'code',
            ReaderErrorCode.invalidDocument,
          ),
        ),
      );

      final fixed = testEpubEngine();
      await expectLater(
        fixed.load(
          document(syntheticEpub(fixedLayout: true)),
          preferences: const ReaderPreferences(),
        ),
        throwsA(
          isA<ReaderException>().having(
            (error) => error.code,
            'code',
            ReaderErrorCode.unsupportedFixedLayout,
          ),
        ),
      );
    });

    test('applies preference changes to the ready snapshot', () async {
      final engine = testEpubEngine();
      await engine.load(
        document(syntheticEpub()),
        preferences: const ReaderPreferences(),
      );
      const updated = ReaderPreferences(
        fontSize: 24,
        layoutMode: ReaderLayoutMode.scroll,
      );

      await engine.updatePreferences(updated);

      expect(engine.snapshot.preferences, updated);
    });

    test(
      'clears pagination cache when documents and chapters change',
      () async {
        final paginator = TrackingEpubPaginator();
        final engine = testEpubEngine(paginator: paginator);

        await engine.load(
          document(syntheticEpub(), id: 'first'),
          preferences: const ReaderPreferences(),
        );
        await engine.goNext();
        await engine.load(
          document(syntheticEpub(), id: 'second'),
          preferences: const ReaderPreferences(),
        );

        expect(paginator.clearCount, 3);
      },
    );

    test(
      'failed chapter navigation preserves the ready chapter state',
      () async {
        final paginator = TrackingEpubPaginator();
        final engine = testEpubEngine(paginator: paginator);
        await engine.load(
          document(syntheticEpub(corruptSecondChapter: true)),
          preferences: const ReaderPreferences(),
        );
        final previousSnapshot = engine.snapshot;
        final previousLocator = await engine.currentLocator();
        final previousHtml = engine.currentChapterHtml;
        final previousClearCount = paginator.clearCount;

        await expectLater(engine.goNext(), throwsA(anything));

        expect(engine.snapshot, same(previousSnapshot));
        expect(await engine.currentLocator(), same(previousLocator));
        expect(engine.currentChapterHtml, previousHtml);
        expect(paginator.clearCount, previousClearCount);
      },
    );

    test('failed initial chapter load leaves the engine idle', () async {
      final paginator = TrackingEpubPaginator();
      final engine = testEpubEngine(paginator: paginator);
      final restored = EpubReaderLocator(
        spineIndex: 1,
        localProgression: 0,
        totalProgression: 1 / 3,
      );

      await expectLater(
        engine.load(
          document(syntheticEpub(corruptSecondChapter: true)),
          initialLocator: restored,
          preferences: const ReaderPreferences(),
        ),
        throwsA(isA<ReaderException>()),
      );

      expect(engine.snapshot, isA<ReaderIdleSnapshot>());
      expect(await engine.currentLocator(), isNull);
      expect(engine.currentChapterHtml, isEmpty);
      expect(paginator.clearCount, 0);
      expect(
        () => engine.buildViewport(FakeBuildContext()),
        throwsA(isA<ReaderException>()),
      );
    });

    test(
      'failed replacement load preserves the ready document state',
      () async {
        final paginator = TrackingEpubPaginator();
        final engine = testEpubEngine(paginator: paginator);
        await engine.load(
          document(syntheticEpub(), id: 'ready'),
          preferences: const ReaderPreferences(),
        );
        final previousSnapshot = engine.snapshot;
        final previousLocator = await engine.currentLocator();
        final previousHtml = engine.currentChapterHtml;
        final previousClearCount = paginator.clearCount;
        final restored = EpubReaderLocator(
          spineIndex: 1,
          localProgression: 0,
          totalProgression: 1 / 3,
        );

        await expectLater(
          engine.load(
            document(
              syntheticEpub(corruptSecondChapter: true),
              id: 'replacement',
            ),
            initialLocator: restored,
            preferences: const ReaderPreferences(fontSize: 24),
          ),
          throwsA(isA<ReaderException>()),
        );

        expect(engine.snapshot, same(previousSnapshot));
        expect(await engine.currentLocator(), same(previousLocator));
        expect(engine.currentChapterHtml, previousHtml);
        expect(paginator.clearCount, previousClearCount);
      },
    );

    test(
      'sanitizes active content and resource-loading URLs with a DOM',
      () async {
        final engine = testEpubEngine();
        await engine.load(
          document(syntheticEpub(malicious: true)),
          preferences: const ReaderPreferences(),
        );

        final fragment = html_parser.parseFragment(engine.currentChapterHtml);
        const forbiddenTags = {
          'script',
          'form',
          'iframe',
          'object',
          'embed',
          'input',
          'button',
          'link',
          'style',
          'video',
          'audio',
          'source',
          'track',
          'use',
        };

        for (final tag in forbiddenTags) {
          expect(fragment.querySelectorAll(tag), isEmpty, reason: '<$tag>');
        }
        for (final element in fragment.querySelectorAll('*')) {
          expect(
            element.attributes.keys.where(
              (name) => name.toString().toLowerCase().startsWith('on'),
            ),
            isEmpty,
          );
          expect(element.attributes.containsKey('srcset'), isFalse);
        }

        final images = fragment.querySelectorAll('img');
        expect(images, hasLength(1));
        expect(images.single.attributes['src'], startsWith('data:image/png;'));
        expect(images.single.attributes.containsKey('onerror'), isFalse);

        final styled = fragment.querySelector('#styled')!;
        expect(styled.attributes['style'], contains('color: red'));
        expect(styled.attributes['style'], isNot(contains('url(')));
        expect(styled.attributes['style'], isNot(contains('expression(')));
        expect(styled.attributes.containsKey('onclick'), isFalse);

        expect(
          fragment.querySelector('#safe-link')!.attributes['href'],
          'https://example.com/chapter',
        );
        expect(
          fragment
              .querySelector('#unsafe-link')!
              .attributes
              .containsKey('href'),
          isFalse,
        );
      },
    );
  });

  testWidgets('linked illustrations navigate from their image area', (
    tester,
  ) async {
    final engine = testEpubEngine();
    await engine.load(
      document(
        syntheticEpub(
          firstChapterBody:
              '<a href="chapter2.xhtml"><img alt="Jump" src="../images/pixel.png"/></a>',
        ),
      ),
      preferences: const ReaderPreferences(),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(builder: engine.buildViewport),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Image));
    await tester.pumpAndSettle();
    expect(engine.locator.spineIndex, 1);
  });

  testWidgets('wide table cells scroll without turning pages', (tester) async {
    final engine = testEpubEngine();
    await engine.load(
      document(
        syntheticEpub(
          firstChapterBody:
              '<table><tr><td>A</td><td>B</td><td>C</td><td>D</td><td>E</td></tr></table>',
        ),
      ),
      preferences: const ReaderPreferences(
        layoutMode: ReaderLayoutMode.paginated,
        pageMargins: EdgeInsets.zero,
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 240,
            height: 400,
            child: Builder(builder: engine.buildViewport),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final cell = find.text('B');
    final before = tester.getCenter(cell);
    final gesture = await tester.startGesture(before);
    for (final dx in [6, 8, 12, 24, 38]) {
      await gesture.moveBy(Offset(-dx.toDouble(), 0));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(engine.locator.spineIndex, 0);
    expect(tester.getCenter(cell).dx, lessThan(before.dx));
  });

  for (final mode in ReaderLayoutMode.values) {
    testWidgets('wide tables restore link columns in $mode', (tester) async {
      final engine = testEpubEngine();

      await engine.load(
        document(
          syntheticEpub(
            firstChapterBody: '''
              <table><tr><td>A</td><td>B</td><td>C</td><td>D</td>
              <td><a href="chapter2.xhtml#far">Note</a></td></tr></table>''',
            secondChapterBody: '''
              <table><tr><td>First</td><td>2</td><td>3</td><td>4</td>
              <td id="far">Last</td></tr></table>
              <table><tr><td>Next</td><td>6</td><td>7</td><td>8</td><td>9</td></tr></table>''',
          ),
        ),
        preferences: ReaderPreferences(
          layoutMode: mode,
          pageMargins: EdgeInsets.zero,
        ),
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 240,
              height: 400,
              child: Builder(builder: engine.buildViewport),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
      await tester.drag(find.text('B'), const Offset(-550, 0));
      await tester.pumpAndSettle();
      final note = tester.getTopLeft(find.text('Note'));
      await tester.tapAt(note + const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(engine.locator.spineIndex, 1);
      expect(find.text('Last').hitTestable(), findsOneWidget);
      expect(find.text('Next').hitTestable(), findsOneWidget);

      await tester.drag(find.text('Last'), const Offset(550, 0));
      await tester.pumpAndSettle();
      expect(find.text('First').hitTestable(), findsOneWidget);
      await pumpReaderCommand(tester, engine.returnToPrevious());
      expect(tester.getTopLeft(find.text('Note')).dx, closeTo(note.dx, 1));
      await pumpReaderCommand(tester, engine.goForward());
      expect(find.text('First').hitTestable(), findsOneWidget);
    });
  }

  testWidgets(
    'table cells align across rows and preserve nested link offsets',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        document(
          syntheticEpub(
            firstChapterBody: """
        <table><tr><th>A</th><th>B</th></tr>
        <tr><td><p>First cell</p></td><td><a href="chapter2.xhtml">Note</a></td></tr>
        <tr><td colspan="2">Merged</td></tr></table>""",
          ),
        ),
        preferences: const ReaderPreferences(
          layoutMode: ReaderLayoutMode.scroll,
        ),
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(builder: engine.buildViewport),
        ),
      );
      await tester.pumpAndSettle();
      final a = tester.getTopLeft(find.text('A'));
      final b = tester.getTopLeft(find.text('B'));
      final note = tester.getTopLeft(find.text('Note'));
      expect(a.dx, lessThan(b.dx));
      expect(note.dx, b.dx);
      expect(tester.getTopLeft(find.text('First cell')).dx, a.dx);
      expect(
        tester.getSize(find.text('Merged')).width,
        greaterThan(tester.getSize(find.text('B')).width),
      );
      await tester.tapAt(note + const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(engine.locator.spineIndex, 1);
    },
  );

  testWidgets('in-page link jumps to the referenced chapter', (tester) async {
    final engine = testEpubEngine();
    await engine.load(
      document(
        syntheticEpub(
          firstChapterBody:
              '<p><a href="chapter2.xhtml#part-a">Read note</a></p>',
          secondChapterBody: '<p id="part-a">Note text</p>',
        ),
      ),
      preferences: const ReaderPreferences(),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(builder: engine.buildViewport),
      ),
    );
    await tester.pumpAndSettle();
    final text = find.text('Read note');
    await tester.tapAt(tester.getTopLeft(text) + const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(engine.locator.spineIndex, 1);
  });

  testWidgets('missing files show a notice and preserve adjacent locations', (
    tester,
  ) async {
    final engine = testEpubEngine();
    await engine.load(
      document(syntheticEpub(missingSecondChapter: true)),
      preferences: const ReaderPreferences(
        layoutMode: ReaderLayoutMode.paginated,
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(builder: engine.buildViewport),
      ),
    );
    await tester.pumpAndSettle();
    await pumpReaderCommand(tester, engine.goNext());
    expect(engine.locator.spineIndex, 1);
    expect(find.textContaining('missing from the EPUB file'), findsOneWidget);
    expect(engine.snapshot.coverage, isEmpty);
    await pumpReaderCommand(tester, engine.goNext());
    expect(engine.locator.spineIndex, 2);
    expect(engine.currentChapterHtml, contains('Chapter Three'));
    await pumpReaderCommand(tester, engine.goPrevious());
    await pumpReaderCommand(tester, engine.goPrevious());
    expect(engine.locator.spineIndex, 0);
  });

  testWidgets(
    'scroll viewport renders sanitized EPUB content and local image',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        document(syntheticEpub(malicious: true)),
        preferences: const ReaderPreferences(
          layoutMode: ReaderLayoutMode.scroll,
        ),
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(builder: engine.buildViewport),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Chapter One'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(find.textContaining('window.evil'), findsNothing);
      expect(find.byType(EditableText), findsNothing);
    },
  );

  testWidgets('paginated viewport splits content into bounded pages', (
    tester,
  ) async {
    final engine = testEpubEngine();
    await engine.load(
      document(syntheticEpub(longChapter: true)),
      preferences: const ReaderPreferences(
        layoutMode: ReaderLayoutMode.paginated,
      ),
    );

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 320,
          height: 400,
          child: Builder(builder: engine.buildViewport),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final viewport = tester.getRect(find.byKey(const ValueKey('epub-pager')));
    final pages = find.byType(ListView);
    expect(pages, findsNWidgets(2));
    expect(tester.getRect(pages.first).center.dx, viewport.center.dx);
    expect(
      tester.getRect(pages.last).center.dx,
      viewport.center.dx + viewport.width,
    );
    expect(engine.snapshot.coverage.single.end, lessThan(1));
  });

  testWidgets('paginated text blocks preserve sanitized semantic content', (
    tester,
  ) async {
    final engine = testEpubEngine();
    await engine.load(
      document(
        syntheticEpub(
          firstChapterBody: '''
<h1>Fish &amp; Chips</h1>
<p>First<br/>second <em>inline</em></p>
<div>Before <strong>nested</strong><p>Inner block</p>After</div>
<ul><li>List one</li><li>List <span>two</span></li></ul>
<blockquote>Quoted <b>words</b></blockquote>
<pre>line one
  line two</pre>
<table><tr><th>Heading</th><td>Cell <i>value</i></td></tr></table>
''',
        ),
      ),
      preferences: const ReaderPreferences(
        fontSize: 10,
        pageMargins: EdgeInsets.zero,
      ),
    );

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 1000,
          height: 1000,
          child: Builder(builder: engine.buildViewport),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final blocks = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byKey(const ValueKey(('epub-spread', 0, 0))),
            matching: find.byType(Text),
          ),
        )
        .map((text) => text.data ?? text.textSpan?.toPlainText())
        .whereType<String>()
        .toList();

    expect(blocks, [
      'Fish & Chips',
      'First\nsecond inline',
      'Before nested',
      'Inner block',
      'After',
      '• List one',
      '• List two',
      'Quoted words',
      'line one\n  line two',
      'Heading',
      'Cell value',
    ]);
  });

  testWidgets('paginated viewport publishes page progression', (tester) async {
    final engine = testEpubEngine();
    await engine.load(
      document(syntheticEpub(longChapter: true)),
      preferences: const ReaderPreferences(
        layoutMode: ReaderLayoutMode.paginated,
      ),
    );

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 320,
          height: 400,
          child: Builder(builder: engine.buildViewport),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.fling(
      find.byKey(const ValueKey('epub-pager')),
      const Offset(-600, 0),
      1200,
    );
    await tester.pumpAndSettle();

    final locator = await engine.currentLocator() as EpubReaderLocator;
    expect(locator.localProgression, greaterThan(0));
  });

  testWidgets(
    'paginated viewport restores and updates the visual page from locator progress',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        document(syntheticEpub(longChapter: true)),
        initialLocator: EpubReaderLocator(
          spineIndex: 0,
          localProgression: 0.5,
          totalProgression: 0.25,
        ),
        preferences: const ReaderPreferences(
          layoutMode: ReaderLayoutMode.paginated,
        ),
      );

      Widget viewport() {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 320,
            height: 400,
            child: Builder(builder: engine.buildViewport),
          ),
        );
      }

      await tester.pumpWidget(viewport());
      await tester.pumpAndSettle();

      void expectVisible(double progress) {
        final match = RegExp(
          r'Page (\d+) of (\d+)',
        ).firstMatch(engine.snapshot.locationLabel!)!;
        final total = int.parse(match[2]!);
        expect(int.parse(match[1]!), 1 + ((total - 1) * progress).round());
        final spread = find.byKey(
          ValueKey(('epub-spread', 0, engine.locator.textOffset!)),
        );
        expect(
          tester.getRect(spread),
          tester.getRect(find.byKey(const ValueKey('epub-pager'))),
        );
      }

      expectVisible(.5);

      await engine.goTo(
        EpubReaderLocator(
          spineIndex: 0,
          localProgression: 0.8,
          totalProgression: 0.4,
        ),
      );
      await tester.pumpWidget(viewport());
      await tester.pumpAndSettle();

      expectVisible(.8);
    },
  );

  testWidgets(
    'scroll viewport restores visual offset and publishes scroll progression',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        document(syntheticEpub(longChapter: true)),
        initialLocator: EpubReaderLocator(
          spineIndex: 0,
          localProgression: 0.5,
          totalProgression: 0.25,
        ),
        preferences: const ReaderPreferences(
          layoutMode: ReaderLayoutMode.scroll,
        ),
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 320,
            height: 400,
            child: Builder(builder: engine.buildViewport),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scrollView = tester.widget<ListView>(find.byType(ListView));
      final position = scrollView.controller!.position;
      expect(position.pixels, closeTo(position.maxScrollExtent * 0.5, 1));

      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();

      final locator = await engine.currentLocator() as EpubReaderLocator;
      final expectedLocal = position.pixels / position.maxScrollExtent;
      expect(locator.localProgression, closeTo(expectedLocal, 0.01));
      expect(locator.totalProgression, closeTo(expectedLocal / 3, 0.01));
    },
  );

  testWidgets('scroll viewport publishes the final ballistic progression', (
    tester,
  ) async {
    final engine = testEpubEngine();
    await engine.load(
      document(syntheticEpub(longChapter: true)),
      preferences: const ReaderPreferences(layoutMode: ReaderLayoutMode.scroll),
    );

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 320,
          height: 400,
          child: Builder(builder: engine.buildViewport),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollView = tester.widget<ListView>(find.byType(ListView));
    final position = scrollView.controller!.position;

    await tester.fling(find.byType(ListView), const Offset(0, -300), 1800);
    await tester.pumpAndSettle();

    final locator = await engine.currentLocator() as EpubReaderLocator;
    final expectedLocal = position.pixels / position.maxScrollExtent;
    expect(position.pixels, greaterThan(300));
    expect(locator.localProgression, closeTo(expectedLocal, 0.001));
  });

  testWidgets(
    'total progression stays continuous through the final spine items',
    (tester) async {
      final engine = testEpubEngine();
      await engine.load(
        document(syntheticEpub(longChapter: true)),
        preferences: const ReaderPreferences(
          layoutMode: ReaderLayoutMode.scroll,
        ),
      );
      await pumpReaderCommand(tester, engine.goNext());

      Widget viewport() {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 320,
            height: 400,
            child: Builder(builder: engine.buildViewport),
          ),
        );
      }

      await tester.pumpWidget(viewport());
      await tester.pumpAndSettle();
      final scroll = tester.widget<ListView>(find.byType(ListView)).controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();

      var locator = await engine.currentLocator() as EpubReaderLocator;
      expect(locator.spineIndex, 1);
      expect(locator.localProgression, closeTo(1, 0.001));
      final previousProgress = locator.totalProgression;

      await pumpReaderCommand(tester, engine.goNext());
      locator = await engine.currentLocator() as EpubReaderLocator;
      expect(locator.spineIndex, 2);
      expect(locator.localProgression, 0);
      expect(locator.totalProgression, greaterThanOrEqualTo(previousProgress));
      expect(locator.totalProgression - previousProgress, lessThan(.1));

      await tester.pumpWidget(viewport());
      await tester.pumpAndSettle();
      final last = tester.widget<ListView>(find.byType(ListView)).controller!;
      last.jumpTo(last.position.maxScrollExtent);
      await tester.pumpAndSettle();

      locator = await engine.currentLocator() as EpubReaderLocator;
      expect(locator.localProgression, closeTo(1, 0.001));
      expect(locator.totalProgression, 1);
    },
  );
}

final class TrackingEpubPaginator extends EpubPaginator {
  int clearCount = 0;

  @override
  void clear() {
    clearCount++;
    super.clear();
  }
}

final class FakeBuildContext implements BuildContext {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
