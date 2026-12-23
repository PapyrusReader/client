import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/reader/reader_book_adapter.dart';
import 'package:papyrus/widgets/book_details/book_details_sections.dart';

/// Information grid for book metadata.
/// Displays key-value pairs like Publisher, ISBN, Format, etc.
class BookInfoGrid extends StatelessWidget {
  final Book book;

  const BookInfoGrid({super.key, required this.book});

  @override
  Widget build(BuildContext context) {
    final entries = _buildEntries();
    return BookMetadataRows(entries: entries.map((entry) => (entry.label, entry.value)).toList());
  }

  List<_InfoEntry> _buildEntries() {
    final entries = <_InfoEntry>[];
    entries.add(_InfoEntry('Format', book.formatLabel));
    final genre = book.genre;

    if (genre != null) {
      entries.add(_InfoEntry('Genre', genre));
    }

    final count = ReaderBookAdapter.displayPages(book)?.count ?? book.pageCount;

    if (count != null && count > 0) {
      entries.add(_InfoEntry('Pages', '$count'));
    }

    if (book.publisher != null && book.publisher!.isNotEmpty) {
      entries.add(_InfoEntry('Publisher', book.publisher!));
    }

    if (book.publicationDate != null) {
      entries.add(_InfoEntry('Published', DateFormat.yMMMMd().format(book.publicationDate!)));
    }

    if (book.isbn13 != null && book.isbn13!.isNotEmpty) {
      entries.add(_InfoEntry('ISBN-13', book.isbn13!));
    } else if (book.isbn != null && book.isbn!.isNotEmpty) {
      entries.add(_InfoEntry('ISBN', book.isbn!));
    }

    if (book.language != null && book.language!.isNotEmpty) {
      entries.add(_InfoEntry('Language', book.language!));
    }

    // Series
    if (book.seriesName != null && book.seriesName!.isNotEmpty) {
      final seriesValue = book.seriesNumber != null
          ? '${book.seriesName} #${_formatSeriesNumber(book.seriesNumber!)}'
          : book.seriesName!;

      entries.add(_InfoEntry('Series', seriesValue));
    } else if (book.seriesNumber != null) {
      entries.add(_InfoEntry('Series', '#${_formatSeriesNumber(book.seriesNumber!)}'));
    }

    // Rating
    if (book.rating != null) {
      entries.add(_InfoEntry('Rating', '${'★' * book.rating!}${'☆' * (5 - book.rating!)}'));
    }

    // Reading status
    if (book.readingStatus != LibraryReadingStatus.unread && book.readingStatus != LibraryReadingStatus.completed) {
      entries.add(_InfoEntry('Status', book.readingStatus.label));
    }

    // Physical location
    if (book.isPhysical && book.physicalLocation != null && book.physicalLocation!.isNotEmpty) {
      entries.add(_InfoEntry('Location', book.physicalLocation!));
    }

    // Lending
    if (book.isPhysical && book.lentTo != null && book.lentTo!.isNotEmpty) {
      final lentValue = book.lentAt != null
          ? '${book.lentTo!} (since ${DateFormat.yMMMd().format(book.lentAt!)})'
          : book.lentTo!;

      entries.add(_InfoEntry('Lent to', lentValue));
    }

    return entries;
  }

  /// Format series number: show as integer if whole, otherwise as decimal.
  static String _formatSeriesNumber(double number) {
    return number == number.roundToDouble() ? number.toInt().toString() : number.toString();
  }
}

class _InfoEntry {
  final String label;
  final String value;

  const _InfoEntry(this.label, this.value);
}
