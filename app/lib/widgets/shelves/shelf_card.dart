import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:papyrus/models/shelf.dart' show CoverPreview, Shelf;
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/collection_cover_preview.dart';
import 'package:papyrus/widgets/library/collection_grid_card.dart';
import 'package:papyrus/widgets/library/collection_grid_card_body.dart';
import 'package:papyrus/widgets/library/collection_line_height.dart';
import 'package:papyrus/themes/app_motion.dart';

/// Card widget for displaying a shelf in grid or list view.
///
/// Shows shelf name, book count, color indicator, and cover previews.
class ShelfCard extends StatefulWidget {
  static const _listIconSize = 48.0;

  static double listExtent(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final title = collectionLineHeight(context, theme.titleMedium?.copyWith(fontWeight: FontWeight.w600));
    final description = collectionLineHeight(context, theme.bodySmall);
    final content = math.max(_listIconSize, title + 2 + description);
    return content.ceilToDouble() + 2 * Spacing.sm + 1;
  }

  /// The shelf data to display.
  final Shelf shelf;

  /// Called when the card is tapped.
  final VoidCallback? onTap;

  /// Called when the more menu is tapped.
  final VoidCallback? onMoreTap;

  /// Called when the card is long-pressed.
  final VoidCallback? onLongPress;

  /// Whether to show as list item (vs grid card).
  final bool isListItem;
  final bool compact;

  const ShelfCard({
    super.key,
    required this.shelf,
    this.onTap,
    this.onMoreTap,
    this.onLongPress,
    this.isListItem = false,
    this.compact = false,
  });

  @override
  State<ShelfCard> createState() => _ShelfCardState();
}

class _ShelfCardState extends State<ShelfCard> {
  bool _isHovered = false;
  bool _titleFocused = false;

  bool get _isDesktop => MediaQuery.of(context).size.width >= Breakpoints.desktopSmall;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: widget.isListItem ? _buildListItem(context) : _buildGridCard(context),
    );
  }

  Widget _buildGridCard(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final shelfColor = widget.shelf.color ?? colorScheme.primary;

    return CollectionGridCard(
      child: InkWell(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        onFocusChange: (focused) => setState(() => _titleFocused = focused),
        child: CollectionGridCardBody(
          maxTitleLines: 1,
          title: widget.shelf.name,
          subtitle: widget.shelf.bookCountLabel,
          compact: widget.compact,
          titleFocused: _titleFocused,
          leading: Icon(widget.shelf.displayIcon, size: IconSizes.small, color: shelfColor),
          preview: Stack(
            fit: StackFit.expand,
            children: [
              _buildCoverMosaic(context, shelfColor),
              if (_isDesktop && widget.onMoreTap != null)
                Positioned(
                  top: Spacing.xs,
                  right: Spacing.xs,
                  child: AnimatedOpacity(
                    key: ValueKey(AppMotion.disabled(context)),
                    opacity: _isHovered ? 1.0 : 0.0,
                    duration: AppMotion.duration(context, const Duration(milliseconds: 150)),
                    child: _buildMoreButton(context),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Builds a 2x2 mosaic.
  ///
  /// Adapts layout based on available covers:
  /// - 4+: 2x2 grid
  /// - 3: top row = 2, bottom = 1 spanning full width
  /// - 2: side by side, full height
  /// - 1: single cover fills the area
  /// - 0: shelf color gradient with centered icon
  Widget _buildCoverMosaic(BuildContext context, Color shelfColor) {
    final colorScheme = Theme.of(context).colorScheme;
    final covers = widget.shelf.coverPreviews;
    const double gap = 2.0;

    if (covers.isEmpty) {
      return Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [shelfColor.withValues(alpha: 0.3), shelfColor.withValues(alpha: 0.15)],
          ),
        ),
        child: Center(
          child: Icon(
            widget.shelf.displayIcon,
            size: widget.compact ? IconSizes.medium : IconSizes.display,
            color: shelfColor.withValues(alpha: 0.6),
          ),
        ),
      );
    }

    if (covers.length == 1) {
      return _buildCoverImage(covers[0]);
    }

    if (covers.length == 2) {
      return Container(
        color: colorScheme.surfaceContainerHighest,
        child: Row(
          children: [
            Expanded(child: _buildCoverImage(covers[0])),
            const SizedBox(width: gap),
            Expanded(child: _buildCoverImage(covers[1])),
          ],
        ),
      );
    }

    if (covers.length == 3) {
      return Container(
        color: colorScheme.surfaceContainerHighest,
        child: Column(
          children: [
            Expanded(
              child: Row(
                children: [
                  Expanded(child: _buildCoverImage(covers[0])),
                  const SizedBox(width: gap),
                  Expanded(child: _buildCoverImage(covers[1])),
                ],
              ),
            ),
            const SizedBox(height: gap),
            Expanded(child: _buildCoverImage(covers[2])),
          ],
        ),
      );
    }

    // 4+ covers: 2x2 grid
    return Container(
      color: colorScheme.surfaceContainerHighest,
      child: Column(
        children: [
          Expanded(
            child: Row(
              children: [
                Expanded(child: _buildCoverImage(covers[0])),
                const SizedBox(width: gap),
                Expanded(child: _buildCoverImage(covers[1])),
              ],
            ),
          ),
          const SizedBox(height: gap),
          Expanded(
            child: Row(
              children: [
                Expanded(child: _buildCoverImage(covers[2])),
                const SizedBox(width: gap),
                Expanded(child: _buildCoverImage(covers[3])),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCoverImage(CoverPreview cover) {
    return CollectionCoverPreview(
      bookId: cover.bookId,
      imageUrl: cover.url,
      mediaId: cover.mediaId,
      title: cover.title,
    );
  }

  Widget _buildMoreButton(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Material(
      color: colorScheme.scrim.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(AppRadius.full),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.full),
        onTap: widget.onMoreTap,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(Icons.more_vert, size: IconSizes.small, color: Colors.white),
        ),
      ),
    );
  }

  Widget _buildListItem(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final shelfColor = widget.shelf.color ?? colorScheme.primary;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: colorScheme.outlineVariant)),
          ),
          child: Row(
            children: [
              // Color indicator and icon
              Container(
                width: ShelfCard._listIconSize,
                height: ShelfCard._listIconSize,
                decoration: BoxDecoration(
                  color: shelfColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: shelfColor.withValues(alpha: 0.3)),
                ),
                child: Icon(widget.shelf.displayIcon, color: shelfColor),
              ),
              const SizedBox(width: Spacing.md),
              // Shelf info
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.shelf.name,
                      style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      widget.shelf.description ?? widget.shelf.bookCountLabel,
                      style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              // Book count badge
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(AppRadius.full),
                ),
                child: Text(
                  '${widget.shelf.bookCount}',
                  style: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              // More button (desktop hover only)
              if (_isDesktop && widget.onMoreTap != null)
                AnimatedOpacity(
                  key: ValueKey(AppMotion.disabled(context)),
                  opacity: _isHovered ? 1.0 : 0.0,
                  duration: AppMotion.duration(context, const Duration(milliseconds: 150)),
                  child: IconButton(
                    icon: const Icon(Icons.more_vert),
                    iconSize: IconSizes.action,
                    onPressed: widget.onMoreTap,
                    tooltip: 'More options',
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
