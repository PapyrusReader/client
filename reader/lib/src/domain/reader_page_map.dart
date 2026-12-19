import 'reader_locator.dart';

/// Book-wide pagination for reflowable documents, calculated from content offsets.
abstract interface class ReaderPageMap {
  static const charactersPerPage = 1500;

  int get pageCount;
  bool get estimated;

  /// Fractional page position normalized to the whole book, for reading coverage.
  double pageProgress(int chapter, double chapterFraction);

  int pageNumber(EpubReaderLocator locator);

  static int estimate(double progression, int count) {
    // At an exact boundary, 0.29 * 100 can be just below 29.
    final position = progression * count;
    final nearest = position.round();
    final index = (position - nearest).abs() < 1e-9
        ? nearest
        : position.floor();
    return index.clamp(0, count - 1) + 1;
  }
}
