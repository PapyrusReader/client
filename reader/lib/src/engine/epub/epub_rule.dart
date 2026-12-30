part of 'epub_rich_layout.dart';

EpubPageFragment _layoutRule(EpubContentBlock block, Size page, double em) {
  final style = block.formatting;
  double gap(String side) => style
      .epubInset(side, em, page.width, fallback: em / 2)
      .clamp(0, page.height / 4);
  final start = style
      .epubInset('left', em, page.width)
      .clamp(0.0, page.width / 2);
  final end = style
      .epubInset('right', em, page.width)
      .clamp(0.0, page.width / 2);
  final available = page.width - start - end;
  final width = math
      .min(
        epubLength(style['width'], em, page.width) ?? available,
        epubLength(style['max-width'], em, page.width) ?? available,
      )
      .clamp(0.0, available);
  final left =
      start +
      (available - width) *
          switch (style['align']) {
            'left' => 0.0,
            'right' => 1.0,
            _ => 0.5,
          };
  final thickness = (epubLength(style['height'], em, page.height) ?? 1).clamp(
    style['line'] == 'double' ? 3.0 : 1.0,
    math.max(3.0, em),
  );
  final padding = EdgeInsets.fromLTRB(
    left,
    gap('top'),
    math.max(0, page.width - left - width),
    gap('bottom'),
  );
  return EpubPageFragment(
    block,
    0,
    0,
    padding.vertical + thickness,
    padding: padding,
    bottom: 0,
  );
}

Widget _buildRule(
  EpubPageFragment fragment,
  ReaderPreferences preferences,
  EpubWorker? worker,
) {
  final block = fragment.block;
  final path = block.imagePath;
  final color = preferences.foregroundColor;

  final child = switch (path) {
    null => CustomPaint(
      painter: _RulePainter(color, block.formatting['line'] as String?),
    ),
    _ when worker != null => _DeferredImage(worker, path, block, preferences),
    _ => _ruleArtwork(null, color),
  };

  return SizedBox(
    width: double.infinity,
    height: fragment.height,
    child: Padding(padding: fragment.padding, child: child),
  );
}

Widget _ruleArtwork(Uint8List? bytes, Color color) {
  final fallback = Center(child: Container(height: 1, color: color));

  if (bytes == null) {
    return fallback;
  }

  return Image.memory(
    bytes,
    fit: BoxFit.contain,
    excludeFromSemantics: true,
    errorBuilder: (_, _, _) => fallback,
  );
}

class _RulePainter extends CustomPainter {
  const _RulePainter(this.color, this.line);

  final Color color;
  final String? line;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    if (line == 'double') {
      final band = Rect.fromLTWH(0, 0, size.width, size.height / 3);
      canvas.drawRect(band, paint);
      canvas.drawRect(band.translate(0, size.height * 2 / 3), paint);
    } else if (line == 'dashed' || line == 'dotted') {
      final dash = size.height * (line == 'dotted' ? 1 : 4);
      for (var x = 0.0; x < size.width; x += dash + size.height * 2) {
        canvas.drawRect(
          Rect.fromLTWH(x, 0, math.min(dash, size.width - x), size.height),
          paint,
        );
      }
    } else {
      canvas.drawRect(Offset.zero & size, paint);
    }
  }

  @override
  bool shouldRepaint(_RulePainter oldDelegate) =>
      color != oldDelegate.color || line != oldDelegate.line;
}
