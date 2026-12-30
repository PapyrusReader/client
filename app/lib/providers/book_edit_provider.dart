import 'package:flutter/foundation.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/services/metadata_service.dart';

/// State for metadata fetch operations.
enum MetadataFetchState { idle, loading, success, error }

/// Provider for book edit page state management.
class BookEditProvider extends ChangeNotifier {
  DataStore? _dataStore;
  BookRepository? _repository;
  final MetadataService _metadataService;
  final bool _ownsMetadataService;

  // Book state
  Book? _originalBook;
  Book? _editedBook;
  bool _isLoading = false;
  bool _isSaving = false;
  String? _error;

  // Metadata fetch state
  MetadataFetchState _fetchState = MetadataFetchState.idle;
  List<BookMetadataResult> _fetchedResults = [];
  String? _fetchError;
  ({String query, MetadataSource source, bool isIsbn})? _metadataSearch;
  int _metadataPage = 1;
  int? _metadataTotalResults;
  bool _hasNextMetadataPage = false;
  int _metadataRequest = 0;

  // Cover image state (for uploaded files)
  Uint8List? _coverImageBytes;

  BookEditProvider({MetadataService? metadataService})
    : _metadataService = metadataService ?? MetadataService(),
      _ownsMetadataService = metadataService == null;

  Book? get originalBook => _originalBook;
  Book? get editedBook => _editedBook;
  bool get isLoading => _isLoading;
  bool get isSaving => _isSaving;
  String? get error => _error;
  bool get hasBook => _editedBook != null;

  MetadataFetchState get fetchState => _fetchState;
  List<BookMetadataResult> get fetchedResults => _fetchedResults;
  String? get fetchError => _fetchError;
  int get metadataPage => _metadataPage;
  int? get metadataTotalResults => _metadataTotalResults;
  int get metadataResultStart => (_metadataPage - 1) * MetadataService.pageSize + 1;
  int get metadataResultEnd => metadataResultStart + _fetchedResults.length - 1;
  bool get hasPreviousMetadataPage => _metadataPage > 1;
  bool get hasNextMetadataPage => _hasNextMetadataPage;
  bool get isFetching => _fetchState == MetadataFetchState.loading;
  Uint8List? get coverImageBytes => _coverImageBytes;
  bool get hasLocalCoverImage => _coverImageBytes != null;

  /// Whether there are unsaved changes.
  bool get hasUnsavedChanges {
    if (_originalBook == null || _editedBook == null) {
      return false;
    }
    // Check for local cover image as well

    if (_coverImageBytes != null) {
      return true;
    }

    return _originalBook != _editedBook;
  }

  /// Whether the form can be saved.
  bool get canSave => hasUnsavedChanges && !_isSaving;

  /// Set the data store reference.
  void setDataStore(DataStore dataStore) {
    _dataStore = dataStore;
  }

