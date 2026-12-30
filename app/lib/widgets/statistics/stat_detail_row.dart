import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:papyrus/themes/design_tokens.dart';

class StatDetailRow extends StatelessWidget {
  const StatDetailRow({
    super.key,
    required this.label,
    required this.value,
    this.stackWhenNarrow = false,
    this.showLeader = true,
  });

  final Widget label;
  final Widget value;
  final bool stackWhenNarrow;
  final bool showLeader;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.outline.withValues(alpha: 0.7);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (stackWhenNarrow && constraints.maxWidth < MediaQuery.textScalerOf(context).scale(240)) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                label,
                const SizedBox(height: Spacing.xs),
                value,
              ],
            );
          }

          final textBounds = BoxConstraints(maxWidth: constraints.maxWidth / 2);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              ConstrainedBox(constraints: textBounds, child: label),
              if (showLeader)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
                    child: _BottomBaseline(
                      child: CustomPaint(size: const Size.fromHeight(2), painter: _DottedLeader(color)),
                    ),
                  ),
                )
              else
                const Spacer(),
              ConstrainedBox(constraints: textBounds, child: value),
            ],
          );
        },
      ),
    );
  }
}

// Give the painted dots a baseline at their bottom edge, like full stops.
class _BottomBaseline extends SingleChildRenderObjectWidget {
  const _BottomBaseline({required super.child});

  @override
  RenderProxyBox createRenderObject(BuildContext context) => _RenderBottomBaseline();
}

class _RenderBottomBaseline extends RenderProxyBox {
  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) => size.height;

  @override
  double computeDryBaseline(BoxConstraints constraints, TextBaseline baseline) => getDryLayout(constraints).height;
}

class _DottedLeader extends CustomPainter {
  const _DottedLeader(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const spacing = 6.0;
    final count = size.width ~/ spacing;
    final start = (size.width - (count - 1) * spacing) / 2;
    final paint = Paint()..color = color;

    for (var index = 0; index < count; index++) {
      canvas.drawCircle(Offset(start + index * spacing, size.height / 2), 1, paint);
    }
  }

  @override
  bool shouldRepaint(_DottedLeader oldDelegate) => oldDelegate.color != color;
}
