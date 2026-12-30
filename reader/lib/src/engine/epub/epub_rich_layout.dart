import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';

import '../../domain/reader_preferences.dart';
import '../../domain/reader_locator.dart';
import '../../domain/reader_selection.dart';
import '../../domain/reader_types.dart';
import '../../presentation/reader_interaction_scope.dart';
import 'epub_font_loader.dart';
import 'epub_geometry.dart';
import 'worker/epub_worker.dart';

part 'epub_rule.dart';
part 'epub_table_layout.dart';

/// Converts worker blocks only when the page cursor reaches them. In particular,
/// a large spine item must not decode all of its illustrations on the UI thread.
final class EpubContentBlocks extends ListBase<EpubContentBlock> {
  EpubContentBlocks(this._blocks, {this.loader, this.fonts = const []});

  final List<Object?> _blocks;
  final EpubFontLoader? loader;
  final List<Object?> fonts;
  List<String?> _families = const [];

  Future<void> prepareFonts(bool Function() cancelled) async {
    if (loader == null || fonts.length == _families.length) {
      return;
    }

    final families = await loader!.resolve(fonts, cancelled);

    if (!cancelled()) {
      _families = families;
    }
  }

  @override
  int get length => _blocks.length;

  @override
  EpubContentBlock operator [](int index) => EpubContentBlock(
    Map<String, Object?>.from(_blocks[index] as Map),
    families: _families,
  );

  @override
  set length(int value) => throw UnsupportedError('Read-only content');

  @override
  void operator []=(int index, EpubContentBlock value) =>
      throw UnsupportedError('Read-only content');
}

final class EpubContentBlock {
  EpubContentBlock(Map<String, Object?> json, {this.families = const []})
    : kind = json['kind'] as String,
      offset = json['offset'] as int,
      length = json['length'] as int,
      formatting = json['style'] as Map<Object?, Object?>? ?? const {},
      breakAfter = json['breakAfter'] == true,
      paragraphEnd = json['paragraphEnd'] as bool? ?? true,
      runs = [
        for (final run in json['runs'] as List? ?? const [])
          Map<String, Object?>.from(run as Map),
      ],
      image = json['src'] == null
          ? null
          : UriData.parse(json['src'] as String).contentAsBytes(),
      imagePath = json['imagePath'] as String?,
      imageLink = json['href'] as String?,
      imageLabel = json['alt'] as String? ?? 'Illustration',
      aspect = (json['aspect'] as num?)?.toDouble();

  final List<String?> families;
  final String kind;
  final int offset;
  final int length;
  final bool paragraphEnd;
  final bool breakAfter;
  final Map<Object?, Object?> formatting;
  final List<Map<String, Object?>> runs;
  final Uint8List? image;
  final String? imagePath;
  final String? imageLink;
  final String imageLabel;
  final double? aspect;

  TextAlign get alignment => switch (formatting['align']) {
    'center' => TextAlign.center,
    'justify' => TextAlign.justify,
    'right' => TextAlign.right,
    'left' => TextAlign.left,
    'end' => TextAlign.end,
    _ => TextAlign.start,
  };

  EdgeInsets margins(
    Size size,
    ReaderPreferences preferences,
    TextScaler scaler,
  ) {
    final em = scaler.scale(preferences.fontSize);
    final verticalLimit = size.height * .25;
    final horizontalLimit = size.width * .25;

    double inset(String side, double limit, {double fallback = 0}) => math.min(
      formatting.epubInset(side, em, size.width, fallback: fallback),
      limit,
    );

    return EdgeInsets.fromLTRB(
      inset('left', horizontalLimit),
      inset('top', verticalLimit),
      inset('right', horizontalLimit),
      inset('bottom', verticalLimit, fallback: preferences.paragraphSpacing),
    );
  }

