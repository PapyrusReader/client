import 'package:csslib/parser.dart' as css;
import 'package:csslib/visitor.dart' as ast;
import 'package:html/dom.dart';

import 'epub_fonts.dart';

typedef _Rule = ({
  String selector,
  int specificity,
  int order,
  Map<String, String> properties,
});

/// Keep supported typography, geometry and local resource references.
final class EpubStyles {
  EpubStyles({this.chapterPath = '', this.resolveImage});

  final String chapterPath;
  final String? Function(String base, String source)? resolveImage;
  final _ruleStyles = <String?>[];
  final fonts = EpubFontFaces();
  final _rules = <_Rule>[];
  static const _maxSelectors = 512;
  static const _important = 1 << 24;

  // The sanitizer removes URL declarations before the chapter is serialized.
  // Preserve inline rule styles in document order only inside the worker.
  void rememberRuleStyle(String? style) => _ruleStyles.add(style);

  void add(String source, String base) {
    if (_rules.length >= _maxSelectors) {
      return;
    }

    try {
      final sheet = css.parse(source, errors: []);

      for (final face in sheet.topLevels.whereType<ast.FontFaceDirective>()) {
        fonts.add(face, base);
      }

      for (final rule in sheet.topLevels.whereType<ast.RuleSet>()) {
        _addRule(rule, base);

        if (_rules.length >= _maxSelectors) {
          break;
        }
      }
    } catch (_) {
      // A damaged optional stylesheet must not make its chapter unreadable.
    }
  }

  void _addRule(ast.RuleSet rule, String base) {
    final normal = <String, String>{};
    final important = <String, String>{};
    final declarations = rule.declarationGroup.declarations
        .whereType<ast.Declaration>();

    for (final declaration in declarations) {
      _declare(
        declaration.important ? important : normal,
        declaration.span.text,
        base: base,
        resolveImage: resolveImage,
      );
    }

    for (final selector
        in rule.selectorGroup?.selectors ?? const <ast.Selector>[]) {
      final text = _boundedSelector(selector);

      if (text == null) {
        continue;
      }

      final specificity = _specificity(selector);

      if (normal.isNotEmpty) {
        _rules.add((
          selector: text,
          specificity: specificity,
          order: _rules.length,
          properties: normal,
        ));
      }

      if (important.isNotEmpty) {
        _rules.add((
          selector: text,
          specificity: _important + specificity,
          order: _rules.length,
          properties: important,
        ));
      }

      if (_rules.length >= _maxSelectors) {
        return;
      }
    }
  }

  // Bound selector work before the HTML engine walks the chapter for a match.
  String? _boundedSelector(ast.Selector selector) {
    final text = selector.span?.text;

    if (selector.length > 24 || (text?.length ?? 0) > 200) {
      return null;
    }

    return text;
  }

  int _specificity(ast.Selector selector) {
    var score = 0;

    for (final part in selector.simpleSelectorSequences) {
      score += switch (part.simpleSelector) {
        ast.IdSelector() => 10000,
        ast.ClassSelector() ||
        ast.AttributeSelector() ||
        ast.PseudoClassSelector() => 100,
        _ => part.simpleSelector.name == '*' ? 0 : 1,
      };
    }

    return score;
  }

  Map<Element, Map<String, String>> resolve(Document document) {
    final styles = <Element, Map<String, String>>{};

    _rules.sort((left, right) {
      final priority = left.specificity.compareTo(right.specificity);
      return priority == 0 ? left.order.compareTo(right.order) : priority;
    });

    void apply(_Rule rule) {
      try {
        for (final element in document.querySelectorAll(rule.selector)) {
          (styles[element] ??= {}).addAll(rule.properties);
        }
      } catch (_) {
        // The HTML selector engine supports a subset of CSS selectors.
      }
    }

    for (final rule in _rules.where((rule) => rule.specificity < _important)) {
      apply(rule);
    }

    final important = _applyInline(document, styles);

    for (final rule in _rules.where((rule) => rule.specificity >= _important)) {
      apply(rule);
    }

    for (final entry in important.entries) {
      (styles[entry.key] ??= {}).addAll(entry.value);
    }

    return styles;
  }

  Map<Element, Map<String, String>> _applyInline(
    Document document,
    Map<Element, Map<String, String>> styles,
  ) {
    final important = <Element, Map<String, String>>{};

    final ruleStyles = _ruleStyles.iterator;

    for (final element in document.querySelectorAll('[style], hr')) {
      final inline = element.localName == 'hr' && ruleStyles.moveNext()
          ? ruleStyles.current
          : element.attributes['style'];

      if (inline == null) {
        continue;
      }

      for (final declaration in inline.split(';')) {
        final target = _priority.hasMatch(declaration) ? important : styles;

        _declare(
          target[element] ??= {},
          declaration,
          base: chapterPath,
          resolveImage: resolveImage,
        );
      }
    }

    return important;
  }
}

