import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';

/// Actions for the current book selection.
class BulkActionBar extends StatelessWidget {
  final bool enabled;
  final VoidCallback? onAddToShelf;
  final VoidCallback? onManageTopics;
  final VoidCallback? onChangeStatus;
  final VoidCallback? onToggleFavorite;
  final VoidCallback? onDelete;
  final VoidCallback? onRemoveFromShelf;

  const BulkActionBar({
    super.key,
    this.enabled = true,
    this.onAddToShelf,
    this.onManageTopics,
    this.onChangeStatus,
    this.onToggleFavorite,
    this.onDelete,
    this.onRemoveFromShelf,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          icon: const Icon(Icons.folder_outlined),
          tooltip: 'Add to shelf',
          onPressed: enabled ? onAddToShelf : null,
        ),
        const SizedBox(width: Spacing.xs),
        IconButton(
          icon: const Icon(Icons.label_outline),
          tooltip: 'Manage topics',
          onPressed: enabled ? onManageTopics : null,
        ),
        const SizedBox(width: Spacing.xs),
        IconButton(
          icon: const Icon(Icons.auto_stories_outlined),
          tooltip: 'Change reading status',
          onPressed: enabled ? onChangeStatus : null,
        ),
        const SizedBox(width: Spacing.xs),
        IconButton(
          icon: const Icon(Icons.favorite_border),
          tooltip: 'Toggle favorite',
          onPressed: enabled ? onToggleFavorite : null,
        ),
        const SizedBox(width: Spacing.xs),
        IconButton(
          icon: onRemoveFromShelf == null
              ? Icon(Icons.delete_outline, color: enabled ? Theme.of(context).colorScheme.error : null)
              : const Icon(Icons.playlist_remove),
          tooltip: onRemoveFromShelf == null ? 'Delete' : 'Remove from shelf',
          onPressed: enabled ? onRemoveFromShelf ?? onDelete : null,
        ),
      ],
    );
  }
}