  TextStyle style(ReaderPreferences preferences) {
    final heading = kind.startsWith('h')
        ? int.tryParse(kind.substring(1))
        : null;
    final scale =
        (formatting['scale'] as num?)?.toDouble() ??
        (heading == null ? 1.0 : math.max(1.1, 1.8 - heading * .12));

    return TextStyle(
      inherit: false,
      color: preferences.foregroundColor,
      fontFamily: kind == 'pre' ? 'monospace' : preferences.baseFontFamily,
      fontSize: preferences.fontSize * scale,
      fontWeight: heading == null ? FontWeight.normal : FontWeight.w600,
      fontStyle: kind == 'blockquote' ? FontStyle.italic : FontStyle.normal,
      height: preferences.lineHeight,
      letterSpacing: preferences.letterSpacing,
    );
  }

  String? _runFont(Map<String, Object?> run, ReaderPreferences preferences) {
    if (run['code'] == true) {
      return 'monospace';
    }

    if (!preferences.usesPublisherFont) {
      return null;
    }

    final slot = run['font'];
    return slot is int ? families.elementAtOrNull(slot) : null;
  }

  TextStyle _runStyle(
    Map<String, Object?> run,
    ReaderPreferences preferences,
    Color? background,
  ) {
    final family = _runFont(run, preferences);

    return TextStyle(
      backgroundColor: background,
      fontSize: switch (run['scale']) {
        num scale => preferences.fontSize * scale,
        _ => null,
      },
      fontWeight: switch (run['bold']) {
        true => FontWeight.bold,
        false => FontWeight.normal,
        _ => null,
      },
      fontStyle: switch (run['italic']) {
        true => FontStyle.italic,
        false => FontStyle.normal,
        _ => null,
      },
      fontFamily: family,
      fontFamilyFallback: family != null && preferences.usesPublisherFont
          ? const ['Literata']
          : null,
      decoration: TextDecoration.combine([
        if (run['underline'] == true) TextDecoration.underline,
        if (run['strike'] == true) TextDecoration.lineThrough,
      ]),
    );
  }

  TextSpan span(
    ReaderPreferences preferences, {
    int start = 0,
    int? end,
    double indent = 0,
    TapGestureRecognizer Function(String?)? linkRecognizer,
    List<ReaderHighlight> highlights = const [],
  }) {
    final children = <InlineSpan>[
      if (indent > 0) WidgetSpan(child: SizedBox(width: indent, height: 0)),
    ];

    var position = 0;
    for (final run in runs) {
      final text = run['text'] as String;
      final from = math.max(0, start - position);
      final to = math.min(text.length, (end ?? length) - position);
      if (to > from) {
        final cuts = <int>{from, to};

        for (final highlight in highlights) {
          final first = highlight.selection.start;
          final last = highlight.selection.end;

          if (first is EpubReaderLocator &&
              last is EpubReaderLocator &&
              first.textOffset != null &&
              last.textOffset != null) {
            cuts.add((first.textOffset! - offset - position).clamp(from, to));
            cuts.add((last.textOffset! - offset - position).clamp(from, to));
          }
        }

        final boundaries = cuts.toList()..sort();

        for (var index = 0; index < boundaries.length - 1; index++) {
          final segmentStart = boundaries[index];
          Color? background;

          for (final highlight in highlights) {
            final first = highlight.selection.start;
            final last = highlight.selection.end;
            final absolute = offset + position + segmentStart;

            if (first is EpubReaderLocator &&
                last is EpubReaderLocator &&
                first.textOffset != null &&
                last.textOffset != null &&
                absolute >= first.textOffset! &&
                absolute < last.textOffset!) {
              background = highlight.color.withValues(alpha: .4);
            }
          }

          children.add(
            TextSpan(
              text: text.substring(segmentStart, boundaries[index + 1]),
              recognizer: background == null && run['link'] == true
                  ? linkRecognizer?.call(run['href'] as String?)
                  : null,
              style: _runStyle(run, preferences, background),
            ),
          );
        }
      }
      position += text.length;
    }
    return TextSpan(style: style(preferences), children: children);
  }
}

