import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_date_picker.dart';

class StatisticsDateRangeButton extends StatelessWidget {
  const StatisticsDateRangeButton({
    super.key,
    required this.dates,
    required this.onPressed,
    required this.onClear,
    this.compact = false,
  });

  final DateTimeRange? dates;
  final VoidCallback onPressed;
  final VoidCallback onClear;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final range = dates;
    const icon = Icon(Icons.date_range_outlined);

    if (range == null) {
      return compact
          ? IconButton.outlined(onPressed: onPressed, tooltip: 'Custom range', icon: icon)
          : OutlinedButton.icon(onPressed: onPressed, icon: icon, label: const Text('Custom range'));
    }

    final theme = Theme.of(context);
    final vertical = compact ? 0.0 : Spacing.buttonPaddingVertical;

    return Stack(
      children: [
        Semantics(
          selected: true,
          child: OutlinedButton.icon(
            onPressed: onPressed,
            style: OutlinedButton.styleFrom(
              minimumSize: compact ? const Size(0, kMinInteractiveDimension) : null,
              textStyle: compact ? theme.textTheme.labelLarge : null,
              padding: EdgeInsetsDirectional.fromSTEB(
                compact ? Spacing.md : Spacing.buttonPaddingHorizontal,
                vertical,
                kMinInteractiveDimension,
                vertical,
              ),
            ),
            icon: icon,
            label: Text(formatDateRangeLabel(range.start, range.end), maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
        PositionedDirectional(
          top: 0,
          bottom: 0,
          end: 0,
          width: kMinInteractiveDimension,
          child: IconButton(
            tooltip: 'Clear dates',
            onPressed: onClear,
            icon: const Icon(Icons.close),
            iconSize: IconSizes.small,
            color: theme.colorScheme.primary,
          ),
        ),
      ],
    );
  }
}
