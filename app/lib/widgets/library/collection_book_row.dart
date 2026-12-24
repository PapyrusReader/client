import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/collection_line_height.dart';

class CollectionBookRow extends StatelessWidget {
  const CollectionBookRow({
    super.key,
    required this.title,
    required this.author,
    required this.cover,
    required this.onTap,
    this.color = Colors.transparent,
    this.leading,
    this.details = const [],
    this.trailing,
  });

  final String title;
  final String author;
  final Widget cover;
  final VoidCallback? onTap;
  final Color color;
  final Widget? leading;
  final List<Widget> details;
  final Widget? trailing;

  // A known stride lets Flutter skip the intervening books on a scrollbar jump.
  // Keep it stable as downloads start, report progress and finish.
  static double extent(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final title = collectionLineHeight(context, theme.titleMedium?.copyWith(fontWeight: FontWeight.w600));
    final author = collectionLineHeight(context, theme.bodyMedium);
    final label = collectionLineHeight(context, theme.labelSmall);
    final metadata = title + Spacing.xs + author + Spacing.xs + label;
    // A transfer can use the second title line for speed, ETA and the progress bar.
    final transfer = 2 + label + Spacing.xs + 3;
    final content = math.max(ComponentSizes.bookCoverHeightList, metadata + math.max(title, transfer));
    return content.ceilToDouble() + 2 * Spacing.sm + 1;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Material(
      color: color,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: theme.colorScheme.outlineVariant)),
          ),
          child: Row(
            children: [
              if (leading != null) ...[leading!, const SizedBox(width: Spacing.sm)],
              Align(
                alignment: Alignment.topCenter,
                widthFactor: 1,
                child: SizedBox(
                  width: ComponentSizes.bookCoverWidthList,
                  height: ComponentSizes.bookCoverHeightList,
                  child: ClipRRect(borderRadius: BorderRadius.circular(AppRadius.sm), child: cover),
                ),
              ),
              const SizedBox(width: Spacing.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (author.isNotEmpty) ...[
                      const SizedBox(height: Spacing.xs),
                      Text(
                        author,
                        style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                    ...details,
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }
}