final class EpubPageFragment {
  const EpubPageFragment(
    this.block,
    this.start,
    this.end,
    this.height, {
    this.padding = EdgeInsets.zero,
    this.indent = 0,
    this.bottom,
    this.band,
  });

  final EpubContentBlock block;
  final int start;
  final int end;
  final double height;
  final EdgeInsets padding;
  final double indent;
  final double? bottom;
  final EpubTableBand? band;

  int get prefixLength => indent > 0 ? 1 : 0;
  int get offset => block.offset + start;
  double spacing(ReaderPreferences preferences) =>
      block.paragraphEnd && end == block.length
      ? bottom ?? preferences.paragraphSpacing
      : 0;
}

/// A placeholder reserves the first-line indent without adding any selectable
/// characters to the book. Its single layout offset is local to Flutter.
TextPainter _measureText(
  TextSpan span,
  TextAlign alignment,
  TextDirection direction,
  TextScaler scaler,
  double width,
  double indent,
) {
  final painter = TextPainter(
    text: span,
    textAlign: alignment,
    textDirection: direction,
    textScaler: scaler,
  );

  if (indent > 0) {
    final fontSize = span.style!.fontSize!;

    painter.setPlaceholderDimensions([
      PlaceholderDimensions(
        size: Size(indent * scaler.scale(fontSize) / fontSize, 0),
        alignment: PlaceholderAlignment.bottom,
      ),
    ]);
  }

  return painter..layout(minWidth: width, maxWidth: width);
}

final class EpubRichPage {
  const EpubRichPage(this.fragments);
  final List<EpubPageFragment> fragments;
  int get offset => fragments.isEmpty ? 0 : fragments.first.offset;
}

/// Collects a complete layout for export and layout verification.
Future<List<EpubRichPage>> layoutEpubChapter(
  List<EpubContentBlock> blocks, {
  required Size contentSize,
  required ReaderPreferences preferences,
  required TextScaler textScaler,
  required TextDirection direction,
  required bool Function() cancelled,
}) => paginateEpub(
  blocks,
  contentSize: contentSize,
  preferences: preferences,
  textScaler: textScaler,
  direction: direction,
  cancelled: cancelled,
).toList();

