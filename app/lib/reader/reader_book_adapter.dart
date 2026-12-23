import 'dart:convert';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/note.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus_reader/papyrus_reader.dart';

final class ReaderBookAdapter {
  const ReaderBookAdapter._();

  static const locatorMetadataKey = 'reader_locator';
  static const pagesMetadataKey = 'reader_pages';

  static ReaderFormat? formatFor(BookFormat? format) {
    return switch (format) {
      BookFormat.epub => ReaderFormat.epub,
      BookFormat.pdf => ReaderFormat.pdf,
      BookFormat.mobi => ReaderFormat.mobi,
      BookFormat.azw3 => ReaderFormat.azw3,
      BookFormat.txt => ReaderFormat.txt,
      BookFormat.cbr => ReaderFormat.cbr,
      BookFormat.cbz => ReaderFormat.cbz,
      _ => null,
    };
  }

  static ReaderLocator? restoreLocator(Book book) {
    final stored = book.customMetadata?[locatorMetadataKey];

    if (stored is! Map) {
      return null;
    }

    try {
      final locator = ReaderLocator.fromJson(stored.map((key, value) => MapEntry(key.toString(), value)));
      final format = formatFor(book.fileFormat);

      if (format?.isReflowable == true && locator is! EpubReaderLocator) {
        return null;
      }

      if (format?.isReflowable == false && locator is! PdfReaderLocator) {
        return null;
      }

      return locator;
    } on FormatException {
      return null;
    }
  }

  static ReaderLocator savedLocator(Book book, {Map<String, Object?>? anchor, int? pageNumber}) {
    final format = formatFor(book.fileFormat);

    if (anchor == null) {
      if (format?.isReflowable == false && pageNumber != null && pageNumber > 0) {
        return PdfReaderLocator(
          pageIndex: pageNumber - 1,
          pageOffset: 0,
          totalProgression: book.pageCount != null && book.pageCount! > 1
              ? ((pageNumber - 1) / (book.pageCount! - 1)).clamp(0, 1)
              : 0,
        );
      }

      throw const FormatException('This item does not have an exact reading location.');
    }

    final locator = ReaderLocator.fromJson(anchor);
    final matchesFormat = switch (locator) {
      EpubReaderLocator() => format?.isReflowable == true,
      PdfReaderLocator() => format?.isReflowable == false,
    };

    if (!matchesFormat) {
      throw const FormatException('This saved location does not match the book format.');
    }

    return locator;
  }

  static ReaderLocator? noteLocator(Book? book, Note note) {
    final location = note.location;

    if (location == null || book == null || book.isPhysical) {
      return null;
    }

    try {
      return savedLocator(book, anchor: location.readerLocator, pageNumber: location.pageNumber);
    } on FormatException {
      return null;
    }
  }

  static ReaderLocator decodeLocation(Book book, String location) {
    final decoded = jsonDecode(location);

    if (decoded is! Map<String, Object?>) {
      throw const FormatException('Invalid reading location.');
    }

    return savedLocator(book, anchor: decoded);
  }

  /// Store only values that cannot be reconstructed from library metadata.
  static Map<String, Object>? pageMetadata(Book book, ReaderLocator locator, ReaderPageMap? pages) {
    if (pages == null || locator is! EpubReaderLocator) {
      return null;
    }

    if (pages.estimated && (book.pageCount ?? 0) > 0) {
      return null;
    }

    return {'number': pages.pageNumber(locator), 'count': pages.pageCount, 'estimated': pages.estimated};
  }

  static ({int number, int count, bool estimated})? displayPages(Book book) {
    final format = formatFor(book.fileFormat);

    if (book.isPhysical || format?.isReflowable == false) {
      final count = book.pageCount;
      final current = !book.isPhysical && book.displayProgress == 1 ? count : book.currentPage;

      if (current == null || count == null || current < 1 || current > count) {
        return null;
      }

      return (number: current, count: count, estimated: false);
    }

    if (format == null) {
      return null;
    }

    final saved = book.customMetadata?[pagesMetadataKey];
    final count = book.pageCount;

    if (saved case {
      'number': final int number,
      'count': final int total,
      'estimated': final bool estimated,
    } when number > 0 && number <= total && (!estimated || (count ?? 0) <= 0)) {
      // Completion changes the displayed progress while keeping the resume position.
      return (number: book.displayProgress == 1 ? total : number, count: total, estimated: estimated);
    }

    if (count == null || count <= 0) {
      return null;
    }

    final page = ReaderPageMap.estimate(book.displayProgress ?? 0, count);
    return (number: page, count: count, estimated: true);
  }

  static Book applyLocator(Book book, ReaderLocator locator, {required DateTime now, ReaderPageMap? pages}) {
    final metadata = Map<String, dynamic>.from(book.customMetadata ?? const {});
    metadata[locatorMetadataKey] = locator.toJson();
    final pageInfo = pageMetadata(book, locator, pages);

    if (pageInfo != null) {
      metadata[pagesMetadataKey] = pageInfo;
    } else {
      metadata.remove(pagesMetadataKey);
    }

    final position = _totalProgression(locator);

    final page = switch (locator) {
      EpubReaderLocator() => book.currentPage,
      PdfReaderLocator(:final pageIndex) => pageIndex + 1,
    };

    final status = book.readingStatus == LibraryReadingStatus.unread && position > 0
        ? LibraryReadingStatus.inProgress
        : book.readingStatus;

    return book.copyWith(
      currentPage: page,
      currentPosition: position,
      readingStatus: status,
      customMetadata: metadata,
      startedAt: book.startedAt ?? (position > 0 ? now : null),
      completedAt: book.completedAt,
      lastReadAt: now,
    );
  }

  static double _totalProgression(ReaderLocator locator) {
    return switch (locator) {
      EpubReaderLocator(:final totalProgression) => totalProgression,
      PdfReaderLocator(:final totalProgression) => totalProgression,
    };
  }
}
