import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/goals/reading_activity_heatmap.dart';
import 'package:papyrus/widgets/library/collection_line_height.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/shared/skeleton.dart';
import 'package:papyrus/widgets/statistics/reading_charts.dart';
import 'package:papyrus/widgets/statistics/stat_card.dart';
import 'package:papyrus/widgets/statistics/stat_detail_row.dart';
import 'package:papyrus/widgets/statistics/statistics_layout.dart';

class StatisticsSkeleton extends StatelessWidget {
  const StatisticsSkeleton({super.key, required this.activity});

  final bool activity;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final padding = libraryPageHorizontalPadding(context);
      final compact = constraints.maxWidth - 2 * padding < Breakpoints.tablet;
      final wide = constraints.maxWidth >= Breakpoints.desktopSmall;

      return SingleChildScrollView(
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.all(padding),
        child: activity ? _Activity(compact: compact) : _Overview(compact: compact, wide: wide),
      );
    },
  );
}

Widget _line(BuildContext context, TextStyle? style, double width) {
  final height = collectionLineHeight(context, style);

  return SizedBox(
    height: height,
    child: Align(
      widthFactor: 1,
      alignment: AlignmentDirectional.centerStart,
      child: SkeletonBlock(height * 0.6, width: MediaQuery.textScalerOf(context).scale(width)),
    ),
  );
}

Widget _heading(BuildContext context, TextStyle? style, double width) => LayoutBuilder(
  builder: (context, constraints) {
    final scaled = MediaQuery.textScalerOf(context).scale(width);
    final lines = (scaled / constraints.maxWidth).clamp(1, 4).ceil();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var index = 0; index < lines; index++)
          _line(context, style, lines > 1 && index == lines - 1 ? width / (2 * lines) : width),
      ],
    );
  },
);

Widget _metric(BuildContext context, double value, double label, {bool compare = false}) {
  final texts = Theme.of(context).textTheme;

  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _line(context, compare ? texts.headlineMedium : texts.titleLarge, value),
      const SizedBox(height: Spacing.xs),
      _line(context, texts.bodySmall, label),
      if (compare) _line(context, texts.bodySmall, 106),
    ],
  );
}

class _Overview extends StatelessWidget {
  const _Overview({required this.compact, required this.wide});

