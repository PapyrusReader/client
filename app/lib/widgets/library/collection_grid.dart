import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/collection_grid_layout.dart';

typedef CollectionGridCardMetrics = ({bool compact, double metadataHeight});

typedef CollectionGridGeometry = ({
  SliverGridDelegateWithFixedCrossAxisCount delegate,
  CollectionGridCardMetrics metrics,
});

class CollectionGrid extends StatelessWidget {
  const CollectionGrid({
    super.key,
    required this.preferredWidth,
    required this.padding,
    required this.itemCount,
    required this.itemBuilder,
    this.maxTitleLines = 2,
  });

  final double preferredWidth;
  final EdgeInsets padding;
  final int itemCount;
  final Widget Function(BuildContext context, int index, CollectionGridCardMetrics metrics) itemBuilder;
  final int maxTitleLines;

  static CollectionGridGeometry geometry(
    BuildContext context,
    double width, {
    required double preferredWidth,
    int maxTitleLines = 2,
  }) {
    final layout = collectionGridLayout(width, itemWidth: preferredWidth);
    // Keep the established column count and base height as the horizontal gaps shrink.
    final columnSpacing = layout.spacing * 0.75;
    final itemWidth = (width - columnSpacing * (layout.crossAxisCount - 1)) / layout.crossAxisCount;
    final compact = itemWidth < CollectionGridSize.regularMinimum;
    final textTheme = Theme.of(context).textTheme;
    const compactCoverMinimumHeight = 64.0;
    final bodyLineHeight = collectionGridLineHeight(context, textTheme.bodySmall);
    final titleStyle = collectionGridTitleStyle(textTheme, compact: compact);
    final titleHeight = collectionGridLineHeight(context, titleStyle);
    final metadataHeight =
        math.max(titleHeight, IconSizes.small) +
        titleHeight * (maxTitleLines - 1) +
        collectionGridMetadataGap +
        bodyLineHeight;
    final footerHeight =
        metadataHeight + collectionGridMetadataPadding(compact: compact) * 2 + collectionGridProgressHeight;

    // Keep room for the cover overlays or the larger title placeholder.
    final minimumCoverHeight = compact
        ? compactCoverMinimumHeight
        : IconSizes.display + Spacing.xs + bodyLineHeight * 2;
    final height = math.max(layout.itemWidth / layout.childAspectRatio, minimumCoverHeight + footerHeight);
    return (
      metrics: (compact: compact, metadataHeight: metadataHeight),
      delegate: SliverGridDelegateWithFixedCrossAxisCount(
        mainAxisExtent: height,
        crossAxisCount: layout.crossAxisCount,
        mainAxisSpacing: layout.spacing,
        crossAxisSpacing: columnSpacing,
        childAspectRatio: layout.childAspectRatio,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - padding.horizontal;
        final grid = geometry(context, width, preferredWidth: preferredWidth, maxTitleLines: maxTitleLines);

        return MediaQuery.removePadding(
          context: context,
          removeTop: true,
          child: GridView.builder(
            padding: padding,
            // Flutter 3.41 compatibility; replaced by scrollCacheExtent in 3.42+.
            // ignore: deprecated_member_use
            cacheExtent: 200,
            gridDelegate: grid.delegate,
            itemCount: itemCount,
            itemBuilder: (context, index) => itemBuilder(context, index, grid.metrics),
          ),
        );
      },
    );
  }
}
