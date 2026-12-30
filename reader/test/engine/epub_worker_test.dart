import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:papyrus_reader/src/engine/epub/worker/epub_worker.dart';
import 'package:papyrus_reader/src/engine/epub/worker/epub_worker_factory.dart';
import 'package:papyrus_reader/src/engine/epub/worker/epub_content.dart';

import '../support/synthetic_epub.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('stale TOC links preserve reachable children and spine order', () async {
    final worker = await createEpubWorker();
    addTearDown(worker.dispose);
    final metadata = await worker.open(
      syntheticEpub(firstTarget: 'text/old.xhtml', packageVersion: '1.0'),
    );
    expect(metadata['count'], 3);
    final toc = metadata['toc'] as List;
    expect(toc.map((entry) => entry['index']), [1, 2]);
    expect(toc.first['anchor'], 'part-a');
    expect((await worker.chapter(0))['html'], contains('Chapter One'));
  });

  test(
    'large chapters request bounded local images without embedding them',
    () async {
      final worker = await createEpubWorker();
      addTearDown(worker.dispose);
      final metadata = await worker.open(
        syntheticEpub(
          firstChapterBody:
              '<img src="../images/pixel.png" data-papyrus-image="spoof"/>' *
              100,
          imageBytes: Uint8List(256 * 1024),
        ),
      );
      final chapter = await worker.chapter(0);
      expect(chapter['length'], (metadata['lengths'] as List).first);
      expect(chapter['html'], isNot(contains('base64')));
      final blocks = chapter['blocks'] as List;
      expect(blocks, hasLength(100));
      expect(blocks.last['imagePath'], 'images/pixel.png');
      final response = await worker.request('image', blocks.last['imagePath']);
      expect(response['bytes'], hasLength(256 * 1024));
      await expectLater(
        worker.request('image', 'text/chapter1.xhtml'),
        throwsA(isA<ReaderException>()),
      );
      expect((await worker.chapter(2))['html'], contains('Chapter Three'));
    },
  );

  test(
    'rejects deeply nested chapters without losing access to siblings',
    () async {
      final body = '${'<div>' * 140}Text${'</div>' * 140}';
      expect(() => collectEpubContent(body), throwsFormatException);
      final worker = await createEpubWorker();
      addTearDown(worker.dispose);
      await worker.open(syntheticEpub(firstChapterBody: body));
      await expectLater(worker.chapter(0), throwsA(isA<ReaderException>()));
      expect(
        (await worker.chapter(1))['html'],
        contains('Second chapter body.'),
      );
    },
  );

  test(
    'checks the declared image size before embedding in EPUB chapters',
    () async {
      final bytes = syntheticEpub();
      final data = ByteData.sublistView(bytes);
      // The pixel image is the final entry in this fixture.
      final header = bytes.length - 22 - 'OEBPS/images/pixel.png'.length - 46;
      expect(data.getUint32(header, Endian.little), 0x02014b50);
      data.setUint32(header + 24, 24 * 1024 * 1024, Endian.little);
      final worker = await createEpubWorker();
      addTearDown(worker.dispose);
      await worker.open(bytes);
      await expectLater(worker.chapter(0), throwsA(isA<ReaderException>()));
    },
  );

  test('a non-linear cover does not hide explicitly linear chapters', () async {
    final worker = await createEpubWorker();
    addTearDown(worker.dispose);
    final book = await worker.open(
      syntheticEpub(
        reversedToc: true,
        firstChapterBody: '<img src="../images/pixel.png"/>',
        spineItems: '''
          <itemref idref="chapter1" linear="no"/>
          <itemref idref="chapter2" linear="yes"/>
          <itemref idref="chapter3" linear="yes"/>''',
      ),
    );

    expect(book['count'], 3);
    expect((await worker.chapter(0))['html'], contains('data:image/'));
    expect((await worker.chapter(1))['html'], contains('Second chapter body.'));
    expect((await worker.chapter(2))['html'], contains('Third chapter body.'));
  });

  test(
    'indexes inline page markers and page list links in normalized spine order',
    () async {
      final worker = await createEpubWorker();
      addTearDown(worker.dispose);
      final book = await worker.open(
        syntheticEpub(
          firstChapterBody:
              '<p><span epub:type="pagebreak" title="1"></span>Start'
              '<span role="doc-pagebreak" title="Chapter" aria-label="2"></span>end.</p>',
          secondChapterBody: '<p id="next">Next chapter.</p>',
          pageList:
              '<nav epub:type="page-list"><a href="text/chapter2.xhtml#next" aria-label="Page 3"></a></nav>',
        ),
      );

      expect(book['pages'], [
        [0, 1],
        [5, 2],
        [10, 3],
      ]);
    },
  );

  test('named XHTML anchors do not underline the surrounding book text', () {
    final content = collectEpubContent('<a id="chapter"/><p>Book text</p>');
    final block = (content['blocks'] as List).single as Map;
    expect((block['runs'] as List).single['underline'], isNot(true));
    expect((content['anchors'] as Map)['chapter'], 0);
    final link = collectEpubContent('<p><a href="#chapter">A link</a></p>');
    expect(
      ((link['blocks'] as List).single['runs'] as List).single['underline'],
      isTrue,
    );
  });
  Future<List<String>> listText(String html) async {
    final worker = await createEpubWorker();
    addTearDown(worker.dispose);
    await worker.open(syntheticEpub(firstChapterBody: html));
    final chapter = await worker.chapter(0);
    return (chapter['blocks'] as List)
        .map(
          (block) => (block['runs'] as List)
              .map((run) => run['text'] as String)
              .join(),
        )
        .toList();
  }

  test(
    'native worker only flattens raster wrappers and preserves SVG artwork',
    () async {
      final worker = await createEpubWorker();
      addTearDown(worker.dispose);
      await worker.open(
        syntheticEpub(
          firstChapterBody: '''
<svg id="cover"><title>Raster cover</title><image href="../images/pixel.png" width="100" height="200"/></svg>
<svg id="diagram" viewBox="0 0 100 100"><defs><linearGradient id="gradient"/></defs><path d="M0 0L100 100" fill="url(#gradient)"/><text>Vector label</text></svg>
<svg id="collage"><image href="../images/pixel.png"/><image xlink:href="../images/pixel.png"/></svg>
<svg id="overlay"><image xlink:href="../images/pixel.png"/><text>Overlay label</text><rect width="5" height="10"/></svg>
<svg id="hostile" onload="evil()"><path fill="url(https://evil.example/fill)"/><image href="https://evil.example/tracker"/><image xlink:href="//evil.example/tracker"/><script>evil()</script><foreignObject><p>Unsafe embedded HTML</p></foreignObject><set attributeName="href" to="https://evil.example/tracker"/></svg>
''',
        ),
      );
      final chapter = await worker.chapter(0);
      final document = html_parser.parse(chapter['html'] as String);
      expect(document.querySelector('#cover'), isNull);
      final cover = document.querySelector('img')!;
      expect(cover.attributes['src'], startsWith('data:image/png;base64,'));
      expect(cover.attributes['alt'], 'Raster cover');
      expect(cover.attributes['width'], '100');
      expect(cover.attributes['height'], '200');
      final diagram = document.querySelector('#diagram')!;
      expect(diagram.querySelector('path')!.attributes['d'], 'M0 0L100 100');
      expect(
        diagram.querySelector('path')!.attributes['fill'],
        'url(#gradient)',
      );
      expect(diagram.querySelector('text')!.text, 'Vector label');
      expect(document.querySelectorAll('#collage image'), hasLength(2));
      expect(document.querySelector('#overlay text')!.text, 'Overlay label');
      expect(document.querySelector('#overlay rect'), isNotNull);
      for (final image in document.querySelectorAll('image')) {
        expect(image.attributes['href'], startsWith('data:image/png;base64,'));
        expect(
          image.attributes.keys.map((key) => key.toString()),
          isNot(contains('xlink:href')),
        );
      }
      expect(document.querySelectorAll('#hostile image'), isEmpty);
      expect(
        document.querySelector('#hostile path')!.attributes['fill'],
        isNull,
      );
      expect(document.outerHtml, isNot(contains('evil')));
      expect(document.querySelectorAll('script, foreignObject, set'), isEmpty);
    },
  );

  test('native worker preserves ordered list start and item values', () async {
    expect(
      await listText('''
<ol start="3"><li>Alpha</li><li value="8"><strong>Beta</strong></li><li>Gamma</li></ol>
<ul><li value="4">Unordered</li><li>Another bullet</li></ul>
'''),
      ['3. Alpha', '8. Beta', '9. Gamma', '• Unordered', '• Another bullet'],
    );
  });

  test(
    'native worker keeps nested and separate list counters independent',
    () async {
      expect(
        await listText('''
<ol start="7"><li>Outer<ul><li>Bullet<ol><li>Inner</li><li>Inner next</li></ol></li></ul></li><li>Outer next</li></ol>
<ol><li>New list</li></ol>
'''),
        [
          '7. Outer',
          '• Bullet',
          '1. Inner',
          '2. Inner next',
          '8. Outer next',
          '1. New list',
        ],
      );
    },
  );

  test('native worker preserves reversed and invalid list numbering', () async {
    expect(
      await listText('''
<ol reversed><li>First</li><li value="5">Reset</li><li>Last</li></ol>
<ol reversed start="-1"><li>Negative</li><li>Negative next</li></ol>
<ol start="invalid"><li value="invalid">Fallback</li><li>Fallback next</li></ol>
'''),
      [
        '3. First',
        '5. Reset',
        '4. Last',
        '-1. Negative',
        '-2. Negative next',
        '1. Fallback',
        '2. Fallback next',
      ],
    );
  });

  test(
    'native document worker opens and prepares chapters independently',
    () async {
      final worker = await createEpubWorker();
      addTearDown(worker.dispose);
      final metadata = await worker.open(syntheticEpub());
      expect(metadata['count'], 3);
      final first = await worker.chapter(0);
      expect(first['html'], contains('Chapter One'));
      expect(first['blocks'], isNotEmpty);
      final second = await worker.chapter(1);
      expect(second['html'], contains('Chapter Two'));
      expect(await worker.chapter(0), first);
    },
  );

  test(
    'native worker errors stay typed and disposal rejects requests',
    () async {
      final worker = await createEpubWorker();
      await expectLater(
        worker.open(Uint8List.fromList([1, 2, 3])),
        throwsA(
          isA<ReaderException>().having(
            (e) => e.code,
            'code',
            ReaderErrorCode.invalidDocument,
          ),
        ),
      );
      await expectLater(
        worker.open(syntheticEpub(fixedLayout: true)),
        throwsA(
          isA<ReaderException>().having(
            (e) => e.code,
            'code',
            ReaderErrorCode.unsupportedFixedLayout,
          ),
        ),
      );
      worker.dispose();
      await expectLater(worker.chapter(0), throwsA(isA<ReaderException>()));
    },
  );
}
