import 'package:flutter/material.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/library_filter_fields.dart';
import 'package:papyrus/widgets/shared/app_motion_control.dart';

class CollectionFilterChip extends StatelessWidget {
  final String label;
  final String semanticLabel;
  final IconData icon;
  final bool isSelected;
  final String? tooltip;
  final double? maxLabelWidth;
  final VoidCallback onPressed;

  const CollectionFilterChip({
    super.key,
    required this.label,
    required this.semanticLabel,
    required this.icon,
    required this.isSelected,
    required this.onPressed,
    this.tooltip,
    this.maxLabelWidth,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isEink = isLibraryFilterEinkTheme(theme);
    final foregroundColor = isSelected ? colorScheme.onSecondaryContainer : colorScheme.onSurfaceVariant;

    return AppMotionControl(
      value: null,
      builder: (focusNode) => ListenableBuilder(
        listenable: focusNode,
        builder: (context, child) => Semantics(
          button: true,
          selected: isSelected,
          label: '$semanticLabel: $label',
          focusable: true,
          focused: focusNode.hasFocus,
          onFocus: focusNode.requestFocus,
          onTap: onPressed,
          excludeSemantics: true,
          child: child,
        ),
        child: ActionChip(
          focusNode: focusNode,
          chipAnimationStyle: appChipAnimationStyle(context),
          tooltip: tooltip,
          avatar: Icon(icon, size: 18, color: foregroundColor),
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (maxLabelWidth case final width?)
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: width),
                  child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                )
              else
                Text(label),
              const SizedBox(width: 2),
              Icon(Icons.keyboard_arrow_down_rounded, size: 20, color: foregroundColor),
            ],
          ),
          labelStyle: TextStyle(color: foregroundColor, fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal),
          backgroundColor: isSelected ? colorScheme.secondaryContainer : colorScheme.surfaceContainerLow,
          side: isEink
              ? theme.chipTheme.side
              : BorderSide(color: isSelected ? colorScheme.secondaryContainer : colorScheme.outlineVariant),
          shape: isEink ? const RoundedRectangleBorder() : const StadiumBorder(),
          onPressed: onPressed,
        ),
      ),
    );
  }
}

class CollectionFilterRow extends StatelessWidget {
  const CollectionFilterRow({
    super.key,
    required this.chips,
    this.gridAvailableWidth,
    this.horizontalPadding,
    this.onClear,
  });

  final List<({String id, Widget child})> chips;
  final ValueNotifier<double>? gridAvailableWidth;
  final double? horizontalPadding;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final padding = EdgeInsets.symmetric(horizontal: horizontalPadding ?? Spacing.md);

    final gridAvailableWidth = this.gridAvailableWidth;
    if (gridAvailableWidth == null) {
      return _buildRow(context, padding);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = (constraints.maxWidth - padding.horizontal).clamp(0.0, double.infinity);

        if (gridAvailableWidth.value != width) {
          // The open sheet is in the root overlay, outside this layout pass.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) {
              gridAvailableWidth.value = width;
            }
          });
        }

        return _buildRow(context, padding);
      },
    );
  }

  double _chipHeight(BuildContext context) {
    final labelPainter = TextPainter(
      text: TextSpan(text: 'Filter', style: Theme.of(context).textTheme.labelLarge),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
    )..layout();

    final chipHeight = (labelPainter.height + 24).clamp(48.0, double.infinity);
    labelPainter.dispose();
    return chipHeight;
  }

  Widget _buildRow(BuildContext context, EdgeInsets padding) {
    final entries = [
      if (onClear != null)
        (
          id: 'clear-all',
          child: Align(
            alignment: Alignment.center,
            child: TextButton.icon(
              onPressed: onClear,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: const Size(0, TouchTargets.mobileMin),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                shape: isLibraryFilterEinkTheme(Theme.of(context)) ? const RoundedRectangleBorder() : null,
              ),
              icon: const Icon(Icons.filter_alt_off_outlined, size: IconSizes.small),
              label: const Text('Clear all'),
            ),
          ),
        ),
      ...chips,
    ];

    return SizedBox(
      height: _chipHeight(context),
      child: AnimatedSwitcher(
        key: ValueKey(AppMotion.disabled(context)),
        duration: AppMotion.duration(context, AnimationDurations.standard),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) {
          final offset = Tween<Offset>(begin: const Offset(0.03, 0), end: Offset.zero).animate(animation);

          return FadeTransition(
            opacity: animation,
            child: SlideTransition(position: offset, child: child),
          );
        },
        layoutBuilder: (currentChild, previousChildren) {
          return Stack(alignment: Alignment.centerLeft, children: [...previousChildren, ?currentChild]);
        },
        child: ListView.separated(
          key: ValueKey(entries.map((entry) => entry.id).join('-')),
          scrollDirection: Axis.horizontal,
          padding: padding,
          itemCount: entries.length,
          separatorBuilder: (_, _) => const SizedBox(width: Spacing.sm),
          itemBuilder: (context, index) {
            final entry = entries[index];
            return KeyedSubtree(key: ValueKey(entry.id), child: entry.child);
          },
        ),
      ),
    );
  }
}
