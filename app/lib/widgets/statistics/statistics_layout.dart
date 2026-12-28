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
  required ({Widget activity, Widget sessions, Widget patterns}) reading,
  required ({Widget books, Widget statuses, Widget genres}) library,
}) => LayoutBuilder(
  builder: (context, constraints) {
    final stacked = constraints.maxWidth < 800 || MediaQuery.textScalerOf(context).scale(16) > 24;

    Widget column(List<Widget> children) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: Spacing.lg,
      children: children,
    );

    if (stacked) {
      return column([
        reading.activity,
        reading.sessions,
        library.books,
        library.statuses,
        library.genres,
        reading.patterns,
      ]);
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 5, child: column([reading.activity, library.books, reading.patterns])),
        const SizedBox(width: Spacing.lg),
        Expanded(flex: 3, child: column([reading.sessions, library.statuses, library.genres])),
      ],
    );
  },
);
