import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/reader/reader_book_adapter.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_helpers.dart';

void main() {
  group('ReaderBookAdapter', () {
    test('saved locations preserve anchors and reject missing or mismatched EPUB positions', () {
      final epub = buildTestBook(fileFormat: BookFormat.epub);
      final pdf = buildTestBook(fileFormat: BookFormat.pdf, pageCount: 100);
      final locator = EpubReaderLocator(spineIndex: 3, textOffset: 456, localProgression: .25, totalProgression: .4);
      expect(ReaderBookAdapter.decodeLocation(epub, jsonEncode(locator.toJson())), locator);
      expect(() => ReaderBookAdapter.decodeLocation(pdf, jsonEncode(locator.toJson())), throwsFormatException);
      expect(() => ReaderBookAdapter.decodeLocation(epub, '[]'), throwsFormatException);
      expect(() => ReaderBookAdapter.decodeLocation(epub, '{broken'), throwsFormatException);
      expect(() => ReaderBookAdapter.savedLocator(epub, pageNumber: 20), throwsFormatException);
      final page = ReaderBookAdapter.savedLocator(pdf, pageNumber: 20) as PdfReaderLocator;
      expect(page.pageIndex, 19);
      expect(page.pageOffset, 0);
    });

    test('maps all importable formats', () {
      expect(ReaderBookAdapter.formatFor(BookFormat.epub), ReaderFormat.epub);
      expect(ReaderBookAdapter.formatFor(BookFormat.pdf), ReaderFormat.pdf);
      for (final format in BookFormat.values) {
        expect(ReaderBookAdapter.formatFor(format)?.name, format.name);
        final book = buildTestBook(fileFormat: format, pageCount: 10);
        final locator = ReaderBookAdapter.formatFor(format)!.isReflowable
            ? EpubReaderLocator(spineIndex: 0, textOffset: 20, localProgression: .2, totalProgression: .2)
            : PdfReaderLocator(pageIndex: 2, pageOffset: .1, totalProgression: .2);
        expect(ReaderBookAdapter.decodeLocation(book, jsonEncode(locator.toJson())), locator);
        expect(
          ReaderBookAdapter.restoreLocator(
            book.copyWith(
              customMetadata: {
                ReaderBookAdapter.locatorMetadataKey: locator.toJson(),
              },
            ),
          ),
          locator,
        );
      }
      expect(ReaderBookAdapter.formatFor(null), isNull);
    });

    test('restores a versioned locator from book metadata', () {
      final book = buildTestBook(
        customMetadata: {
          ReaderBookAdapter.locatorMetadataKey: {
            'version': 1,
            'type': 'epub',
            'spineIndex': 2,
            'localProgression': 0.25,
            'totalProgression': 0.4,
          },
        },
      );

      expect(
        ReaderBookAdapter.restoreLocator(book),
        EpubReaderLocator(spineIndex: 2, localProgression: 0.25, totalProgression: 0.4),
      );
    });

    test('ignores malformed locator metadata', () {
      final book = buildTestBook(
        customMetadata: {
          ReaderBookAdapter.locatorMetadataKey: {'version': 99},
        },
      );

      expect(ReaderBookAdapter.restoreLocator(book), isNull);
    });

    test('ignores a locator for a different book format', () {
      final book = buildTestBook(
        fileFormat: BookFormat.pdf,
        customMetadata: {
          ReaderBookAdapter.locatorMetadataKey: {
            'version': 1,
            'type': 'epub',
            'spineIndex': 0,
            'localProgression': 0.1,
            'totalProgression': 0.1,
          },
        },
      );

      expect(ReaderBookAdapter.restoreLocator(book), isNull);
    });

    test('persists the full locator and client summary fields', () {
      final now = DateTime.utc(2026, 7, 27, 12);
      final book = buildTestBook(fileFormat: BookFormat.pdf, customMetadata: {'source': 'import'});
      final locator = PdfReaderLocator(pageIndex: 4, pageOffset: 0.2, totalProgression: 0.35);
      final updated = ReaderBookAdapter.applyLocator(book, locator, now: now);
      expect(updated.customMetadata?['source'], 'import');
      expect(updated.customMetadata?[ReaderBookAdapter.locatorMetadataKey], locator.toJson());
      expect(updated.currentPage, 5);
      expect(updated.currentPosition, 0.35);
      expect(updated.readingStatus, LibraryReadingStatus.inProgress);
      expect(updated.lastReadAt, now);
      expect(updated.startedAt, now);
    });

    test('maps application reading defaults and active colors', () async {
      SharedPreferences.setMockInitialValues({
        'default_font': 'Georgia',
        'default_font_size': 20.0,
        'line_spacing': 'relaxed',
        'margins': 'large',
        'reading_mode': 'scroll',
        'page_turn_animation': false,
      });

      final provider = PreferencesProvider(await SharedPreferences.getInstance());
      final colors = ColorScheme.fromSeed(seedColor: Colors.deepPurple, brightness: Brightness.dark);
      final preferences = provider.readerPreferences(ReaderFormat.epub, colors);
      expect(preferences.fontFamily, 'Literata');
      expect(preferences.fontSize, 20);
      expect(preferences.lineHeight, 1.75);
      expect(preferences.pageMargins, const EdgeInsets.all(40));
      expect(preferences.layoutMode, ReaderLayoutMode.scroll);
      expect(preferences.pageTurnAnimation, isFalse);
      expect(preferences.backgroundColor, colors.surface);
      expect(preferences.foregroundColor, colors.onSurface);
      expect(preferences.brightness, Brightness.dark);
    });

    test('PDF settings survive reopening without changing EPUB defaults', () async {
      SharedPreferences.setMockInitialValues({'reading_mode': 'paginated'});
      final provider = PreferencesProvider(await SharedPreferences.getInstance());
      const changed = ReaderPreferences(
        highlightLinks: false,
        columnMode: ReaderColumnMode.double,
        layoutMode: ReaderLayoutMode.scroll,
        brightness: Brightness.dark,
        backgroundColor: Color(0xff151719),
        foregroundColor: Color(0xffece7de),
      );
      provider.saveReaderPreferences(ReaderFormat.pdf, changed);
      final reopened = PreferencesProvider(await SharedPreferences.getInstance());
      final colors = ColorScheme.fromSeed(seedColor: Colors.green);
      final restored = reopened.readerPreferences(ReaderFormat.pdf, colors);
      expect(restored.highlightLinks, isFalse);
      expect(reopened.readerPreferences(ReaderFormat.epub, colors).highlightLinks, isTrue);
      expect(restored.columnMode, changed.columnMode);
      expect(restored.layoutMode, changed.layoutMode);
      expect(restored.brightness, changed.brightness);
      expect(restored.backgroundColor, changed.backgroundColor);
      expect(restored.foregroundColor, changed.foregroundColor);
      expect(reopened.readerPreferences(ReaderFormat.epub, colors).layoutMode, ReaderLayoutMode.paginated);
    });

    test('PDF view state remains isolated by server, user and book', () async {
      SharedPreferences.setMockInitialValues({});
      final provider = PreferencesProvider(await SharedPreferences.getInstance());
      final view = PdfViewState(
        pageIndex: 2,
        zoom: 1.37,
        centerX: .4,
        centerY: .6,
        fitMode: PdfFitMode.custom,
      ).toJson();
      await provider.savePdfView('server-a/user-a', 'book', view);
      final reopened = PreferencesProvider(await SharedPreferences.getInstance());
      expect(reopened.pdfView('server-a/user-a', 'book'), view);
      expect(reopened.pdfView('server-a/user-b', 'book'), isEmpty);
      expect(reopened.pdfView('server-b/user-a', 'book'), isEmpty);
      expect(reopened.pdfView('guest', 'book'), isEmpty);
      expect(reopened.pdfView('server-a/user-a', 'another-book'), isEmpty);
    });

    test('keeps an explicit Literata choice when migrating older book settings', () async {
      SharedPreferences.setMockInitialValues({
        'book_reader_preferences': jsonEncode({'font': 'Literata'}),
        'default_font': 'sans-serif',
      });
      final provider = PreferencesProvider(await SharedPreferences.getInstance());
      final preferences = provider.readerPreferences(ReaderFormat.epub, const ColorScheme.light());
      expect(preferences.fontFamily, 'Literata');
    });

    test('persists reader setting changes as application defaults', () async {
      SharedPreferences.setMockInitialValues({});
      final provider = PreferencesProvider(await SharedPreferences.getInstance());

      const readerPreferences = ReaderPreferences(
        fontFamily: 'Atkinson Hyperlegible',
        fontSize: 22,
        lineHeight: 1.8,
        pageMargins: EdgeInsets.all(42),
        layoutMode: ReaderLayoutMode.scroll,
        pageTurnAnimation: false,
      );

      provider.saveReaderPreferences(ReaderFormat.mobi, readerPreferences);
      final storage = await SharedPreferences.getInstance();
      await storage.reload();
      final reopened = PreferencesProvider(storage);
      final colors = ColorScheme.fromSeed(seedColor: Colors.purple);

      for (final format in ReaderFormat.values.where((format) => format.isReflowable)) {
        expect(reopened.readerPreferences(format, colors), readerPreferences);
      }

      final system = readerPreferences.copyWith(fontFamily: null, columnMode: ReaderColumnMode.double);
      reopened.saveReaderPreferences(ReaderFormat.txt, system);
      await storage.reload();
      expect(PreferencesProvider(storage).readerPreferences(ReaderFormat.epub, colors), system);
    });

    test('comics inherit legacy mode once and remain independent of PDFs and books', () async {
      SharedPreferences.setMockInitialValues({
        'default_font': 'sans-serif',
        'reading_mode': 'scroll',
        'page_turn_animation': false,
        'pdf_reader_preferences': jsonEncode({'highlightLinks': false, 'columns': 'double'}),
      });
      final storage = await SharedPreferences.getInstance();
      final provider = PreferencesProvider(storage);
      final colors = ColorScheme.fromSeed(seedColor: Colors.purple);
      final books = provider.readerPreferences(ReaderFormat.epub, colors);
      expect(books.fontFamily, isNull);
      provider.saveReaderPreferences(ReaderFormat.epub, books.copyWith(layoutMode: ReaderLayoutMode.paginated));
      final comics = provider.readerPreferences(ReaderFormat.cbz, colors);
      expect(comics.layoutMode, ReaderLayoutMode.scroll);
      expect(comics.pageTurnAnimation, isFalse);
      final changed = comics.copyWith(columnMode: ReaderColumnMode.automatic, pageTurnAnimation: true);
      provider.saveReaderPreferences(ReaderFormat.cbz, changed);
      await storage.reload();
      expect(provider.readerPreferences(ReaderFormat.cbr, colors), changed);
      expect(provider.readerPreferences(ReaderFormat.azw3, colors).columnMode, ReaderColumnMode.single);
      final pdf = provider.readerPreferences(ReaderFormat.pdf, colors);
      expect(pdf.highlightLinks, isFalse);
      expect(pdf.columnMode, ReaderColumnMode.double);
      expect(pdf.pageTurnAnimation, isFalse);
    });

    test('following the app theme survives unrelated edits without freezing its colors', () async {
      SharedPreferences.setMockInitialValues({});
      final provider = PreferencesProvider(await SharedPreferences.getInstance());
      const light = ColorScheme.light();
      const dark = ColorScheme.dark();
      final initial = provider.readerPreferences(ReaderFormat.epub, light);
      expect(initial.usesPublisherFont, isTrue);
      expect(initial.baseFontFamily, 'Literata');
      provider.saveReaderPreferences(ReaderFormat.epub, initial.copyWith(fontSize: 24));
      final updated = provider.readerPreferences(ReaderFormat.epub, dark);
      expect(updated.backgroundColor, dark.surface);
      expect(updated.foregroundColor, dark.onSurface);
      expect(updated.usesPublisherFont, isTrue);
      expect(updated.fontSize, 24);
    });
  });
}
