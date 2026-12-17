import 'package:flutter/material.dart';

/// Shared loading presentation for library and remote catalog artwork.
class CoverLoadingPlaceholder extends StatelessWidget {
  const CoverLoadingPlaceholder({super.key});

  static Widget untilFirstFrame(BuildContext context, Widget child, int? frame, bool wasSynchronouslyLoaded) =>
      wasSynchronouslyLoaded || frame != null ? child : const CoverLoadingPlaceholder();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Semantics(
      label: 'Loading book cover',
      excludeSemantics: true,
      child: Container(
        key: const Key('cover-image-loading'),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest,
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 72 || constraints.maxHeight < 96;

            final icon = Icon(
              Icons.hourglass_empty_rounded,
              size: compact ? 22 : 36,
              color: colorScheme.onSurfaceVariant,
            );

            return Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: compact
                    ? icon
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          icon,
                          const SizedBox(height: 8),
                          Text(
                            'Loading…',
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
              ),
            );
          },
        ),
      ),
    );
  }
}