  final bool compact;
  final bool wide;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _controls(context),
      const SizedBox(height: Spacing.lg),
      statisticsMetrics([
        for (final (value, label) in const [(90.0, 76.0), (52.0, 64.0), (36.0, 98.0), (32.0, 56.0)])
          _metric(context, value, label, compare: true),
      ]),
      const SizedBox(height: Spacing.xl),
      statisticsCards(
        reading: (
          activity: _chart(context),
          sessions: _habits(context),
          patterns: _chart(context, patterns: true),
        ),
        library: (
          books: _books(context),
          statuses: _breakdown(context),
          genres: _breakdown(context, genres: true),
        ),
      ),
    ],
  );

  Widget _controls(BuildContext context) {
    final density = Theme.of(context).visualDensity.baseSizeAdjustment.dy;
    final height = kMinInteractiveDimension + density;

    return Row(
      spacing: Spacing.sm,
      children: [
        Expanded(
          child: Row(
            spacing: compact ? Spacing.sm : Spacing.md,
            children: [
              for (var index = 0; index < 4; index++)
                Flexible(
                  child: SkeletonBlock(height, width: compact ? 52 : 68, radius: AppRadius.full),
                ),
            ],
          ),
        ),
        SkeletonBlock(
          compact ? 40 : ComponentSizes.buttonHeightMobile + density,
          width: compact ? 40 : 174,
          radius: AppRadius.full,
        ),
      ],
    );
  }

  Widget _chart(BuildContext context, {bool patterns = false}) {
    final texts = Theme.of(context).textTheme;
    final scale = MediaQuery.textScalerOf(context).scale;
    final padded = Theme.of(context).materialTapTargetSize == MaterialTapTargetSize.padded;

    return StatSectionFrame(
      title: _heading(context, texts.titleMedium, 118),
      subtitle: patterns ? null : _heading(context, texts.bodySmall, 162),
      action: Wrap(
        spacing: Spacing.xs,
        alignment: WrapAlignment.end,
        children: [
          for (final width in const [50.0, 58.0])
            SizedBox(
              height: padded ? kMinInteractiveDimension : 32,
              child: Center(widthFactor: 1, child: SkeletonBlock(32, width: scale(width))),
            ),
        ],
      ),
      child: SizedBox(
        height: ReadingBarChart.chartHeight(wide),
        child: Row(
          children: [
            SizedBox(
              width: scale(40),
              child: Padding(
                padding: const EdgeInsets.only(bottom: Spacing.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [for (var index = 0; index < 5; index++) const SkeletonBlock(8, width: 20)],
                ),
              ),
            ),
            for (final fraction in const [0.52, 0.74, 0.38, 0.62, 0.84, 0.56, 0.42])
              Expanded(
                child: Column(
                  children: [
                    const Spacer(),
                    SkeletonBlock(
                      (ReadingBarChart.chartHeight(wide) - Spacing.lg) * fraction,
                      width: wide ? 24 : 18,
                      radius: AppRadius.sm,
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: Spacing.sm),
                      child: SkeletonBlock(8, width: 20),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _habits(BuildContext context) {
    final texts = Theme.of(context).textTheme;

    return StatSectionFrame(
      title: _line(context, texts.titleMedium, 112),
      headerBottomPadding: Spacing.md - Spacing.xs,
      child: Column(
        children: [
          for (final width in const [60.0, 104.0, 76.0, 84.0, 96.0, 72.0])
            StatDetailRow(
              stackWhenNarrow: true,
              showLeader: false,
              label: _line(context, texts.bodyMedium, width),
              value: _line(context, texts.bodyMedium, 36),
            ),
        ],
      ),
    );
  }

  Widget _books(BuildContext context) => StatSectionFrame(
    title: _line(context, Theme.of(context).textTheme.titleMedium, 122),
    child: Column(
      children: [
        for (var index = 0; index <= 6; index++)
          SizedBox(
            height: index == 0 ? 28 : 60,
            child: Row(
              spacing: Spacing.sm,
              children: [
                if (index != 0) const SkeletonBlock(44, width: 30, radius: AppRadius.sm),
                Expanded(
                  flex: 2,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: Spacing.sm,
                    children: [
                      SkeletonBlock(12, width: index == 0 ? 36 : 108),
                      if (index != 0) const SkeletonBlock(10, width: 64),
                    ],
                  ),
                ),
                for (var i = 0; i < 4; i++)
                  const Expanded(
                    child: Align(alignment: AlignmentDirectional.centerEnd, child: SkeletonBlock(12, width: 36)),
                  ),
              ],
            ),
          ),
      ],
    ),
  );

  Widget _breakdown(BuildContext context, {bool genres = false}) {
    final texts = Theme.of(context).textTheme;

    return StatSectionFrame(
      title: _line(context, texts.titleMedium, 124),
      headerBottomPadding: Spacing.sm,
      child: Column(
        children: [
          if (genres)
            const Row(
              spacing: Spacing.xs,
              children: [
                Flexible(child: SkeletonBlock(32, width: 72)),
                Flexible(child: SkeletonBlock(32, width: 68)),
                Flexible(child: SkeletonBlock(32, width: 72)),
              ],
            ),
          for (final width in const [54.0, 66.0, 46.0, 84.0, 76.0])
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
              child: Column(
                spacing: Spacing.xs,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: _line(context, texts.bodyMedium, width),
                        ),
                      ),
                      const SkeletonBlock(12, width: 48),
                      const SizedBox(width: 30),
                      const SkeletonBlock(12, width: 26),
                    ],
                  ),
                  const SkeletonBlock(5),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Activity extends StatelessWidget {
  const _Activity({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final density = Theme.of(context).visualDensity.baseSizeAdjustment.dy;
    final scale = MediaQuery.textScalerOf(context).scale;
    final fieldHeight = ComponentSizes.inputHeight + density + scale(24) - 24;
    final buttonHeight = ComponentSizes.buttonHeightMobile + density + scale(12) - 12;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _calendar(context, fieldHeight),
        const SizedBox(height: Spacing.lg),
        Wrap(
          spacing: Spacing.sm,
          runSpacing: Spacing.md,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!compact)
              for (final width in const [220.0, 280.0, 180.0])
                SkeletonBlock(fieldHeight, width: width, radius: AppRadius.input),
            SkeletonBlock(buttonHeight, width: compact ? 62 + scale(56) : 174, radius: AppRadius.full),
          ],
        ),
        const SizedBox(height: Spacing.lg),
        Padding(
          padding: const EdgeInsets.only(top: Spacing.sm, bottom: Spacing.md),
          child: Wrap(
            spacing: Spacing.xl,
            runSpacing: Spacing.md,
            children: [
              _metric(context, 32, 98),
              _metric(context, 48, 64),
              _metric(context, 84, 72),
            ],
          ),
        ),
        for (var index = 0; index < 5; index++) ...[
          const SizedBox(height: Spacing.lg),
          _line(context, Theme.of(context).textTheme.bodyMedium, 112),
          const SizedBox(height: Spacing.sm),
          _session(context),
        ],
      ],
    );
  }

  BoxDecoration _outline(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return BoxDecoration(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(AppRadius.xl),
      border: Border.all(color: colors.outlineVariant),
    );
  }

  Widget _calendar(BuildContext context, double fieldHeight) {
    final texts = Theme.of(context).textTheme;
    final scale = MediaQuery.textScalerOf(context).scale;

    return Container(
      padding: const EdgeInsets.all(Spacing.lg),
      decoration: _outline(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Spacing.md,
            runSpacing: Spacing.sm,
            children: [
              _heading(context, texts.titleLarge, 156),
              SkeletonBlock(fieldHeight, width: scale(80).clamp(112, 200), radius: AppRadius.input),
            ],
          ),
          const SizedBox(height: Spacing.lg),
          LayoutBuilder(
            builder: (context, constraints) {
              final grid = ReadingActivityHeatmap.gridSize(context, constraints.maxWidth, 53);

              return CustomPaint(
                size: Size(constraints.maxWidth, scale(20) + grid.stride * 7),
                painter: _CalendarPainter(grid.cell, grid.labelWidth, scale(20), SkeletonBlock.color(context)),
              );
            },
          ),
          const SizedBox(height: Spacing.md),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Spacing.md,
            runSpacing: Spacing.sm,
            children: [_line(context, texts.bodySmall, 82), _line(context, texts.labelSmall, 134)],
          ),
        ],
      ),
    );
  }

  Widget _session(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: Spacing.md, vertical: 10),
    decoration: _outline(context),
    child: Row(
      spacing: Spacing.md - Spacing.xs,
      children: [
        const SkeletonBlock(42, width: 28, radius: AppRadius.sm),
        const Expanded(
          flex: 2,
          child: Column(
            spacing: Spacing.sm,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [SkeletonBlock(12, width: 130), SkeletonBlock(10, width: 84)],
          ),
        ),
        const Expanded(
          child: Align(alignment: AlignmentDirectional.centerEnd, child: SkeletonBlock(10, width: 80)),
        ),
        const SizedBox(width: Spacing.lg),
      ],
    ),
  );
}

class _CalendarPainter extends CustomPainter {
  const _CalendarPainter(this.cell, this.labelWidth, this.heading, this.color);

  final double cell;
  final double labelWidth;
  final double heading;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final stride = cell + ReadingActivityHeatmap.gap;

    void block(double x, double y, double width, double height) {
      final rect = Rect.fromLTWH(x, y, width, height);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(2)), paint);
    }

    for (var day = 0; day < 7; day++) {
      final y = heading + day * stride;

      if (day.isEven) {
        block(0, y + cell / 4, labelWidth / 3, cell / 2);
      }

      for (var week = 0; week < 53; week++) {
        final x = labelWidth + week * stride;
        if (x + cell > size.width) break;

        if (day == 0 && week % 4 == 0 && x + 2 * cell <= size.width) {
          block(x, heading / 4, cell * 1.6, heading * 0.4);
        }

        block(x, y, cell, cell);
      }
    }
  }

  @override
  bool shouldRepaint(_CalendarPainter oldDelegate) =>
      cell != oldDelegate.cell ||
      labelWidth != oldDelegate.labelWidth ||
      heading != oldDelegate.heading ||
      color != oldDelegate.color;
}
