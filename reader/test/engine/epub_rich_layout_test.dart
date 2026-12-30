import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as raster;
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:papyrus_reader/src/engine/epub/epub_rich_layout.dart';
import 'package:papyrus_reader/src/engine/epub/worker/epub_content.dart';
import 'package:papyrus_reader/src/engine/epub/worker/epub_worker.dart';

import '../support/in_process_epub_worker.dart';
import '../support/synthetic_epub.dart';

void main() {
  test('links can reference a document body and rules survive in cells', () {
    final chapter = collectEpubContent(
      '<body id="here"><table><tr><td><hr width="40%"/></td><td><hr/></td></tr></table></body>',
    );
    expect((chapter['anchors'] as Map)['here'], 0);
    final row = (chapter['blocks'] as List).single;
    expect(row['length'], 0);
    final cells = row['style']['cells'] as List;
    expect(cells[0]['blocks'].single['style']['width'], '40%');
    expect(cells[1]['blocks'].single['kind'], 'hr');
  });

  testWidgets(
    'scene artwork stays local and missing art falls back to a thin rule',
    (tester) async {
      final worker = InProcessEpubWorker();
      addTearDown(worker.dispose);
      final image = raster.encodePng(raster.Image(width: 60, height: 12));
      final metadata = await worker.open(
        syntheticEpub(
          imageBytes: image,
          stylesheet: '''
          hr { border: none; height: 1em }
          hr.transition { background: url('../images/pixel.png') no-repeat center }
          hr.missing { background-image: url(../images/missing.png) }
          hr.remote { background: url(https://example.com/images/pixel.png) }
          .hidden { display: none }
        ''',
          firstChapterBody: '''
          <p>A</p><hr class="transition"/><hr class="missing"/><hr class="remote"/><hr/>
          <hr style="background-image:url('../images/pixel.png')"/>
          <div class="hidden"><hr class="transition"/></div>
          <div hidden><hr class="transition"/></div>
          <div style="visibility:hidden"><hr class="transition"/></div><p id="b">B</p>
        ''',
        ),
      );
      final chapter = await worker.chapter(0);
      final blocks = EpubContentBlocks(chapter['blocks'] as List);
      expect(blocks.map((block) => block.kind), [
        'p',
        'hr',
        'hr',
        'hr',
        'hr',
        'p',
      ]);
      expect(chapter['html'], isNot(contains('url(')));
      expect(blocks[4].imagePath, 'images/pixel.png');
      expect(blocks[1].imagePath, 'images/pixel.png');
      expect((chapter['anchors'] as Map)['b'], 2);
      expect(chapter['length'], (metadata['lengths'] as List).first);

      const preferences = ReaderPreferences();
      final pages = (await tester.runAsync(
        () => layoutEpubChapter(
          blocks,
          contentSize: const Size(400, 600),
          preferences: preferences,
          textScaler: TextScaler.noScaling,
          direction: TextDirection.ltr,
          cancelled: () => false,
        ),
      ))!;
      final fragments = pages.single.fragments;

      for (final fallback in fragments.skip(2).take(2)) {
        expect(fallback.block.imagePath, isNull);
        expect(fallback.height - fallback.padding.vertical, 1);
      }

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: buildEpubFragment(fragments[1], preferences, worker: worker),
          ),
        ),
      );
      await tester.pump();
      final artwork = tester.widget<Image>(find.byType(Image));
      expect((artwork.image as MemoryImage).bytes, image);
    },
  );

  test('scene rules preserve inline whitespace and paragraph separators', () {
    for (final body in ['A<hr/> B<p id="b">B</p>', 'A<hr/><p id="b">B</p>']) {
      final original = collectEpubContent(body.replaceAll('<hr/>', ''));
      final split = collectEpubContent(body);
      expect(split['length'], original['length']);
      expect(split['anchors'], original['anchors']);
    }
  });

  testWidgets('scene rules use the column width and leave offsets unchanged', (
    tester,
  ) async {
    final worker = InProcessEpubWorker();
    addTearDown(worker.dispose);
    final metadata = await worker.open(
      syntheticEpub(
        firstChapterBody:
            '<p>A</p><hr style="width: 45%"/><hr style="display:none"/><hr style="height:0;border:0"/><p id="b">B</p>',
      ),
    );
    final chapter = await worker.chapter(0);
    final blocks = EpubContentBlocks(chapter['blocks'] as List);
    expect((chapter['anchors'] as Map)['b'], 2);
    expect(chapter['length'], (metadata['lengths'] as List).first);
    expect(blocks.map((b) => b.kind), ['p', 'hr', 'p']);
    final pages = (await tester.runAsync(
      () => layoutEpubChapter(
        blocks,
        contentSize: const Size(400, 600),
        preferences: const ReaderPreferences(),
        textScaler: TextScaler.noScaling,
        direction: TextDirection.ltr,
        cancelled: () => false,
      ),
    ))!;
    final line = pages.single.fragments[1];
    expect(line.padding.horizontal, closeTo(220, .1));
    expect(line.height, greaterThan(0));
  });

  test('saved text offsets highlight the same text across page fragments', () {
    final block = EpubContentBlock({
      'kind': 'p',
      'offset': 20,
      'length': 16,
      'runs': [
        {'text': 'Repeated passage'},
      ],
    });
    final selection = ReaderSelection(
      text: 'passage',
      start: EpubReaderLocator(
        spineIndex: 0,
        textOffset: 29,
        localProgression: 0,
        totalProgression: 0,
      ),
      end: EpubReaderLocator(
        spineIndex: 0,
        textOffset: 36,
        localProgression: 1,
        totalProgression: 1,
      ),
    );
    final highlight = ReaderHighlight(
      id: 'saved',
      selection: ReaderSelection.fromJson(selection.toJson()),
      color: const Color(0xffffff00),
    );
    final full = block.span(const ReaderPreferences(), highlights: [highlight]);
    expect(full.toPlainText(), 'Repeated passage');
    expect((full.children!.last as TextSpan).text, 'passage');
    expect((full.children!.last as TextSpan).style!.backgroundColor, isNotNull);
    final fragment = block.span(
      const ReaderPreferences(fontSize: 28),
      start: 12,
      end: 16,
      highlights: [highlight],
    );
    expect(fragment.toPlainText(), 'sage');
    expect(
      (fragment.children!.single as TextSpan).style!.backgroundColor,
      isNotNull,
    );
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  test('an empty XHTML title leaves body text and anchors readable', () {
    final content = collectEpubContent('''
      <html><head><title xml:lang="en" /></head>
      <body><p id="one">Opening</p><p id="two">Next</p></body></html>
    ''');
    expect(content['anchors'], {'one': 0, 'two': 8});
    expect(content['length'], 13);
    expect((content['blocks'] as List), hasLength(2));
  });

  test(
    'relative indents, nested image widths and forced pages reflow together',
    () async {
      final bytes = syntheticEpub(
        stylesheet: '''
        .badge { margin: 0 93% 0 0 }
        img { width: 100%; height: auto }
        .divider { page-break-before: always }
        h2 { margin: 15% 0; break-after: page }
        p { text-indent: 6.6%; margin: 0 }
      ''',
        firstChapterBody: '''
        <div class="badge"><img src="../images/pixel.png" width="2" height="1"/></div>
        <p class="divider"></p>
        <h2>One</h2>
        <p id="start">Text</p>
        <p style="break-before: page">Next</p>
        <p class="divider"></p>
      ''',
      );
      final worker = InProcessEpubWorker();
      addTearDown(worker.dispose);
      final metadata = await worker.open(bytes);
      final chapter = await worker.chapter(0);
      final blocks = EpubContentBlocks(chapter['blocks'] as List);
      expect(chapter['length'], (metadata['lengths'] as List).first);
      expect((chapter['anchors'] as Map)['start'], 6);

      Future<List<EpubRichPage>> layout(double width, ReaderLayoutMode mode) =>
          layoutEpubChapter(
            blocks,
            contentSize: Size(width, 600),
            preferences: ReaderPreferences(fontSize: 16, layoutMode: mode),
            textScaler: const TextScaler.linear(1.25),
            direction: TextDirection.ltr,
            cancelled: () => false,
          );

      for (final width in [300.0, 500.0]) {
        final pages = await layout(width, ReaderLayoutMode.paginated);
        expect(pages.map((page) => page.offset), [0, 2, 6, 11]);
        final image = pages.first.fragments.single;
        expect(image.padding.right, closeTo(width * .93, .01));
        expect(image.height, closeTo(width * .07 / 2, .01));
        final heading = pages[1].fragments.single;
        expect(heading.padding.top, closeTo(width * .15, .01));
        expect(heading.bottom, closeTo(width * .15, .01));
        expect(
          pages.last.fragments.single.indent * 1.25,
          closeTo(width * .066, .01),
        );
      }

      expect(await layout(300, ReaderLayoutMode.scroll), hasLength(1));
    },
  );

  testWidgets('publisher styles reflow without changing text offsets', (
    tester,
  ) async {
    final paragraph = 'Words wrap onto the next line. ' * 25;
    final bytes = syntheticEpub(
      stylesheet: '''
        body { font-size: 125% }
        .chapter { text-align: center; font-size: 1.2em; font-style: italic; margin: 1em 0 2em }
        p { text-align: left; font-size: .8em; margin: 0 }
        p.story { text-indent: 1em }
        .item { margin: 0 0 .8em 3em }
      ''',
      firstChapterBody:
          '''
        <style>.chapter { text-decoration: underline }</style>
        <p class="chapter">One</p>
        <p class="item"><a href="#start">Start</a></p>
        <p id="start" class="story" style="text-indent: 0">Opening</p>
        <p class="story"><span style="font-weight: bold">Next</span> $paragraph</p>
      ''',
    );

    final worker = InProcessEpubWorker();
    addTearDown(worker.dispose);
    final metadata = await worker.open(bytes);
    final chapter = await worker.chapter(0);
    expect(chapter['length'], (metadata['lengths'] as List).first);
    expect(chapter['html'], isNot(contains('stylesheet')));
    expect(chapter['html'], isNot(contains('<style')));
    expect((chapter['anchors'] as Map)['start'], 'One\nStart\n'.length);
    final blocks = EpubContentBlocks(chapter['blocks'] as List);
    const preferences = ReaderPreferences(fontSize: 16);
    const scaler = TextScaler.linear(1.25);
    final heading = blocks.first;
    final title = heading.span(preferences);
    final emphasis = (title.children!.single as TextSpan).style!;
    expect(heading.alignment, TextAlign.center);
    expect(title.style!.fontSize, 24);
    expect(emphasis.fontStyle, FontStyle.italic);
    expect(emphasis.decoration!.contains(TextDecoration.underline), isTrue);
    expect(blocks.last.span(preferences).toPlainText(), 'Next $paragraph');

    final pages = (await tester.runAsync(
      () => layoutEpubChapter(
        blocks,
        contentSize: const Size(300, 240),
        preferences: preferences,
        textScaler: scaler,
        direction: TextDirection.ltr,
        cancelled: () => false,
      ),
    ))!;

    final fragments = pages.expand((page) => page.fragments).toList();
    expect(fragments.first.padding.top, 30);
    expect(fragments.first.spacing(preferences), 60);
    expect(fragments[1].padding.left, 60);
    expect(fragments[2].indent, 0);
    expect(fragments[2].spacing(preferences), 0);
    expect(fragments[3].indent, 16);
    expect(fragments.skip(4).map((part) => part.indent), everyElement(0));
    expect(fragments.last.end, blocks.last.length);
    final first = fragments[3];
    expect(first.end, fragments[4].start);

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: scaler),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 300,
              child: buildEpubFragment(first, preferences),
            ),
          ),
        ),
      ),
    );

    final state = tester.state<EpubSelectionFragmentState>(
      find.byType(EpubSelectionFragment),
    );
    expect(state.rectangles(0, 1).first.left, closeTo(20, .5));
    expect(tester.getSize(find.byType(Text)).height, closeTo(first.height, 1));
  });

  testWidgets('measured fragments match the rendered Material reader text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final content = collectEpubContent(
      List.generate(
        25,
        (index) =>
            '<p>Passage $index. Reading should feel calm on a small phone and a wide desktop. '
            'A page turn keeps its place, while <em>emphasis</em> and <strong>meaning</strong> '
            'remain part of the story. Resize the window or change the typeface to try reflow.</p>',
      ).join(),
    );
    final blocks = [
      for (final json in content['blocks'] as List)
        EpubContentBlock(Map<String, Object?>.from(json as Map)),
    ];
    const preferences = ReaderPreferences();
    final pages = (await tester.runAsync(
      () => layoutEpubChapter(
        blocks,
        contentSize: const Size(592, 662),
        preferences: preferences,
        textScaler: TextScaler.noScaling,
        direction: TextDirection.ltr,
        cancelled: () => false,
      ),
    ))!;
    for (final page in pages) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 592,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final fragment in page.fragments)
                      Padding(
                        padding: EdgeInsets.only(
                          bottom: fragment.spacing(preferences),
                        ),
                        child: buildEpubFragment(fragment, preferences),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final textWidgets = find.byType(Text);
      var height = 0.0;
      for (var i = 0; i < page.fragments.length; i++) {
        final rendered = tester.getSize(textWidgets.at(i)).height;
        expect(rendered, closeTo(page.fragments[i].height, 1));
        height += rendered + page.fragments[i].spacing(preferences);
      }
      expect(height, lessThanOrEqualTo(663));
    }
  });

  test('split hard breaks fit the page at the rendered line height', () async {
    final content = collectEpubContent(
      '<p>Before</p><p>${List.filled(18, 'Glyphs').join('<br/>')}</p>',
    );

    final blocks = EpubContentBlocks(content['blocks'] as List);
    const size = Size(280, 150);
    const preferences = ReaderPreferences();
    final pages = await layoutEpubChapter(
      blocks,
      contentSize: size,
      preferences: preferences,
      textScaler: TextScaler.noScaling,
      direction: TextDirection.ltr,
      cancelled: () => false,
    );

    final rendered = StringBuffer();

    for (final page in pages) {
      var used = 0.0;

      for (final fragment in page.fragments) {
        final span = fragment.block.span(
          preferences,
          start: fragment.start,
          end: fragment.end,
        );

        final painter = TextPainter(
          text: span,
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: size.width);

        used += painter.height + fragment.spacing(preferences);
        rendered.write(span.toPlainText());
        painter.dispose();
      }

      expect(used, lessThanOrEqualTo(size.height));
    }

    expect(
      rendered.toString(),
      blocks.map((block) => block.span(preferences).toPlainText()).join(),
    );
  });

  test(
    'long rich paragraphs preserve every character across page boundaries',
    () async {
      final paragraph = List.filled(
        250,
        'A👩🏽‍🚀 café 中文 line of text. ',
      ).join();
      final content = collectEpubContent('<p><strong>$paragraph</strong></p>');
      final blocks = [
        for (final json in content['blocks'] as List)
          EpubContentBlock(Map<String, Object?>.from(json as Map)),
      ];
      final pages = await layoutEpubChapter(
        blocks,
        contentSize: const Size(260, 310),
        preferences: const ReaderPreferences(),
        textScaler: TextScaler.noScaling,
        direction: TextDirection.ltr,
        cancelled: () => false,
      );
      expect(pages.length, greaterThan(3));
      final rendered = pages
          .expand((page) => page.fragments)
          .map(
            (f) => f.block
                .span(const ReaderPreferences(), start: f.start, end: f.end)
                .toPlainText(),
          )
          .join();
      expect(rendered, paragraph);
      for (final page in pages) {
        var used = 0.0;
        for (final fragment in page.fragments) {
          final painter = TextPainter(
            text: fragment.block.span(
              const ReaderPreferences(),
              start: fragment.start,
              end: fragment.end,
            ),
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: 260);
          used += painter.height + fragment.spacing(const ReaderPreferences());
          painter.dispose();
        }
        expect(
          used,
          lessThanOrEqualTo(311),
          reason: 'Rendered content must fit its page',
        );
      }
    },
  );

  test(
    'content offsets and styles survive reflow and anchored navigation',
    () async {
      final content = collectEpubContent(
        '<h1>Heading</h1><p>Before <em id="target">italic</em> <strong>bold</strong></p>',
      );
      final blocks = [
        for (final json in content['blocks'] as List)
          EpubContentBlock(Map<String, Object?>.from(json as Map)),
      ];
      expect((content['anchors'] as Map)['target'], 15);
      final paragraph = blocks.last.span(const ReaderPreferences());
      expect(
        paragraph.children!.whereType<TextSpan>().any(
          (s) => s.style?.fontStyle == FontStyle.italic,
        ),
        isTrue,
      );
      expect(
        paragraph.children!.whereType<TextSpan>().any(
          (s) => s.style?.fontWeight == FontWeight.bold,
        ),
        isTrue,
      );
      final locator = EpubReaderLocator(
        spineIndex: 0,
        localProgression: .3,
        totalProgression: .1,
        textOffset: 15,
        anchor: 'target',
      );
      expect(ReaderLocator.fromJson(locator.toJson()), locator);
    },
  );
}
