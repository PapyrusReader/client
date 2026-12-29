import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';

class InlineError extends StatelessWidget {
  final String message;
  final Widget? action;

  const InlineError(this.message, {super.key, this.action});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.error;
    final style = theme.textTheme.bodyMedium!;
    final lineHeight = MediaQuery.textScalerOf(context).scale(style.fontSize!) * (style.height ?? 1);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: lineHeight.roundToDouble(),
                child: Center(
                  child: Icon(Icons.error_outline, size: IconSizes.small, color: color),
                ),
              ),
              const SizedBox(width: Spacing.sm),
              Expanded(
                child: Text(message, style: style.copyWith(color: color)),
              ),
            ],
          ),
        ),
        if (action != null)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: IconSizes.small + Spacing.sm),
            child: action,
          ),
      ],
    );
  }
}

class ErrorState extends StatelessWidget {
  final String message;
  final Widget action;

  const ErrorState(this.message, {super.key, required this.action});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Spacing.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: theme.colorScheme.error, size: IconSizes.large),
              const SizedBox(height: Spacing.md),
              Semantics(
                liveRegion: true,
                child: Text(message, style: theme.textTheme.bodyMedium, textAlign: TextAlign.center),
              ),
              const SizedBox(height: Spacing.lg),
              action,
            ],
          ),
        ),
      ),
    );
  }
}
