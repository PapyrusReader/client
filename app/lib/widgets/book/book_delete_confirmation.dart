import 'package:flutter/material.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/widgets/shared/destructive_confirmation.dart';

Future<bool> confirmBookDeletion(BuildContext context, Book book) => showDestructiveConfirmation(
  context: context,
  title: 'Delete book?',
  message: 'Delete "${book.title}" from your library? This cannot be undone.',
);
