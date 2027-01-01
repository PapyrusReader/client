import 'package:flutter/material.dart';
import 'package:papyrus/providers/connectivity_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/utils/navigation_utils.dart';
import 'package:provider/provider.dart';

class NavigationIcon extends StatelessWidget {
  const NavigationIcon(this.item, {super.key, this.selected = false, this.color, this.size});

  final AppShellNavItem item;
  final bool selected;
  final Color? color;
  final double? size;

  @override
  Widget build(BuildContext context) {
    final icon = Icon(selected ? item.selectedIcon ?? item.icon : item.icon, color: color, size: size);

    if (item.path != '/profile') {
      return icon;
    }

    final issue = context.watch<ConnectivityProvider?>()?.issue;

    if (issue == null) {
      return icon;
    }

    final colors = Theme.of(context).colorScheme;
    final action = issue.requiresAction;
    final badge = switch (issue) {
      ConnectionIssue.offline || ConnectionIssue.server => Icons.cloud_off_outlined,
      ConnectionIssue.sync || ConnectionIssue.uploads => Icons.sync_problem_outlined,
      ConnectionIssue.search => Icons.search_off_outlined,
      _ => Icons.priority_high_rounded,
    };

    return Semantics(
      label: issue.label,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          icon,
          PositionedDirectional(
            end: -Spacing.sm,
            bottom: -Spacing.xs,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: action ? colors.error : colors.inverseSurface,
                border: Border.all(color: colors.surface, width: 1.5),
              ),
              child: SizedBox.square(
                dimension: IconSizes.indicator + Spacing.xs,
                child: Icon(
                  badge,
                  color: action ? colors.onError : colors.onInverseSurface,
                  size: IconSizes.indicator - Spacing.xs,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