  /// Load a book for editing.
  Future<void> loadBook(String bookId) async {
    if (_dataStore == null) {
      _error = 'Data store not initialized';
      notifyListeners();
      return;
    }

    _isLoading = true;
    _error = null;
    notifyListeners();

    try {
      final dataStore = _dataStore!;
      var repository = dataStore.requireBookRepository();
      var book = dataStore.getBook(bookId) ?? await repository.getById(bookId);

      if (book == null && (!dataStore.isLoaded || !dataStore.isBookRepositoryCurrent(repository))) {
        await dataStore.waitUntilLoaded();
        // Startup may have replaced the temporary store with the persisted library.
        repository = dataStore.requireBookRepository();
        book = dataStore.getBook(bookId) ?? await repository.getById(bookId);
      }

      _repository = repository;

      if (book == null) {
        _error = 'Book not found';
      } else {
        _originalBook = book;
        _editedBook = book;
      }
    } catch (_) {
      _error = 'Failed to load book. Please try again.';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Save the edited book to the data store.
  Future<bool> save() async {
    if (_dataStore == null || _editedBook == null) {
      return false;
    }

    _isSaving = true;
    _error = null;
    notifyListeners();

    try {
      final bookToSave = _editedBook!;
      await _dataStore!.updateBookAndWait(bookToSave, previous: _originalBook, repository: _repository);
      _originalBook = bookToSave;
      _coverImageBytes = null;
      _isSaving = false;
      notifyListeners();
      return true;
    } catch (_) {
      _error = 'Failed to save book. Please try again.';
      _isSaving = false;
      notifyListeners();
      return false;
    }
  }

  /// Revert all changes to the original book.
  void revertChanges() {
    if (_originalBook != null) {
      _editedBook = _originalBook;
      _coverImageBytes = null;
      notifyListeners();
    }
  }

  void updateTitle(String value) {
    if (_editedBook == null) {
      return;
    }

    _editedBook = _editedBook!.copyWith(title: value);
    notifyListeners();
  }

  void updateSubtitle(String? value) {
    if (_editedBook == null) {
      return;
    }

    final shouldClear = value == null || value.isEmpty;
    _editedBook = _editedBook!.copyWith(subtitle: shouldClear ? null : value, clearSubtitle: shouldClear);
    notifyListeners();
  }

  void updateAuthor(String value) {
    if (_editedBook == null) {
      return;
    }

    _editedBook = _editedBook!.copyWith(author: value);
    notifyListeners();
  }

  void updateCoAuthors(List<String> value) {
    if (_editedBook == null) {
      return;
    }

    _editedBook = _editedBook!.copyWith(coAuthors: value);
    notifyListeners();
  }

  void updateGenre(String value) {
    final book = _editedBook;

    if (book == null) {
      return;
    }

    final metadata = Map<String, dynamic>.from(book.customMetadata ?? {});
    final genre = value.trim();

    if (genre.isEmpty) {
      metadata.remove('genre');
    } else {
      metadata['genre'] = genre;
    }

    _editedBook = book.copyWith(customMetadata: metadata);
    notifyListeners();
  }

  void updatePublisher(String? value) {
    if (_editedBook == null) {
      return;
    }

    final shouldClear = value == null || value.isEmpty;
    _editedBook = _editedBook!.copyWith(publisher: shouldClear ? null : value, clearPublisher: shouldClear);
    notifyListeners();
  }

  void updateLanguage(String? value) {
    if (_editedBook == null) {
      return;
    }

    final shouldClear = value == null || value.isEmpty;
    _editedBook = _editedBook!.copyWith(language: shouldClear ? null : value, clearLanguage: shouldClear);
    notifyListeners();
  }

  void updatePageCount(int? value) {
    if (_editedBook == null) {
      return;
    }

    _editedBook = _editedBook!.copyWith(pageCount: value, clearPageCount: value == null);
    notifyListeners();
  }

  void updateIsbn(String? value) {
    if (_editedBook == null) {
      return;
    }

    final shouldClear = value == null || value.isEmpty;
    _editedBook = _editedBook!.copyWith(isbn: shouldClear ? null : value, clearIsbn: shouldClear);
    notifyListeners();
  }

  void updateIsbn13(String? value) {
    if (_editedBook == null) {
      return;
    }

    final shouldClear = value == null || value.isEmpty;
    _editedBook = _editedBook!.copyWith(isbn13: shouldClear ? null : value, clearIsbn13: shouldClear);
    notifyListeners();
  }

  void updateDescription(String? value) {
    if (_editedBook == null) {
      return;
    }

    final shouldClear = value == null || value.isEmpty;
    _editedBook = _editedBook!.copyWith(description: shouldClear ? null : value, clearDescription: shouldClear);
    notifyListeners();
  }

  void updateCoverUrl(String? value) {
    if (_editedBook == null) {
      return;
    }

    final shouldClear = value == null || value.isEmpty;
    _editedBook = _editedBook!.copyWith(coverUrl: shouldClear ? null : value, clearCoverUrl: shouldClear);
    // Clear local bytes when URL is set

    if (value != null && value.isNotEmpty) {
      _coverImageBytes = null;
    }

    notifyListeners();
  }

  /// Update cover from uploaded file bytes.
  void updateCoverFromFile(Uint8List? bytes) {
    _coverImageBytes = bytes;
    // Clear URL when file is uploaded

    if (bytes != null && _editedBook != null) {
      _editedBook = _editedBook!.copyWith(clearCoverUrl: true);
    }

    notifyListeners();
  }

  void updatePublicationDate(DateTime? value) {
    if (_editedBook == null) {
      return;
    }

    _editedBook = _editedBook!.copyWith(publicationDate: value, clearPublicationDate: value == null);
    notifyListeners();
  }

  void updateRating(int? value) {
    if (_editedBook == null) {
      return;
    }

    _editedBook = _editedBook!.copyWith(rating: value, clearRating: value == null);
    notifyListeners();
  }

  void updateSeriesName(String? value) {
    if (_editedBook == null) {
      return;
    }

    final shouldClear = value == null || value.isEmpty;
    _editedBook = _editedBook!.copyWith(seriesName: shouldClear ? null : value, clearSeriesName: shouldClear);
    notifyListeners();
  }

  void updateSeriesNumber(double? value) {
    if (_editedBook == null) {
      return;
    }

    _editedBook = _editedBook!.copyWith(seriesNumber: value, clearSeriesNumber: value == null);
    notifyListeners();
  }

  void updateIsPhysical(bool value) {
    if (_editedBook == null) {
      return;
    }

    _editedBook = _editedBook!.copyWith(isPhysical: value);
    notifyListeners();
  }

  void updatePhysicalLocation(String? value) {
    if (_editedBook == null) {
      return;
    }

    final shouldClear = value == null || value.isEmpty;

    _editedBook = _editedBook!.copyWith(
      physicalLocation: shouldClear ? null : value,
      clearPhysicalLocation: shouldClear,
    );

    notifyListeners();
  }

  void updateLentTo(String? value) {
    if (_editedBook == null) {
      return;
    }

    final shouldClear = value == null || value.isEmpty;
    _editedBook = _editedBook!.copyWith(lentTo: shouldClear ? null : value, clearLentTo: shouldClear);
    notifyListeners();
  }

  void updateLentAt(DateTime? value) {
    if (_editedBook == null) {
      return;
    }

    _editedBook = _editedBook!.copyWith(lentAt: value, clearLentAt: value == null);
    notifyListeners();
  }

  Future<void> searchMetadata(String query, {required MetadataSource source}) {
    return _startMetadataSearch(query, source: source, isIsbn: false);
  }

  Future<void> searchMetadataByIsbn(String isbn, {required MetadataSource source}) {
    return _startMetadataSearch(isbn, source: source, isIsbn: true);
  }

  Future<void> _startMetadataSearch(String query, {required MetadataSource source, required bool isIsbn}) async {
    if (query.trim().isEmpty) {
      return;
    }

    _metadataSearch = (query: query.trim(), source: source, isIsbn: isIsbn);
    _metadataPage = 1;
    _metadataTotalResults = null;
    _hasNextMetadataPage = false;
    _fetchedResults = [];
    await _fetchMetadataPage(1);
  }

  Future<void> loadMetadataPage(int page) async {
    if (isFetching || page < 1 || page == _metadataPage || page > _metadataPage + 1) {
      return;
    }

    if (page > _metadataPage && !_hasNextMetadataPage) {
      return;
    }

    await _fetchMetadataPage(page);
  }

  Future<void> _fetchMetadataPage(int page) async {
    final search = _metadataSearch;

    if (search == null) {
      return;
    }

    final request = ++_metadataRequest;
    _fetchState = MetadataFetchState.loading;
    _fetchError = null;
    notifyListeners();

    try {
      final result = search.isIsbn
          ? await _metadataService.searchByIsbn(search.query, search.source, page: page)
          : await _metadataService.search(search.query, search.source, page: page);

      if (request != _metadataRequest) {
        return;
      }

      if (result.results.isEmpty && page > _metadataPage) {
        // Providers can overestimate totals. Keep the last non-empty page available.
        _hasNextMetadataPage = false;
        _metadataTotalResults = metadataResultEnd;
        _fetchState = MetadataFetchState.success;
      } else {
        _fetchedResults = result.results;
        _metadataPage = page;
        _metadataTotalResults = result.totalResults;
        final total = result.totalResults;

        _hasNextMetadataPage =
            result.results.length == MetadataService.pageSize && (total == null || metadataResultEnd < total);

        _fetchState = result.results.isEmpty ? MetadataFetchState.error : MetadataFetchState.success;

        if (result.results.isEmpty) {
          _fetchError = search.isIsbn ? 'No results found for ISBN' : 'No results found';
        }
      }
    } catch (error) {
      if (request != _metadataRequest) {
        return;
      }

      _fetchState = MetadataFetchState.error;
      if (error is MetadataSearchException) {
        _fetchError = error.message;
      } else {
        _fetchError = _fetchedResults.isEmpty
            ? 'Could not fetch metadata. Check your connection and try again.'
            : 'Could not load this page. Your current results are still available; try again.';
      }
    }

    notifyListeners();
  }

  /// Try to parse a date string in various formats (yyyy-MM-dd, yyyy-MM, yyyy).
  DateTime? _tryParseDate(String? dateStr) {
    if (dateStr == null || dateStr.isEmpty) {
      return null;
    }
    // Try full date: yyyy-MM-dd

    final fullDate = DateTime.tryParse(dateStr);

    if (fullDate != null) {
      return fullDate;
    }
    // Try year-month: yyyy-MM

    if (RegExp(r'^\d{4}-\d{2}$').hasMatch(dateStr)) {
      return DateTime.tryParse('$dateStr-01');
    }
    // Try year only: yyyy

    final year = int.tryParse(dateStr);

    if (year != null && year > 0 && year < 10000) {
      return DateTime(year);
    }

    return null;
  }

  /// Apply fetched metadata to the edited book.
  void applyMetadata(BookMetadataResult result) {
    if (_editedBook == null) {
      return;
    }

    final parsedDate = _tryParseDate(result.publishedDate);

    _editedBook = _editedBook!.copyWith(
      title: result.title ?? _editedBook!.title,
      subtitle: result.subtitle ?? _editedBook!.subtitle,
      author: result.primaryAuthor.isNotEmpty ? result.primaryAuthor : _editedBook!.author,
      coAuthors: result.coAuthors.isNotEmpty ? result.coAuthors : _editedBook!.coAuthors,
      publisher: result.publisher ?? _editedBook!.publisher,
      language: result.language ?? _editedBook!.language,
      pageCount: result.pageCount ?? _editedBook!.pageCount,
      isbn: result.isbn ?? _editedBook!.isbn,
      isbn13: result.isbn13 ?? _editedBook!.isbn13,
      description: result.description ?? _editedBook!.description,
      coverUrl: result.coverUrl ?? _editedBook!.coverUrl,
      publicationDate: parsedDate ?? _editedBook!.publicationDate,
    );

    // Clear fetch results after applying
    clearFetchedResults();
    notifyListeners();
  }

  /// Clear fetched metadata results.
  void clearFetchedResults() {
    _metadataRequest++;
    _metadataSearch = null;
    _metadataPage = 1;
    _metadataTotalResults = null;
    _hasNextMetadataPage = false;
    _fetchState = MetadataFetchState.idle;
    _fetchedResults = [];
    _fetchError = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _metadataRequest++;

    if (_ownsMetadataService) {
      _metadataService.close();
    }

    super.dispose();
  }
}
