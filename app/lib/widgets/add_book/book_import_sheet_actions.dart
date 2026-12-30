import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/bottom_sheet_actions.dart';

/// Import uses the same footer actions as the other bottom sheets.
class BookImportSheetActions extends StatelessWidget {
  const BookImportSheetActions({super.key, required this.primary, this.secondary, this.error});

  final Widget primary;
  final Widget? secondary;
  final String? error;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (error != null) ...[InlineError(error!), const SizedBox(height: Spacing.sm)],
      BottomSheetActions(primary: primary, secondary: secondary),
    ],
  );
}