/// Use the paragraph line boundaries to estimate a cut, then check the height
/// of split fragments before adding them to a page.
Stream<EpubRichPage> paginateEpub(
  List<EpubContentBlock> blocks, {
  required Size contentSize,
  required ReaderPreferences preferences,
  required TextScaler textScaler,
  required TextDirection direction,
  required bool Function() cancelled,
  Future<void> Function()? yieldWork,
}) async* {
  if (preferences.usesPublisherFont &&
      blocks is EpubContentBlocks &&
      blocks.fonts.isNotEmpty) {
    await blocks.prepareFonts(cancelled);

    if (cancelled()) {
      return;
    }
  }

  final width = math.max(1.0, contentSize.width);
  final height = math.max(1.0, contentSize.height);
  var emitted = false;
  var fragments = <EpubPageFragment>[];
  var used = 0.0;
  final stopwatch = Stopwatch()..start();
  EpubRichPage finish() {
    emitted = true;
    final page = EpubRichPage(List.unmodifiable(fragments));
    fragments = [];
    used = 0;
    return page;
  }

  for (final block in blocks) {
    if (cancelled()) return;
    final size = Size(width, height);

    if (block.kind == 'missing') {
      yield EpubRichPage([EpubPageFragment(block, 0, 0, height, bottom: 0)]);
      return;
    }
    if (block.formatting['cells'] != null) {
      await for (final row in _layoutRow(
        block,
        size,
        preferences,
        textScaler,
        direction,
        cancelled,
        yieldWork,
      )) {
        if (fragments.isNotEmpty &&
            (row.start > 0 || used + row.height > height)) {
          yield finish();
        }
        fragments.add(row);
        used += row.height;
      }
    } else if (block.kind == 'hr') {
      final rule = _layoutRule(
        block,
        size,
        textScaler.scale(preferences.fontSize),
      );
      if (used + rule.height > height && fragments.isNotEmpty) yield finish();
      fragments.add(rule);
      used += rule.height;
    } else if (block.image != null || block.imagePath != null) {
      final geometry = epubImageGeometry(
        block.formatting['boxes'] as List? ?? const [],
        size,
        textScaler.scale(preferences.fontSize),
        block.aspect,
        epubAlignmentFactor(block.alignment, direction),
      );
      final insets = geometry.insets;
      final total = geometry.height + insets.vertical;

      if (used + total > height && fragments.isNotEmpty) {
        yield finish();
      }

      fragments.add(
        EpubPageFragment(block, 0, 1, total, padding: insets, bottom: 0),
      );
      used += total;
    } else {
      final margins = block.margins(size, preferences, textScaler);
      final spacing = block.paragraphEnd ? margins.bottom : 0.0;
      final textWidth = math.max(1.0, width - margins.horizontal);
      final fontSize = block.style(preferences).fontSize!;
      final placeholderScale = textScaler.scale(fontSize) / fontSize;
      final indent = math.min(
        epubLength(
              block.formatting['indent'],
              preferences.fontSize,
              textWidth / placeholderScale,
            ) ??
            0,
        textWidth * .25 / placeholderScale,
      );

      TextPainter measureText(int start, int end) {
        final firstIndent = start == 0 ? indent : 0.0;

        return _measureText(
          block.span(preferences, start: start, end: end, indent: firstIndent),
          block.alignment,
          direction,
          textScaler,
          textWidth,
          firstIndent,
        );
      }

      EpubPageFragment fragment(int start, int end, double textHeight) {
        final top = start == 0 ? margins.top : 0.0;

        return EpubPageFragment(
          block,
          start,
          end,
          textHeight + top,
          padding: EdgeInsets.only(
            left: margins.left,
            top: top,
            right: margins.right,
          ),
          indent: start == 0 ? indent : 0,
          bottom: margins.bottom,
        );
      }

      final painter = measureText(0, block.length);

      try {
        final length = block.length;
        late final lines = painter.computeLineMetrics();

        int lineStart(int index) {
          if (index == lines.length) {
            return length;
          }

          final line = lines[index];
          final position = painter.getPositionForOffset(
            Offset(
              line.left + line.width / 2,
              line.baseline + (line.descent - line.ascent) / 2,
            ),
          );

          final start = painter.getLineBoundary(position).start;
          return math.max(0, start - (indent > 0 ? 1 : 0));
        }

        // Splitting at a hard break can add a final empty line to the Text
        // widget. Shaping can also change when a run starts on a new page.
        double measure(int start, int end) {
          if (start == 0 && end == length) {
            return painter.height;
          }

          final fragment = measureText(start, end);

          try {
            return fragment.height;
          } finally {
            fragment.dispose();
          }
        }

        var firstLine = 0;
        var start = 0;

        while (start < length) {
          if (start == 0 &&
              (used + margins.top + painter.height + spacing <= height ||
                  lines.isEmpty)) {
            fragments.add(fragment(0, length, painter.height));
            used += fragments.last.height + spacing;
            break;
          }

          var after = firstLine;
          var estimate = used + (start == 0 ? margins.top : 0.0);

          while (after < lines.length) {
            final next = estimate + lines[after].height;

            if (next + (after + 1 == lines.length ? spacing : 0) > height &&
                (after > firstLine || used > 0)) {
              break;
            }

            estimate = next;
            after++;
          }

          // Validate the cut against the independent paragraph that will
          // actually be painted. A single oversized line remains scrollable.
          while (after > firstLine) {
            final end = lineStart(after);

            if (end <= start) {
              // An empty line can resolve to the previous text boundary.
              // Step past it without emitting an empty fragment or page.
              firstLine = after;
              break;
            }

            final candidate = fragment(start, end, measure(start, end));
            final gap = end == length ? spacing : 0;

            if (used + candidate.height + gap <= height ||
                (fragments.isEmpty && after == firstLine + 1)) {
              fragments.add(candidate);
              used += candidate.height + gap;
              start = end;
              firstLine = after;
              break;
            }

            after--;
          }

          if (start < length && fragments.isNotEmpty) {
            yield finish();

            if (cancelled()) {
              return;
            }
          }
        }
      } finally {
        painter.dispose();
      }
    }
    if (block.breakAfter &&
        fragments.isNotEmpty &&
        preferences.layoutMode == ReaderLayoutMode.paginated) {
      yield finish();
    }

    if (stopwatch.elapsedMilliseconds >= 2) {
      if (yieldWork == null) {
        await Future<void>.delayed(Duration.zero);
      } else {
        await yieldWork();
      }
      stopwatch.reset();
    }
  }
  if (fragments.isNotEmpty) {
    yield finish();
  } else if (!emitted) {
    yield const EpubRichPage([]);
  }
}

