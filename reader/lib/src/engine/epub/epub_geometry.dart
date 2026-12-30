import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// CSS margins and paragraph indents use the containing width, even on the
/// vertical axis. Font-relative lengths have already been normalized to em.
double? epubLength(Object? value, double em, double reference) {
  if (value is num) return value * em;

  if (value is String && value.endsWith('%')) {
    final percent = double.tryParse(value.substring(0, value.length - 1));

    if (percent != null && percent.isFinite) {
      return reference * percent.clamp(0, 100) / 100;
    }
  }

  return null;
}

extension EpubInsets on Map<Object?, Object?> {
  double epubInset(
    String side,
    double em,
    double width, {
    double fallback = 0,
  }) {
    final margin = epubLength(this[side], em, width) ?? fallback;
    final padding = epubLength(this['padding-$side'], em, width) ?? 0;
    return margin + padding;
  }
}

/// Fit an illustration into its nested containing boxes without stretching
/// its pixels. The returned insets position the same rectangle at paint time.
({EdgeInsets insets, double height}) epubImageGeometry(
  List<Object?> boxes,
  Size page,
  double em,
  double? measuredAspect,
  double alignmentFactor,
) {
  var width = page.width;
  var left = 0.0;
  var top = 0.0;
  var bottom = 0.0;

  // A damaged or unrecognized header should not reserve a full page for
  // fallback text. Measured illustrations can fill the whole viewport.
  final aspect = measuredAspect ?? 1.5;
  var maxHeight = measuredAspect == null ? page.height * .65 : page.height;

  for (final box in boxes.cast<Map<Object?, Object?>>()) {
    final start = box.epubInset('left', em, width);
    final end = box.epubInset('right', em, width);
    top += box.epubInset('top', em, width);
    bottom += box.epubInset('bottom', em, width);

    final available = math.max(1.0, width - start - end);
    // Unsized ornaments should not expand to the full column width.
    final natural = (box['naturalWidth'] as num?)?.toDouble();
    final requested =
        epubLength(box['width'], em, width) ??
        (box['height'] == null ? natural : null) ??
        available;
    final limit = epubLength(box['max-width'], em, width) ?? available;
    width = math.min(requested, limit).clamp(1.0, available);
    left += start;

    if (box['autoLeft'] == true) {
      left += (available - width) * (box['autoRight'] == true ? .5 : 1);
    } else if (box['image'] == true && box['autoRight'] != true) {
      left += (available - width) * alignmentFactor;
    }

    for (final key in ['height', 'max-height']) {
      if (epubLength(box[key], em, page.height) case final height?) {
        maxHeight = math.min(maxHeight, height);
      }
    }
  }

  top = math.min(top, page.height * .25);
  bottom = math.min(bottom, page.height * .25);
  final height = math.min(
    width / aspect,
    math.min(maxHeight, page.height - top - bottom),
  );
  final drawnWidth = math.min(width, height * aspect);
  left += (width - drawnWidth) * alignmentFactor;
  left = left.clamp(0.0, page.width - drawnWidth);
  return (
    insets: EdgeInsets.fromLTRB(
      left,
      top,
      page.width - drawnWidth - left,
      bottom,
    ),
    height: height,
  );
}

double epubAlignmentFactor(TextAlign alignment, TextDirection direction) =>
    switch (alignment) {
      TextAlign.center => .5,
      TextAlign.right => 1,
      TextAlign.start when direction == TextDirection.rtl => 1,
      TextAlign.end when direction == TextDirection.ltr => 1,
      _ => 0,
    };
