import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';

/// Keeps submission feedback above the inputs, even when the form is scrolled.
class FormError extends StatefulWidget {
  final String? message;

  const FormError(this.message, {super.key});

  @override
  State<FormError> createState() => _FormErrorState();
}

class _FormErrorState extends State<FormError> {
  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(FormError oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message != oldWidget.message) {
      _reveal();
    }
  }

  void _reveal() {
    if (widget.message == null) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.message != null) {
        Scrollable.ensureVisible(context, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    if (message == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: Spacing.md),
      child: InlineError(message),
    );
  }
}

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
