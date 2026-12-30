import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/destructive_confirmation.dart';

Future<bool> showAcquisitionConfirmationDialog({
  required BuildContext context,
  required String title,
  required String message,
  required String actionLabel,
}) => showDestructiveConfirmation(
  context: context,
  title: title,
  message: message,
  actionLabel: actionLabel,
);
