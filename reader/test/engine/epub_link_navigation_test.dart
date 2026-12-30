import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:papyrus_reader/src/engine/epub/epub_links.dart';

import '../support/in_process_epub_worker.dart';
import '../support/synthetic_epub.dart';

ReaderDocument _book({Future<void> Function(Uri)? onOpenLink}) =>
    ReaderDocument(
      id: 'notes',
      format: ReaderFormat.epub,
      onOpenLink: onOpenLink,
      loadBytes: () async => syntheticEpub(
        spineItems: '<itemref idref="chapter1"/><itemref idref="chapter2"/>',
        firstChapterBody:
            '<p>Text <a href="../text/chapter2.xhtml#n%C3%B6te">[1]</a></p>'
            '<p id="later">More text.</p>',
        secondChapterBody: '<p>Notes</p><p id="nöte">Footnote.</p>',
      ),
    );

void main() {
  test(
    'encoded punctuation matches literal punctuation within a path segment',
    () {
      final links = EpubLinks(["text/one.xhtml", "notes/It's%21.xhtml"]);
      expect(links.resolve(0, Uri.parse('../notes/It%27s!.xhtml#n%21')), (
        spine: 1,
        anchor: 'n!',
      ));
      expect(links.resolve(0, Uri.parse('../notes%2FIt%27s!.xhtml')), isNull);
    },
  );

  test(
    'links resolve chapter offsets and history belongs to one book',
    () async {
      final engine = testEpubEngine();
      await engine.load(_book(), preferences: const ReaderPreferences());
      engine.viewportPositionChanged(.25, textOffset: 4);
      final original = engine.locator;

      await engine.followLink('../text/chapter%32.xhtml#n%C3%B6te');
      final footnote = engine.locator;
      expect(footnote.spineIndex, 1);
      expect(footnote.textOffset, 'Notes\n'.length);
      expect(footnote.localProgression, greaterThan(0));

      await engine.returnToPrevious();
      expect(engine.locator, original);
      expect(engine.canReturn, isFalse);
      await engine.goForward();
      expect(engine.locator, footnote);
      await engine.returnToPrevious();

      for (final broken in [
        'missing.xhtml',
        'chapter2.xhtml#absent',
        '#bad%FF',
      ]) {
        await engine.followLink(broken);
        expect(engine.locator, original);
        expect(engine.canGoForward, isTrue);
      }

      await engine.followLink('#later', confirmNavigation: () async => false);
      expect(engine.locator, original);
      await engine.followLink('#later');
      expect(engine.locator.textOffset, 'Text [1]\n'.length);
      expect(engine.canGoForward, isFalse);

      await engine.goNext();
      await engine.returnToPrevious();
      expect(engine.locator, original);
      expect(engine.canReturn, isFalse);

      await engine.load(_book(), preferences: const ReaderPreferences());
      expect(engine.canGoForward, isFalse);
      expect(engine.canReturn, isFalse);
    },
  );

  test('a missing spine file cannot prompt or create history', () async {
    final engine = testEpubEngine();
    await engine.load(
      ReaderDocument(
        id: 'missing',
        format: ReaderFormat.epub,
        loadBytes: () async => syntheticEpub(missingSecondChapter: true),
      ),
      preferences: const ReaderPreferences(),
    );
    final original = engine.locator;
    var prompted = false;

    await engine.followLink(
      'chapter2.xhtml',
      confirmNavigation: () async {
        prompted = true;
        return true;
      },
    );

    expect(prompted, isFalse);
    expect(engine.locator, original);
    expect(engine.canReturn, isFalse);
  });

  test(
    'failed jumps keep both the saved location and forward branch',
    () async {
      final engine = testEpubEngine();
      await engine.load(_book(), preferences: const ReaderPreferences());
      final original = engine.locator;
      await engine.followLink('#later');
      await engine.returnToPrevious();
      engine.prepareLocation = (_, _, _) async =>
          throw StateError('unavailable');

      await expectLater(
        engine.followLink('chapter2.xhtml'),
        throwsA(isA<ReaderException>()),
      );
      expect(engine.locator, original);
      expect(engine.canReturn, isFalse);
      expect(engine.canGoForward, isTrue);

      engine.prepareLocation = null;
      await engine.goToProgress(.9);
      expect(engine.canGoForward, isFalse);
    },
  );

  test('only allowed external links reach the host without moving', () async {
    final engine = testEpubEngine();
    final opened = <Uri>[];
    await engine.load(
      _book(onOpenLink: (uri) async => opened.add(uri)),
      preferences: const ReaderPreferences(),
    );
    final original = engine.locator;

    for (final link in [
      'https://example.org/notes',
      'mailto:author@example.org',
      'https://user@example.org/notes',
      'javascript:alert(1)',
      '//example.org/notes',
      'file:///notes',
    ]) {
      await engine.followLink(link);
    }

    expect(opened.map((uri) => uri.toString()), [
      'https://example.org/notes',
      'mailto:author@example.org',
    ]);
    expect(engine.locator, original);
    expect(engine.canReturn, isFalse);
  });

  test(
    'visiting a final note cannot finish a book, ordinary reading can',
    () async {
      final engine = testEpubEngine();
      await engine.load(_book(), preferences: const ReaderPreferences());

      void reportLastPage() =>
          engine.viewportCoverageChanged(0, engine.contentLength, atEnd: true);

      await engine.followLink('chapter2.xhtml#nöte');
      reportLastPage();
      expect(engine.snapshot.atEnd, isFalse);
      expect(engine.locator.totalProgression, lessThan(1));

      await engine.returnToPrevious();
      await engine.goForward();
      reportLastPage();
      expect(engine.snapshot.atEnd, isFalse);

      await engine.returnToPrevious();
      await engine.goNext();
      reportLastPage();
      expect(engine.snapshot.atEnd, isTrue);
      expect(engine.locator.totalProgression, 1);
    },
  );

  for (final width in [320.0, 900.0]) {
    testWidgets('EPUB uses PDF location controls at width $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final engine = testEpubEngine();
      final saved = <ReaderLocator>[];
      final activities = <ReaderActivityEvent>[];
      var allowNavigation = false;
      final registry = ReaderEngineRegistry([
        ReaderEngineRegistration(
          formats: const {ReaderFormat.epub},
          factory: () => engine,
        ),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: PapyrusReader(
            document: _book(),
            registry: registry,
            confirmNavigation: () async => allowNavigation,
            onLocatorChanged: saved.add,
            onActivity: activities.add,
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final original = engine.locator;
      await pumpReaderCommand(tester, engine.followLink('chapter2.xhtml#nöte'));
      final footnote = engine.locator;
      expect(footnote.spineIndex, 1);
      expect(activities.last.locator, original);
      expect(activities.last.atEnd, isFalse);
      expect(activities.last.coverage, isEmpty);
      expect(activities.last.cause, ReaderNavigationCause.jump);
      await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('reader-content'))),
      );
      await tester.pump(const Duration(milliseconds: 350));

      Future<void> tapLocation(String label) async {
        if (width == 320) {
          await tester.tap(find.byTooltip('More reader actions'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(label));
        } else {
          await tester.tap(find.byTooltip(label));
        }

        await tester.pumpAndSettle();
      }

      await tapLocation('Return to previous location');
      expect(engine.locator, footnote);
      expect(saved.last, original);
      allowNavigation = true;
      await tapLocation('Return to previous location');
      expect(saved.last, original);
      expect(activities.last.locator, original);
      expect(activities.last.cause, ReaderNavigationCause.jump);
      await engine.updatePreferences(engine.preferences.copyWith(fontSize: 24));
      await tester.pumpAndSettle();
      await tapLocation('Go forward to next location');
      expect(engine.locator, footnote);
      expect(saved.last, original);
      expect(activities.last.locator, original);
      expect(activities.last.atEnd, isFalse);
      expect(activities.last.coverage, isEmpty);
      expect(activities.last.cause, ReaderNavigationCause.jump);
    });
  }
}