Widget buildEpubFragment(
  EpubPageFragment fragment,
  ReaderPreferences preferences, {
  List<ReaderHighlight> highlights = const [],
  EpubWorker? worker,
  ValueChanged<String>? onLink,
}) {
  final block = fragment.block;
  if (block.kind == 'missing') {
    return SizedBox(
      height: fragment.height,
      child: _imageLabel(block, preferences),
    );
  }
  if (block.kind == 'hr') {
    return _buildRule(fragment, preferences, worker);
  }
  final path = block.imagePath;
  if (block.image != null || path != null) {
    final image = path != null && worker != null
        ? _DeferredImage(worker, path, block, preferences)
        : _illustration(block.image, block, preferences);
    final href = block.imageLink;
    return SizedBox(
      height: fragment.height,
      child: Padding(
        padding: fragment.padding,
        child: href == null
            ? image
            : Builder(
                builder: (context) => GestureDetector(
                  onTap: () {
                    ReaderInteractionScope.maybeOf(context)?.suppressTap();
                    onLink?.call(href);
                  },
                  child: image,
                ),
              ),
      ),
    );
  }
  return Padding(
    padding: fragment.padding,
    child: EpubSelectionFragment(
      key: ValueKey(fragment.offset),
      fragment: fragment,
      child: _FragmentText(fragment, preferences, highlights, onLink),
    ),
  );
}

class _FragmentText extends StatefulWidget {
  const _FragmentText(
    this.fragment,
    this.preferences,
    this.highlights,
    this.onLink,
  );

  final EpubPageFragment fragment;
  final ReaderPreferences preferences;
  final List<ReaderHighlight> highlights;
  final ValueChanged<String>? onLink;

  @override
  State<_FragmentText> createState() => _FragmentTextState();
}

class _FragmentTextState extends State<_FragmentText> {
  final _links = <String?, TapGestureRecognizer>{};

  TapGestureRecognizer _recognizer(String? href) => _links.putIfAbsent(
    href,
    () => TapGestureRecognizer()
      ..onTap = () {
        final scope = ReaderInteractionScope.maybeOf(context);
        scope?.suppressTap();
        if (href != null) widget.onLink?.call(href);
      },
  );

  @override
  void dispose() {
    for (final link in _links.values) {
      link.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fragment = widget.fragment;
    return Text.rich(
      fragment.block.span(
        widget.preferences,
        start: fragment.start,
        end: fragment.end,
        indent: fragment.indent,
        highlights: widget.highlights,
        linkRecognizer: _recognizer,
      ),
      textAlign: fragment.block.alignment,
    );
  }
}

/// Only the committed spread participates in the surrounding selection area.
final class EpubSpreadSelection extends InheritedWidget {
  const EpubSpreadSelection({
    required this.active,
    required super.child,
    super.key,
  });
  final bool active;

  @override
  bool updateShouldNotify(EpubSpreadSelection oldWidget) =>
      active != oldWidget.active;
}

final class EpubSelectionFragment extends StatefulWidget {
  const EpubSelectionFragment({
    required this.fragment,
    required this.child,
    super.key,
  });
  final EpubPageFragment fragment;
  final Widget child;

