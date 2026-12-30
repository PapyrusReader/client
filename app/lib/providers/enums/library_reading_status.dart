import 'package:flutter/material.dart';

enum LibraryReadingStatus {
  unread('Unread', Icons.book_outlined),
  inProgress('Reading', Icons.auto_stories_outlined),
  paused('Paused', Icons.pause_circle_outline),
  completed('Completed', Icons.check_circle_outline),
  abandoned('Abandoned', Icons.cancel_outlined);

  const LibraryReadingStatus(this.label, this.icon);

  final String label;
  final IconData icon;
}
