import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/dashboard/dashboard_heading.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';

class ReadingGoalCard extends StatelessWidget {
  const ReadingGoalCard({super.key, required this.goals});

  final List<ReadingGoal> goals;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DashboardHeading(
          'Goals',
          action: goals.isEmpty ? 'Set a goal' : 'View all',
          add: goals.isEmpty,
          onPressed: () => context.go('/goals'),
        ),
        if (goals.isEmpty) const EmptyState.compact(icon: Icons.flag_outlined, title: 'No active goals'),
        for (final goal in goals.take(3)) _goalRow(context, goal),
      ],
    );
  }

  Widget _goalRow(BuildContext context, ReadingGoal goal) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final progress = goal.type == GoalType.minutes
        ? '${formatDuration(goal.current)} / ${formatDuration(goal.target)}'
        : '${goal.current} / ${goal.target}';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: Spacing.sm,
            children: [
              Text(goal.displayTitle, style: theme.textTheme.bodyMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
              Text(progress, style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
            ],
          ),
          const SizedBox(height: Spacing.sm),
          AppLinearProgressIndicator(
            value: goal.progress,
            backgroundColor: colors.surfaceContainerHighest,
            color: goal.isCompleted ? colors.tertiary : colors.primary,
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
        ],
      ),
    );
  }
}
