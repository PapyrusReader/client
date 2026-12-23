import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';

/// Shared row for catalog sources and the sections inside a catalog.
class OpdsNavigationTile extends StatelessWidget {
  const OpdsNavigationTile({
    super.key,
    required this.title,
    required this.onTap,
    this.description,
    this.leading,
    this.trailing,
  });

  final String title;
  final String? description;
  final VoidCallback onTap;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const verticalPadding = EdgeInsets.symmetric(vertical: Spacing.md);

    return Material(
      color: theme.colorScheme.surface,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
          child: Row(
            children: [
              if (leading != null) ...[
                Padding(padding: verticalPadding, child: leading),
                const SizedBox(width: Spacing.md),
              ],
              Expanded(
                child: Padding(
                  padding: verticalPadding,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
                      if (description != title && (description?.isNotEmpty ?? false)) ...[
                        const SizedBox(height: Spacing.xs),
                        Text(
                          description!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: Spacing.sm),
              trailing ?? const Icon(Icons.chevron_right, size: IconSizes.small),
            ],
          ),
        ),
      ),
    );
  }
}
