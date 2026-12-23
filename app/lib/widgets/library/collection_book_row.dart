import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';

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
              SizedBox(
                width: ComponentSizes.bookCoverWidthList,
                height: ComponentSizes.bookCoverHeightList,
                child: ClipRRect(borderRadius: BorderRadius.circular(AppRadius.sm), child: cover),
              ),
              const SizedBox(width: Spacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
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
