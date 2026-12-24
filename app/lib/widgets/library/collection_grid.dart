import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/collection_grid_layout.dart';
import 'package:papyrus/widgets/library/collection_line_height.dart';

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

  static const cacheExtent = kIsWeb ? 64.0 : 200.0;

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
    final bodyLineHeight = collectionLineHeight(context, textTheme.bodySmall);
    final titleStyle = collectionGridTitleStyle(textTheme, compact: compact);
    final titleHeight = collectionLineHeight(context, titleStyle);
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
      delegate: _CollectionGridDelegate(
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
            // Flutter 3.41 compatibility. Replaced by scrollCacheExtent in 3.42+.
            // ignore: deprecated_member_use
            cacheExtent: cacheExtent,
            gridDelegate: grid.delegate,
            itemCount: itemCount,
            itemBuilder: (context, index) => itemBuilder(context, index, grid.metrics),
          ),
        );
      },
    );
  }
}

class _CollectionGridDelegate extends SliverGridDelegateWithFixedCrossAxisCount {
  const _CollectionGridDelegate({
    required super.crossAxisCount,
    required super.mainAxisExtent,
    required super.mainAxisSpacing,
    required super.crossAxisSpacing,
    required super.childAspectRatio,
  });

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final layout = super.getLayout(constraints);
    return kIsWeb ? _IncrementalGridLayout(layout, crossAxisCount, mainAxisExtent! + mainAxisSpacing) : layout;
  }
}

/// Spread the cost of mounting and releasing a row over its scroll distance.
/// The cached range always includes complete visible rows plus at most one
/// partial row on either side. Tile positions and scrollbar extents stay fixed.
class _IncrementalGridLayout implements SliverGridLayout {
  const _IncrementalGridLayout(this.layout, this.columns, this.rowStride);

  final SliverGridLayout layout;
  final int columns;
  final double rowStride;

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) {
    return math.max(0, (scrollOffset * columns / rowStride).floor() - columns + 1);
  }

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) {
    return math.max(0, (scrollOffset * columns / rowStride).ceil() + columns - 2);
  }

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) => layout.getGeometryForChildIndex(index);

  @override
  double computeMaxScrollOffset(int childCount) => layout.computeMaxScrollOffset(childCount);
}
