import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/providers/dashboard_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/dashboard/dashboard_heading.dart';
import 'package:papyrus/widgets/library/collection_line_height.dart';

class QuickStatsWidget extends StatelessWidget {
  const QuickStatsWidget({super.key, required this.stats});

  final DashboardLibraryStats? stats;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final placeholderHeight = stats == null ? collectionLineHeight(context, theme.textTheme.titleSmall) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DashboardHeading('Your library', action: 'Statistics', onPressed: () => context.go('/statistics')),
        for (final (label, value) in [
          ('Books', stats?.books.toString()),
          ('Shelves', stats?.shelves.toString()),
          ('Topics', stats?.topics.toString()),
          ('Total reading time', stats?.readingTime),
        ])
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: Spacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                if (value != null)
                  Text(value, style: theme.textTheme.titleSmall)
                else
                  SizedBox(
                    width: 40,
                    height: placeholderHeight,
                    child: Center(
                      child: Container(
                        height: 12,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
