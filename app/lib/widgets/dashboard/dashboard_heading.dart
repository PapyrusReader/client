import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';

class DashboardHeading extends StatelessWidget {
  const DashboardHeading(this.title, {super.key, required this.action, required this.onPressed, this.add = false});

  final String title;
  final String action;
  final VoidCallback onPressed;
  final bool add;

  @override
  Widget build(BuildContext context) {
    return DashboardHeaderRow(
      title: title,
      action: TextButton.icon(
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
          textStyle: Theme.of(context).textTheme.labelLarge,
        ),
        onPressed: onPressed,
        iconAlignment: add ? IconAlignment.start : IconAlignment.end,
        icon: Icon(add ? Icons.add : Icons.arrow_forward, size: 18),
        label: Text(action),
      ),
    );
  }
}

class DashboardHeaderRow extends StatelessWidget {
  const DashboardHeaderRow({super.key, required this.title, required this.action, this.center});

  final String title;
  final Widget action;
  final Widget? center;

  @override
  Widget build(BuildContext context) {
    final heading = Padding(
      padding: const EdgeInsets.symmetric(vertical: Spacing.md),
      child: Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
    );

    final header = Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: Spacing.sm,
      children: [heading, action],
    );

    final middle = center;
    if (middle == null) return header;

    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
        if (constraints.maxWidth < Breakpoints.tablet * scale) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [header, middle]);
        }

        return Row(
          children: [
            Expanded(child: heading),
            middle,
            Expanded(
              child: Align(alignment: AlignmentDirectional.centerEnd, child: action),
            ),
          ],
        );
      },
    );
  }
}
