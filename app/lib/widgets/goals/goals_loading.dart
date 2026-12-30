import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/goals/goal_card.dart';
import 'package:papyrus/widgets/library/collection_line_height.dart';
import 'package:papyrus/widgets/shared/skeleton.dart';

class GoalsLoading extends StatelessWidget {
  const GoalsLoading({super.key, required this.history, required this.padding});

  final bool history;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Skeleton(
    semanticsLabel: history ? 'Loading goal history' : 'Loading goals',
    child: SingleChildScrollView(
      primary: false,
      physics: const NeverScrollableScrollPhysics(),
      padding: padding,
      child: LayoutBuilder(builder: _rows),
    ),
  );

  Widget _rows(BuildContext context, BoxConstraints constraints) {
    final columns = GoalCard.columns(context, constraints.maxWidth);
    final height = GoalCard.standardHeight(context, showMenu: !history);
    late final heading = collectionLineHeight(context, Theme.of(context).textTheme.titleMedium);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (history) ...[
          const Wrap(
            spacing: Spacing.sm,
            runSpacing: Spacing.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SkeletonBlock(48, width: 220),
              SkeletonBlock(42, width: 172, radius: AppRadius.full),
            ],
          ),
          const SizedBox(height: Spacing.lg),
        ],
        for (var i = 0; i < 4; i++) ...[
          if (i > 0) SizedBox(height: history ? Spacing.md : Spacing.lg),
          if (!history) ...[
            SizedBox(
              height: heading,
              child: const Align(
                alignment: AlignmentDirectional.centerStart,
                child: SkeletonBlock(16, width: 96),
              ),
            ),
            const SizedBox(height: Spacing.sm),
          ],
          SizedBox(
            height: height,
            child: Row(
              spacing: Spacing.md,
              children: [for (var j = 0; j < columns; j++) const Expanded(child: _GoalPlaceholder())],
            ),
          ),
        ],
      ],
    );
  }
}

class _GoalPlaceholder extends StatelessWidget {
  const _GoalPlaceholder();

  @override
  Widget build(BuildContext context) => const GoalCardSurface(
    child: Padding(
      padding: EdgeInsets.all(Spacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            spacing: Spacing.sm,
            children: [
              SkeletonBlock(GoalCard.iconExtent, width: GoalCard.iconExtent, radius: AppRadius.lg),
              Flexible(child: SkeletonBlock(16, width: 168)),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Spacing.sm,
            children: [SkeletonBlock(16, width: 112), SkeletonBlock(6)],
          ),
          Row(
            spacing: Spacing.lg,
            children: [
              Flexible(child: SkeletonBlock(12, width: 120)),
              Flexible(child: SkeletonBlock(12, width: 96)),
            ],
          ),
        ],
      ),
    ),
  );
}
