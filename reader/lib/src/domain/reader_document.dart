import 'dart:typed_data';

import 'reader_types.dart';
import 'reader_page_map.dart';
import 'pdf_reader_tools.dart';

typedef ReaderBytesLoader = Future<Uint8List> Function();

final class ReaderDocument {
  const ReaderDocument({
    required this.id,
    required this.format,
    required this.loadBytes,
    this.title,
    this.author,
    this.pagination,
    this.initialPdfView,
    this.onPdfViewChanged,
    this.onOpenLink,
  });

  final String id;
  final ReaderFormat format;
  final String? title;
  final String? author;
  final ReaderBytesLoader loadBytes;

  /// Opt into book-wide page numbers instead of chapter layout counts.
  final ({int? pageCount, void Function(ReaderPageMap) onReady})? pagination;
  final PdfViewState? initialPdfView;
  final void Function(PdfViewState view)? onPdfViewChanged;
  final Future<void> Function(Uri uri)? onOpenLink;
}