final _priority = RegExp(r'!\s*important\s*$', caseSensitive: false);
final _spaces = RegExp(r'\s+');

final _backgroundUrl = RegExp(
  r'''url\(\s*["']?([^"')]+)["']?\s*\)''',
  caseSensitive: false,
);

void _declare(
  Map<String, String> properties,
  String declaration, {
  required String base,
  required String? Function(String base, String source)? resolveImage,
}) {
  final separator = declaration.indexOf(':');

  if (separator <= 0) {
    return;
  }

  final name = declaration.substring(0, separator).trim().toLowerCase();
  final raw = declaration
      .substring(separator + 1)
      .replaceFirst(_priority, '')
      .trim();
  final value = raw.toLowerCase();

  if (name == 'background' || name == 'background-image') {
    final source = _backgroundUrl.firstMatch(raw)?[1]?.trim();

    // An unresolved URL still denotes a visible scene change.
    properties['background-image'] = source == null
        ? 'none'
        : resolveImage?.call(base, source) ?? '';

    if (name == 'background') {
      properties['background-color'] = source == null ? value : 'transparent';
    }

    return;
  }

  if (name == 'margin' || name == 'padding') {
    final sides = value.split(_spaces);

    if (sides.length <= 4) {
      properties['$name-top'] = sides.first;
      properties['$name-right'] = sides.length > 1 ? sides[1] : sides.first;
      properties['$name-bottom'] = sides.length > 2 ? sides[2] : sides.first;
      properties['$name-left'] = sides.length == 4
          ? sides.last
          : properties['$name-right']!;
    }
  } else if (const {
    'page-break-before',
    'page-break-after',
    'break-before',
    'break-after',
  }.contains(name)) {
    properties[name.replaceFirst('page-', '')] = value;
  } else if (const {
    'background-color',
    'display',
    'visibility',
    'border',
    'border-top',
    'border-bottom',
    'border-width',
    'border-style',
    'width',
    'height',
    'max-width',
    'max-height',
    'padding-top',
    'padding-bottom',
    'padding-left',
    'padding-right',
    'font-family',
    'font-size',
    'font-weight',
    'font-style',
    'text-decoration',
    'text-align',
    'text-indent',
    'margin-top',
    'margin-bottom',
    'margin-left',
    'margin-right',
  }.contains(name)) {
    properties[name] = value;
  }
}

final _length = RegExp(r'^([+]?(?:\d+\.?\d*|\.\d+))(em|rem|px|pt|%)?$');

double? _ems(String? value, double scale, {bool font = false}) {
  if (value == null || value.length > 32) return null;
  final match = _length.firstMatch(value);

  if (match == null) {
    return null;
  }

  final number = double.parse(match[1]!);

  return switch (match[2]) {
    'em' => number * scale,
    'rem' => number,
    'px' => number / 16,
    'pt' => number / 12,
    '%' when font => number / 100 * scale,
    _ => number == 0 ? 0 : null,
  };
}

// Keep percentages relative until the reader knows the column dimensions.
// Other lengths travel as multiples of the reader's base font size.
Object? _dimension(String? value, double scale, {double? limit}) {
  if (value == null || value.length > 32) return null;

  if (value.endsWith('%') && _length.hasMatch(value)) {
    final percent = double.tryParse(value.substring(0, value.length - 1));

    if (percent != null && percent.isFinite) {
      return value;
    }
  }

  final em = _ems(value, scale);
  return em == null || !em.isFinite ? null : em.clamp(0.0, limit ?? em);
}

bool forcesEpubPage(String? value) =>
    const {'always', 'page', 'left', 'right', 'recto', 'verso'}.contains(value);

