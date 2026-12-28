import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/providers/book_storage_status_controller.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:provider/provider.dart';

/// Keep file checks and their notifications inside the lazily built item.
class BookDeviceStatusBuilder extends StatelessWidget {
  const BookDeviceStatusBuilder({super.key, required this.book, required this.builder});

  final Book? book;
  final Widget Function(BookDeviceStatus?) builder;

  @override
  Widget build(BuildContext context) {
    final book = this.book;

    if (book != null && context.watch<LibraryProvider>().isDeletingBook(book.id)) {
      return ExcludeFocus(
        child: IgnorePointer(
          child: Opacity(opacity: 0.45, child: builder(null)),
        ),
      );
    }

    if (book == null || book.isPhysical) {
      return builder(null);
    }

    final controller = context.read<BookStorageStatusController?>();

    unawaited(controller?.ensureDeviceStatus(book));

    // Clearing downloads can cancel a pending check while its status is still "checking".
    final (status, _) = context.select(
      (BookStorageStatusController? storage) => (storage?.deviceStatus(book), storage?.isCheckingDeviceStatus(book)),
    );

    return builder(status);
  }
}
