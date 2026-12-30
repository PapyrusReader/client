import 'dart:async';

import 'package:flutter/material.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/shared/persistent_save.dart';

/// Supply [onConfirm] for writes that must succeed before the dialog closes.
Future<bool> showDestructiveConfirmation({
  required BuildContext context,
  required String title,
  String? message,
  String actionLabel = 'Delete',
  FutureOr<void> Function()? onConfirm,
  String? failureMessage,
}) async {
  final confirmed = await showDialog<bool>(
    // Use the app's button sizes even when opened from a sheet with its own theme.
    context: Navigator.of(context, rootNavigator: true).context,
    animationStyle: AppMotion.animationStyle(context),
    builder: (_) => _DestructiveConfirmation(
      title: title,
      message: message,
      actionLabel: actionLabel,
      onConfirm: onConfirm,
      failureMessage: failureMessage,
    ),
  );

  return confirmed ?? false;
}

class _DestructiveConfirmation extends StatefulWidget {
  const _DestructiveConfirmation({
    required this.title,
    required this.message,
    required this.actionLabel,
    required this.onConfirm,
    required this.failureMessage,
  });

  final String title;
  final String? message;
  final String actionLabel;
  final FutureOr<void> Function()? onConfirm;
  final String? failureMessage;

  @override
  State<_DestructiveConfirmation> createState() => _DestructiveConfirmationState();
}

class _DestructiveConfirmationState extends State<_DestructiveConfirmation>
    with PersistentSave<_DestructiveConfirmation> {
  Future<void> _confirm() async {
    final action = widget.onConfirm;

    if (action != null && !await persist(action, failureMessage: widget.failureMessage)) {
      return;
    }

    if (mounted && ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return PopScope<bool>(
      canPop: !isSaving,
      child: AlertDialog(
        scrollable: true,
        title: Text(widget.title),
        content: widget.message == null ? null : Text(widget.message!),
        actions: [
          TextButton(onPressed: isSaving ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: isSaving ? null : _confirm,
            style: FilledButton.styleFrom(backgroundColor: colors.error, foregroundColor: colors.onError),
            child: Text(widget.actionLabel),
          ),
        ],
      ),
    );
  }
}