  @override
  State<EpubSelectionFragment> createState() => EpubSelectionFragmentState();
}

final class EpubSelectionFragmentState extends State<EpubSelectionFragment>
    implements SelectionRegistrar {
  final _selectables = <Selectable>{};
  SelectionRegistrar? _parent;

  SelectedContentRange? get range {
    for (final selectable in _selectables) {
      final selection = selectable.getSelection();
      if (selection != null) {
        final prefix = widget.fragment.prefixLength;

        return SelectedContentRange(
          startOffset: math.max(0, selection.startOffset - prefix),
          endOffset: math.max(0, selection.endOffset - prefix),
        );
      }
    }
    return null;
  }

  List<Rect> rectangles(int start, int end) {
    RenderParagraph? paragraph;
    void visit(RenderObject object) {
      if (object is RenderParagraph) {
        paragraph = object;
      } else {
        object.visitChildren(visit);
      }
    }

    final object = context.findRenderObject();
    if (object != null) visit(object);
    final text = paragraph;
    if (text == null || !text.attached) return const [];
    final length = widget.fragment.end - widget.fragment.start;
    final selection = TextSelection(
      baseOffset: widget.fragment.prefixLength + start.clamp(0, length),
      extentOffset: widget.fragment.prefixLength + end.clamp(0, length),
    );
    return [
      for (final box in text.getBoxesForSelection(selection))
        Rect.fromPoints(
          text.localToGlobal(box.toRect().topLeft),
          text.localToGlobal(box.toRect().bottomRight),
        ),
    ];
  }

  @override
  void add(Selectable selectable) {
    _selectables.add(selectable);
    _parent?.add(selectable);
  }

  @override
  void remove(Selectable selectable) {
    _selectables.remove(selectable);
    _parent?.remove(selectable);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final spread = context
        .dependOnInheritedWidgetOfExactType<EpubSpreadSelection>();
    final parent = spread?.active == false
        ? null
        : SelectionContainer.maybeOf(context);
    if (identical(parent, _parent)) return;
    for (final selectable in _selectables) {
      _parent?.remove(selectable);
      parent?.add(selectable);
    }
    _parent = parent;
  }

  @override
  Widget build(BuildContext context) =>
      SelectionRegistrarScope(registrar: this, child: widget.child);
}

Widget _imageLabel(EpubContentBlock block, ReaderPreferences preferences) =>
    Center(
      child: Text(
        block.imageLabel,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: preferences.fontSize,
          color: preferences.foregroundColor,
        ),
      ),
    );

Widget _illustration(
  Uint8List? bytes,
  EpubContentBlock block,
  ReaderPreferences preferences,
) {
  if (block.kind == 'hr') {
    return _ruleArtwork(bytes, preferences.foregroundColor);
  }

  if (bytes == null) return _imageLabel(block, preferences);
  return Image.memory(
    bytes,
    fit: BoxFit.contain,
    semanticLabel: block.imageLabel,
    errorBuilder: (_, _, _) => _imageLabel(block, preferences),
  );
}

// Pagination retains fragments for the whole chapter. Only mounted images
// should retain their binary response, scoped to the current document.
class _DeferredImage extends StatefulWidget {
  _DeferredImage(this.worker, this.path, this.block, this.preferences)
    : super(key: ValueKey((worker, path)));

  final EpubWorker worker;
  final String path;
  final EpubContentBlock block;
  final ReaderPreferences preferences;

  @override
  State<_DeferredImage> createState() => _DeferredImageState();
}

class _DeferredImageState extends State<_DeferredImage> {
  late final _request = widget.worker.request('image', widget.path);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _request,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const SizedBox.shrink();
      }
      return _illustration(
        snapshot.data?['bytes'] as Uint8List?,
        widget.block,
        widget.preferences,
      );
    },
  );
}
