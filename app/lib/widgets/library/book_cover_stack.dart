import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';

class BookCoverStack extends StatelessWidget {
  const BookCoverStack({
    super.key,
    required this.cover,
    required this.formatLabel,
    this.overlays = const [],
  });

  final Widget cover;
  final String? formatLabel;
  final List<Widget> overlays;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(child: cover),
        ...overlays,
        if (formatLabel != null)
          Positioned(
            bottom: Spacing.xs,
            left: Spacing.xs,
            right: Spacing.xs,
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    formatLabel!,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
