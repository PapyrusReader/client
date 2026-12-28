import 'package:flutter/material.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/collection_cover_preview.dart';

class DashboardCover extends StatelessWidget {
  const DashboardCover({super.key, required this.book, required this.width});

  final Book book;
  final double width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: width * 1.5,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: ExcludeSemantics(
          child: CollectionCoverPreview(
            bookId: book.id,
            title: book.title,
            imageUrl: book.coverUrl,
            mediaId: book.coverMediaId,
          ),
        ),
      ),
    );
  }
}
