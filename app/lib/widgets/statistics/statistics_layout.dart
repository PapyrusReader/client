import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';

Widget statisticsMetrics(List<Widget> children) => LayoutBuilder(
  builder: (context, constraints) {
    final minimumWidth = MediaQuery.textScalerOf(context).scale(140);
    final columns = (constraints.maxWidth / minimumWidth).floor().clamp(1, 4);
    final width = (constraints.maxWidth - Spacing.md * (columns - 1)) / columns;

    return Wrap(
      spacing: Spacing.md,
      runSpacing: Spacing.lg,
      children: [for (final child in children) SizedBox(width: width, child: child)],
    );
  },
);

Widget statisticsCards({
  required Widget activity,
  required Widget sessions,
  required Widget books,
  required Widget patterns,
  required Widget statuses,
  required Widget genres,
}) => LayoutBuilder(
  builder: (context, constraints) {
    final stacked = constraints.maxWidth < 800 || MediaQuery.textScalerOf(context).scale(16) > 24;

    Widget column(List<Widget> children) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Spacing.lg,
      children: children,
    );

    if (stacked) {
      return column([activity, sessions, books, statuses, genres, patterns]);
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 5, child: column([activity, books, patterns])),
        const SizedBox(width: Spacing.lg),
        Expanded(flex: 3, child: column([sessions, statuses, genres])),
      ],
    );
  },
);
