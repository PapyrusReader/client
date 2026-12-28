import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/models/note.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/shared/destructive_confirmation.dart';

/// Result of note action sheet selection.
enum NoteAction { edit, delete }

/// Bottom sheet for note actions (edit, delete).
class NoteActionSheet extends StatelessWidget {
  final Note note;

  const NoteActionSheet({super.key, required this.note});

  /// Shows the action sheet and returns the selected action.
  static Future<NoteAction?> show(BuildContext context, {required Note note}) async {
    return showModalBottomSheet<NoteAction>(
      sheetAnimationStyle: AppMotion.animationStyle(context),
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => NoteActionSheet(note: note),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return AppBottomSheet(
      header: Text(
        note.title,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      contentPadding: const EdgeInsets.symmetric(vertical: Spacing.sm),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Edit action
          ListTile(
            leading: Icon(Icons.edit_outlined, color: colorScheme.onSurface),
            title: const Text('Edit note'),
            onTap: () => Navigator.of(context).pop(NoteAction.edit),
          ),

          // Delete action
          ListTile(
            leading: Icon(Icons.delete_outline, color: colorScheme.error),
            title: Text('Delete note', style: TextStyle(color: colorScheme.error)),
            onTap: () => Navigator.of(context).pop(NoteAction.delete),
          ),

          const SizedBox(height: Spacing.sm),
        ],
      ),
    );
  }
}

/// Confirmation dialog for deleting a note.
class DeleteNoteDialog {
  static Future<bool> show(BuildContext context, {required Note note}) => showDestructiveConfirmation(
    context: context,
    title: 'Delete note',
    message: 'Are you sure you want to delete "${note.title}"? This action cannot be undone.',
  );
}
