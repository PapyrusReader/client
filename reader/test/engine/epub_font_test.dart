import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:papyrus_reader/src/engine/epub/epub_rich_layout.dart';

import '../support/synthetic_epub.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'embedded fonts are measured before pagination and can be overridden',
    () async {
      final root = Platform.environment['FLUTTER_ROOT']!;
      final font = File(
        '$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
      );
      final bytes = syntheticEpub(
        font: font.readAsBytesSync(),
        stylesheet: '''
        @font-face { font-family: "Book Face"; src: url("../fonts/Body.ttf") format("truetype") }
        @font-face { font-family: Broken; src: url("../images/pixel.png") }
        body { font-family: unavailable, "Book Face", serif }
        .missing { font-family: Broken }
      ''',
        firstChapterBody: '''
        <p>iiiiWWWW <em>italics</em></p>
        <p class="missing">Missing</p>
        <p style="font-family: system-ui">No embedded face</p>
      ''',
      );

      final engine = EpubReaderEngine();
      addTearDown(engine.dispose);
      const publisher = ReaderPreferences(
        fontFamily: ReaderPreferences.publisherFont,
      );
      const override = ReaderPreferences(fontFamily: 'Noto Serif');

      await engine.load(
        ReaderDocument(
          id: 'fonts',
          format: ReaderFormat.epub,
          loadBytes: () async => bytes,
        ),
        preferences: override,
      );

      final original = engine.locator;

      final initial = await _paginate(engine, override);
      expect(initial.first.block.families, isEmpty);
      final formatted = await _paginate(engine, publisher);
      final span = formatted.first.block.span(publisher);
      final runs = span.children!.cast<TextSpan>();
      final family = runs.first.style!.fontFamily;
      expect(family, startsWith('PapyrusEpub-'));
      expect(runs.first.style!.fontFamilyFallback, ['Literata']);
      expect(runs.last.style!.fontFamily, family);
      expect(runs.last.style!.fontStyle, FontStyle.italic);
      expect(span.toPlainText(), 'iiiiWWWW italics');

      for (final fragment in formatted.skip(1)) {
        final fallback = fragment.block.span(publisher);
        expect(fallback.style!.fontFamily, 'Literata');
        final run = (fallback.children!.single as TextSpan).style!;
        expect(run.fontFamily, isNull);
        // Setting a fallback list alone resets Flutter's inherited typeface.
        expect(run.fontFamilyFallback, isNull);
      }

      final restored = (await _paginate(
        engine,
        override,
      )).first.block.span(override);
      expect(restored.style!.fontFamily, 'Noto Serif');
      expect((restored.children!.first as TextSpan).style!.fontFamily, isNull);
      expect(engine.locator, original);
    },
  );
}

Future<List<EpubPageFragment>> _paginate(
  EpubReaderEngine engine,
  ReaderPreferences preferences,
) async {
  await engine.updatePreferences(preferences);

  final pages = await layoutEpubChapter(
    engine.blocks,
    contentSize: const Size(600, 500),
    preferences: engine.preferences,
    textScaler: TextScaler.noScaling,
    direction: TextDirection.ltr,
    cancelled: () => false,
  );

  return pages.single.fragments;
}
