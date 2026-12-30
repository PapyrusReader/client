import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/utils/text_utils.dart';
import 'package:papyrus/themes/app_motion.dart';

/// Bottom sheet for changing reading status of multiple books.
class BulkStatusSheet extends StatelessWidget {
  final int bookCount;
  final void Function(LibraryReadingStatus status) onStatusSelected;

  const BulkStatusSheet({super.key, required this.bookCount, required this.onStatusSelected});

  /// Show as a bottom sheet on mobile.
  static Future<void> show(
    BuildContext context, {
    required int bookCount,
    required void Function(LibraryReadingStatus status) onStatusSelected,
  }) {
    return showModalBottomSheet(
      sheetAnimationStyle: AppMotion.animationStyle(context),
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.bottomSheet)),
      ),
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => BulkStatusSheet(bookCount: bookCount, onStatusSelected: onStatusSelected),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppBottomSheet(
      header: Text(
        'Change reading status for $bookCount ${maybePluralize(bookCount, "book")}',
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: Spacing.sm, vertical: Spacing.md),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final status in LibraryReadingStatus.values)
            ListTile(
              leading: Icon(status.icon),
              title: Text(status.label),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(24))),
              onTap: () {
                Navigator.pop(context);
                onStatusSelected(status);
              },
              contentPadding: const EdgeInsets.symmetric(horizontal: Spacing.md),
            ),
        ],
      ),
    );
  }
}
