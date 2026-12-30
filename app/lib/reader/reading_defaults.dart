import 'package:flutter/material.dart';
import 'package:papyrus_reader/papyrus_reader.dart';

const readingFonts = [
  'Literata',
  'Merriweather',
  'Noto Serif',
  'Atkinson Hyperlegible',
  'Roboto Mono',
  'OpenDyslexic',
];

String? _readingFont(Object? saved) => switch (saved) {
  'system' || 'sans-serif' => null,
  null || ReaderPreferences.publisherFont => ReaderPreferences.publisherFont,
  'monospace' => 'Roboto Mono',
  'Open Dyslexic' => 'OpenDyslexic',
  String name when readingFonts.contains(name) => name,
  _ => 'Literata',
};

enum ReadingGroup {
  books('Books', 'EPUB, MOBI, AZW3 and TXT', ReaderFormat.epub, 'book_reader_preferences'),
  pdfs('Documents', 'PDF', ReaderFormat.pdf, 'pdf_reader_preferences'),
  comics('Comics', 'CBZ and CBR', ReaderFormat.cbz, 'comic_reader_preferences');

  const ReadingGroup(this.label, this.description, this.sampleFormat, this.storageKey);

  final String label;
  final String description;
  final ReaderFormat sampleFormat;
  final String storageKey;

  static ReadingGroup forFormat(ReaderFormat format) => switch (format) {
    ReaderFormat.pdf => pdfs,
    ReaderFormat.cbz || ReaderFormat.cbr => comics,
    _ => books,
  };

  ReaderPreferences resolve(Map<String, Object?> saved, ColorScheme colors) {
    final background = saved['background'];
    final foreground = saved['foreground'];
    final dark = saved['dark'];
    final custom = this != comics && background is int && foreground is int && dark is bool;
    final columns = ReaderColumnMode.values.where((mode) => mode.name == saved['columns']).firstOrNull;

    final preferences = ReaderPreferences(
      followAppTheme: !custom,
      backgroundColor: custom ? Color(background) : colors.surface,
      foregroundColor: custom ? Color(foreground) : colors.onSurface,
      brightness: custom ? (dark ? Brightness.dark : Brightness.light) : colors.brightness,
      columnMode: columns ?? ReaderColumnMode.single,
      layoutMode: saved['readingMode'] == 'scroll' ? ReaderLayoutMode.scroll : ReaderLayoutMode.paginated,
      pageTurnAnimation: saved['pageTurnAnimation'] != false,
      highlightLinks: this != pdfs || saved['highlightLinks'] != false,
    );

    if (this != books) {
      return preferences;
    }

    double number(String key, double fallback, double min, double max) {
      final value = saved[key];
      return value is num && value.isFinite ? value.clamp(min, max).toDouble() : fallback;
    }

    return preferences.copyWith(
      fontFamily: _readingFont(saved['font']),
      fontSize: number('fontSize', 16, 8, 72),
      lineHeight: number('lineHeight', 1.5, 1, 2.5),
      pageMargins: EdgeInsets.all(number('margin', 24, 0, 64)),
    );
  }

  Map<String, Object?> encode(ReaderPreferences preferences) => {
    'readingMode': preferences.layoutMode.name,
    'columns': preferences.columnMode.name,
    'pageTurnAnimation': preferences.pageTurnAnimation,
    if (this == books) ...{
      'font': preferences.fontFamily ?? 'system',
      'fontSize': preferences.fontSize,
      'lineHeight': preferences.lineHeight,
      'margin': preferences.pageMargins.left,
    },
    if (this == pdfs) 'highlightLinks': preferences.highlightLinks,
    if (this != comics && !preferences.followAppTheme) ...{
      'background': preferences.backgroundColor.toARGB32(),
      'foreground': preferences.foregroundColor.toARGB32(),
      'dark': preferences.brightness == Brightness.dark,
    },
  };
}