void applyEpubStyle(
  Map<String, Object?> style,
  Map<String, String> properties,
) {
  final parent = style['scale'] as double? ?? 1.0;
  final scale = _ems(properties['font-size'], parent, font: true);

  if (scale != null && scale > 0) {
    style['scale'] = scale.clamp(.6, 3.0);
  }

  final family = properties['font-family'];

  if (family != null && family != 'inherit' && family.length <= 512) {
    style['family'] = family;
  }

  final weight = properties['font-weight'];
  final slant = properties['font-style'];
  final decoration = properties['text-decoration']?.split(_spaces);

  switch (weight) {
    case 'bold' || 'bolder':
      style['bold'] = true;
    case 'normal' || 'lighter':
      style['bold'] = false;
    case final String value:
      if (int.tryParse(value) case final number?) {
        style['bold'] = number >= 600;
      }
  }

  if (const {'normal', 'italic', 'oblique'}.contains(slant)) {
    style['italic'] = slant == 'italic' || slant == 'oblique';
  }

  if (decoration != null) {
    style['underline'] = decoration.contains('underline');
    style['strike'] = decoration.contains('line-through');
  }

  final alignment = properties['text-align'];

  if (const {
    'start',
    'end',
    'center',
    'left',
    'right',
    'justify',
  }.contains(alignment)) {
    style['align'] = alignment;
  }

  if (_dimension(
        properties['text-indent'],
        style['scale'] as double? ?? 1.0,
        limit: 4,
      )
      case final indent?) {
    style['indent'] = indent;
  }
}

Map<String, Object?> epubParagraphStyle(
  Map<String, Object?> style,
  Map<String, String>? properties,
) {
  return {
    for (final key in ['scale', 'align', 'indent'])
      if (style.containsKey(key)) key: style[key],
    ..._insets(properties, style['scale'] as double? ?? 1.0),
  };
}

Map<String, Object?> _insets(Map<String, String>? properties, double scale) => {
  for (final side in ['top', 'right', 'bottom', 'left']) ...{
    side: ?_dimension(properties?['margin-$side'], scale, limit: 8),
    'padding-$side': ?_dimension(properties?['padding-$side'], scale, limit: 8),
  },
};

Map<String, Object?> epubImageBox(
  Element element,
  Map<String, String>? properties,
  double scale,
) {
  final image = element.localName == 'img';

  Object? dimension(String key) {
    final value = properties?[key];

    if (value != null) {
      if (value == 'inherit' && key == 'width') return '100%';
      return _dimension(value, scale);
    }

    if (!image) return null;
    final attribute = element.attributes[key]?.trim();
    final pixels = double.tryParse(attribute ?? '');

    if (pixels != null && pixels.isFinite && pixels > 0) {
      return pixels / 16;
    }

    return _dimension(attribute, scale);
  }

  return {
    if (image) 'image': true,
    if (image)
      'naturalWidth': ?int.tryParse(
        element.attributes['data-papyrus-width'] ?? '',
      ),
    ..._insets(properties, scale),
    for (final key in [
      'width',
      'max-width',
      if (image) ...['height', 'max-height'],
    ])
      key: ?dimension(key),
    if (properties?['margin-left'] == 'auto') 'autoLeft': true,
    if (properties?['margin-right'] == 'auto') 'autoRight': true,
  };
}

Map<String, Object?>? epubRuleStyle(Element node, Map<String, String>? css) {
  final width = css?['width'] ?? node.attributes['width'];
  final ruleWidth = _dimension(width, 1) ?? _dimension('${width}px', 1);
  if (ruleWidth == 0 || ruleWidth == '0%') return null;

  final border = css?['border-bottom'] ?? css?['border-top'] ?? css?['border'];
  final parts = border?.split(_spaces) ?? const <String>[];
  final decoration =
      css?['border-style'] ??
      parts
          .where(
            const {
              'double',
              'solid',
              'dashed',
              'dotted',
              'hidden',
              'none',
            }.contains,
          )
          .firstOrNull;
  final stroke =
      _dimension(css?['border-width'], 1) ??
      parts.map((value) => _dimension(value, 1)).nonNulls.firstOrNull;
  final height =
      _dimension(css?['height'], 1) ??
      _dimension("${node.attributes['size']}px", 1);
  final image = css?['background-image'];
  final artwork = image != null && image != 'none';
  final fill = css?['background-color'];
  final filled =
      height != null &&
      height != 0 &&
      fill != null &&
      fill != 'none' &&
      fill != 'transparent';
  final borderless = decoration == 'none' || stroke == 0;

  if (decoration == 'hidden' || (borderless && !artwork && !filled)) {
    return null;
  }

  final thickness = height == null || height == 0 ? stroke : height;

  return {
    ..._insets(css, 1),
    'width': ?ruleWidth,
    'max-width': ?_dimension(css?['max-width'], 1),
    if (artwork && image.isNotEmpty) ...{
      'imagePath': image,
      'height': height ?? 1.0,
    } else if (!artwork) ...{
      'height': ?thickness,
      'line': ?decoration,
    },
    'align':
        node.attributes['align'] ??
        (css?['margin-left'] == '0' ? 'left' : 'center'),
  };
}
