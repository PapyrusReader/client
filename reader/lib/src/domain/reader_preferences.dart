import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'reader_types.dart';

const Object _unsetFontFamily = Object();

final class ReaderPreferences {
  const ReaderPreferences({
    this.fontFamily,
    this.fontSize = 18,
    this.lineHeight = 1.5,
    this.letterSpacing = 0,
    this.paragraphSpacing = 8,
    this.pageMargins = const EdgeInsets.all(24),
    this.backgroundColor = const Color(0xffffffff),
    this.foregroundColor = const Color(0xff1b1b1b),
    this.followAppTheme = false,
    this.brightness = Brightness.light,
    this.layoutMode = ReaderLayoutMode.paginated,
    this.columnMode = ReaderColumnMode.single,
    this.pageTurnAnimation = true,
    this.highlightLinks = true,
  }) : assert(fontSize > 0),
       assert(lineHeight > 0),
       assert(paragraphSpacing >= 0);

  /// A typeface preference, never passed to Flutter as a font family name.
  static const publisherFont = 'publisher';

  final String? fontFamily;
  bool get usesPublisherFont => fontFamily == publisherFont;
  String? get baseFontFamily => usesPublisherFont ? 'Literata' : fontFamily;

  final double fontSize;
  final double lineHeight;
  final double letterSpacing;
  final double paragraphSpacing;
  final EdgeInsets pageMargins;
  final Color backgroundColor;
  final Color foregroundColor;
  final bool followAppTheme;
  final Brightness brightness;
  final ReaderLayoutMode layoutMode;
  final ReaderColumnMode columnMode;
  final bool pageTurnAnimation;
  final bool highlightLinks;

  bool facingPages(ReaderFormat format, double width) => switch (columnMode) {
    ReaderColumnMode.double =>
      format == ReaderFormat.cbz || format == ReaderFormat.cbr || width >= 600,
    ReaderColumnMode.single => false,
    ReaderColumnMode.automatic => width >= 1000,
  };

  ({int columns, double width, Size contentSize}) textLayout(
    Size size,
    TextScaler scaler,
  ) {
    final spread =
        size.width >= 900 &&
        size.height >= 240 &&
        scaler.scale(1) <= 1.8 &&
        layoutMode == ReaderLayoutMode.paginated &&
        columnMode != ReaderColumnMode.single;
    final columns = spread ? 2 : 1;
    final width = math.min(size.width, spread ? 1400.0 : 800.0);

    return (
      columns: columns,
      width: width,
      contentSize: Size(
        math.max(1, width / columns - pageMargins.horizontal),
        math.max(1, size.height - pageMargins.vertical),
      ),
    );
  }

  ReaderPreferences copyWith({
    Object? fontFamily = _unsetFontFamily,
    double? fontSize,
    double? lineHeight,
    double? letterSpacing,
    double? paragraphSpacing,
    EdgeInsets? pageMargins,
    Color? backgroundColor,
    Color? foregroundColor,
    bool? followAppTheme,
    Brightness? brightness,
    ReaderLayoutMode? layoutMode,
    ReaderColumnMode? columnMode,
    bool? pageTurnAnimation,
    bool? highlightLinks,
  }) {
    return ReaderPreferences(
      fontFamily: identical(fontFamily, _unsetFontFamily)
          ? this.fontFamily
          : fontFamily as String?,
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      letterSpacing: letterSpacing ?? this.letterSpacing,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      pageMargins: pageMargins ?? this.pageMargins,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      foregroundColor: foregroundColor ?? this.foregroundColor,
      followAppTheme: followAppTheme ?? this.followAppTheme,
      brightness: brightness ?? this.brightness,
      layoutMode: layoutMode ?? this.layoutMode,
      columnMode: columnMode ?? this.columnMode,
      pageTurnAnimation: pageTurnAnimation ?? this.pageTurnAnimation,
      highlightLinks: highlightLinks ?? this.highlightLinks,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderPreferences &&
          fontFamily == other.fontFamily &&
          fontSize == other.fontSize &&
          lineHeight == other.lineHeight &&
          letterSpacing == other.letterSpacing &&
          paragraphSpacing == other.paragraphSpacing &&
          pageMargins == other.pageMargins &&
          backgroundColor == other.backgroundColor &&
          foregroundColor == other.foregroundColor &&
          followAppTheme == other.followAppTheme &&
          brightness == other.brightness &&
          layoutMode == other.layoutMode &&
          columnMode == other.columnMode &&
          pageTurnAnimation == other.pageTurnAnimation &&
          highlightLinks == other.highlightLinks;

  @override
  int get hashCode => Object.hash(
    fontFamily,
    fontSize,
    lineHeight,
    letterSpacing,
    paragraphSpacing,
    pageMargins,
    backgroundColor,
    foregroundColor,
    followAppTheme,
    brightness,
    layoutMode,
    columnMode,
    pageTurnAnimation,
    highlightLinks,
  );
}
