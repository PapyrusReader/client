import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/services/reading_device_identity.dart';
import 'dart:async';
import 'package:uuid/uuid.dart';
import 'package:papyrus/data/repositories/tracking_repository.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/goal_period_record.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';

import 'package:flutter/foundation.dart';
import 'package:papyrus/data/book_relations.dart';
import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/data/repositories/library_repository.dart';
import 'package:papyrus/models/annotation.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/book_shelf_relation.dart';
import 'package:papyrus/models/book_tag_relation.dart';
import 'package:papyrus/models/bookmark.dart';
import 'package:papyrus/models/note.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/models/reading_session.dart';
import 'package:papyrus/models/series.dart';
import 'package:papyrus/models/shelf.dart';
import 'package:papyrus/models/tag.dart';

/// Central in-memory data store - the single source of truth.
/// All repositories read from and write to this store.
class DataStore extends ChangeNotifier {
  DataStore({BookRepository? bookRepository}) {
    final repository = bookRepository ?? InMemoryBookRepository();
    _bookRepository = repository;
    _listenRepository(repository);
  }

  // Primary data collections (keyed by ID)
  final Map<String, Book> _books = {};
  final Map<String, Shelf> _shelves = {};
  final Map<String, Tag> _tags = {};
  final Map<String, Series> _series = {};
  final Map<String, Annotation> _annotations = {};
  final Map<String, Note> _notes = {};
  final Map<String, Bookmark> _bookmarks = {};
  final Map<String, ReadingSession> _readingSessions = {};
  final Map<String, ReadingGoal> _readingGoals = {};
  final Map<String, ReadingActivity> _activities = {};
  final Map<String, Book> _removedBooks = {};
  final Map<String, GoalPeriodRecord> _goalPeriods = {};

  TrackingRepository? get trackingRepository => _bookRepository is TrackingRepositoryOwner
      ? (_bookRepository as TrackingRepositoryOwner).trackingRepository
      : null;

  ActivityRepository? _history;
  ActivityRepository? get history => _history;
  Set<String> _readBookIds = const {};
  Set<String> get booksWithHistory => {..._readBookIds, ..._localHistoryIds};
  bool hasHistory(String id) => _readBookIds.contains(id) || _localHistoryIds.contains(id);

  Iterable<String> get _localHistoryIds =>
      readingActivities.where((entry) => entry.kind != 'reversal').map((entry) => entry.bookId);

  DateTime? _statisticsResetAt;
  DateTime? get statisticsResetAt => _statisticsResetAt;

  bool isAfterStatisticsReset(DateTime time) => _statisticsResetAt == null || time.isAfter(_statisticsResetAt!);

  /// Database snapshots retain completion changes and pending writes here.
  /// For reading intervals, query [history] when available.
  List<ReadingActivity> get readingActivities {
    final cutoff = _statisticsResetAt;

    if (cutoff == null) {
      return _activities.values.toList();
    }

    return [
      for (final activity in _activities.values)
        if (activity.endTime.isAfter(cutoff))
          if (activity.startTime.isBefore(cutoff)) activity.fromCutoff(cutoff) else activity,
    ];
  }

  List<ReadingActivity> get effectiveReadingActivities => effectiveActivities(readingActivities);
  Iterable<GoalPeriodRecord> get storedGoalPeriods =>
      _goalPeriods.values.where((record) => isAfterStatisticsReset(record.definition.endDate));
  Iterable<ReadingGoal> get storedGoals => _readingGoals.values;
  List<GoalPeriodRecord> get goalPeriods => storedGoalPeriods.toList();
  List<ReadingGoal> get goalDefinitions => storedGoals.toList();

  // Junction table data
  final _bookShelfRelations = BookRelations<BookShelfRelation>(
    bookId: (row) => row.bookId,
    groupId: (row) => row.shelfId,
  );
  final _bookTagRelations = BookRelations<BookTagRelation>(bookId: (row) => row.bookId, groupId: (row) => row.tagId);

  Future<void> Function(Book book)? beforeBookDelete;
  Future<void> Function(Map<String, String> hashesByBook, Future<void> Function() commit)? withBookExclusions;

  bool _isLoaded = false;
  Object? _libraryLoadError;
  bool _disposed = false;
  BookRepository? _bookRepository;
  StreamSubscription<List<Book>>? _bookSubscription;
  StreamSubscription<LibrarySnapshot>? _librarySubscription;

  LibraryRepository? get libraryRepository {
    final repository = _bookRepository;
    return repository is LibraryRepository ? repository as LibraryRepository : null;
  }

  void _listenRepository(BookRepository repository) {
    if (repository is LibraryRepository) {
      final snapshots = repository is IndexedLibrary
          ? (repository as IndexedLibrary).watchLibraryIndex()
          : (repository as LibraryRepository).watchLibrary();
      _librarySubscription = snapshots.listen(
        _replaceLibrary,
        onError: (Object error, StackTrace stack) =>
            FlutterError.reportError(FlutterErrorDetails(exception: error, stack: stack, library: 'papyrus library')),
      );
    } else {
      _bookSubscription = repository.watchAll().listen(replaceBooksFromSync);
    }
  }

  void _replaceLibrary(LibrarySnapshot snapshot) {
    if (_disposed) {
      return;
    }

    _shelves
      ..clear()
      ..addEntries(snapshot.shelves.map((value) => MapEntry(value.id, value)));

    _tags
      ..clear()
      ..addEntries(snapshot.tags.map((value) => MapEntry(value.id, value)));

    _notes
      ..clear()
      ..addEntries(snapshot.notes.map((value) => MapEntry(value.id, value)));

    _annotations
      ..clear()
      ..addEntries(snapshot.annotations.map((value) => MapEntry(value.id, value)));

    _bookmarks
      ..clear()
      ..addEntries(snapshot.bookmarks.map((value) => MapEntry(value.id, value)));

    _bookShelfRelations.replace(snapshot.bookShelves);

    _bookTagRelations.replace(snapshot.bookTags);

    _readingGoals
      ..clear()
      ..addEntries(snapshot.goals.map((value) => MapEntry(value.id, value)));

    _removedBooks
      ..clear()
      ..addAll(snapshot.removedBooks);

    _history = snapshot.history;
    _readBookIds = snapshot.readBookIds;
    _activities
      ..clear()
      ..addEntries(snapshot.activities.map((value) => MapEntry(value.id, value)));

    _goalPeriods
      ..clear()
      ..addEntries(snapshot.goalPeriods.map((value) => MapEntry(value.id, value)));

    if (snapshot.books.isEmpty) {
      _series.clear();
    }

    _statisticsResetAt = snapshot.statisticsResetAt;
    _libraryLoadError = snapshot.loadError;
    replaceBooksFromSync(snapshot.books, isLoaded: snapshot.isLoaded);
  }

  bool get isLoaded => _isLoaded;
  Object? get libraryLoadError => _libraryLoadError;

  /// Completes when the active library has a ready snapshot.
  ///
  /// A direct repository lookup may temporarily return null while persistent
  /// storage is still opening or an empty account cache is awaiting its first
  /// sync. Wait for this before treating a missing ID as authoritative.
  Future<void> waitUntilLoaded() {
    if (_isLoaded) {
      return Future<void>.value();
    }

    final completer = Completer<void>();
    late VoidCallback listener;

    listener = () {
      if (!_isLoaded || completer.isCompleted) {
        return;
      }

      removeListener(listener);
      completer.complete();
    };

    addListener(listener);
    // Close the gap if loading completed between the initial check and listener
    // registration.
    listener();
    return completer.future;
  }

  Iterable<Book> get storedBooks => _books.values;
  List<Book> get books => storedBooks.toList();

  int get bookCount => _books.length;
  int get shelfCount => _shelves.length;
  int get noteCount => _notes.length;
  int get annotationCount => _annotations.length;
  int get bookmarkCount => _bookmarks.length;

  Iterable<({String id, String name})> get shelfNames =>
      _shelves.values.map((shelf) => (id: shelf.id, name: shelf.name));

  String? shelfName(String id) => _shelves[id]?.name;

  /// Get all shelves with computed bookCount and coverPreviews.
  List<Shelf> get shelves => _shelves.values.map((shelf) {
    final bookCount = getBookCountForShelf(shelf.id);
    final coverPreviews = getCoverPreviewsForShelf(shelf.id);
    return shelf.copyWith(bookCount: bookCount, coverPreviews: coverPreviews);
  }).toList();

  List<Tag> get tags => _tags.values.toList();
  List<Series> get seriesList => _series.values.toList();
  List<Annotation> get annotations => _annotations.values.toList();
  List<Note> get notes => _notes.values.toList();
  List<Bookmark> get bookmarks => _bookmarks.values.toList();

  List<ReadingSession> get readingSessions =>
      _activities.isEmpty && _statisticsResetAt == null ? _readingSessions.values.toList() : _activitySessions();

  List<ReadingGoal> get readingGoals => _readingGoals.values
      .map((goal) => projectGoal(goal, readingActivities, DateTime.now().toUtc()).projected)
      .toList();

  List<BookShelfRelation> get bookShelfRelations => _bookShelfRelations.rows;
  List<BookTagRelation> get bookTagRelations => _bookTagRelations.rows;

  Book? getBook(String id) => _books[id];
  Book? bookForHistory(String id) => _books[id] ?? _removedBooks[id];
  Iterable<Book> get historyBooks => storedBooks.followedBy(_removedBooks.values);

  Future<void> attachBookRepository(BookRepository repository) async {
    final wasLoaded = _isLoaded;
    _isLoaded = false;

    if (wasLoaded) {
      notifyListeners();
    }

    await _bookSubscription?.cancel();
    await _librarySubscription?.cancel();
    clear();
    _bookRepository = repository;
    _listenRepository(repository);
  }

  Future<void> disposeBookRepository() async {
    await _bookSubscription?.cancel();
    await _librarySubscription?.cancel();
    _bookSubscription = null;
    _bookRepository = null;
  }

  BookRepository requireBookRepository() {
    final repository = _bookRepository;

    if (repository == null) {
      throw StateError('Book repository is not initialized');
    }

    return repository is LibraryRepository ? (repository as LibraryRepository).scopedBooks : repository;
  }

  bool isBookRepositoryCurrent(BookRepository repository) =>
      !_disposed &&
      (repository is EditableBookRepository ? repository.isCurrent : identical(_bookRepository, repository));

  void addBook(Book book) {
    final repository = requireBookRepository();
    _books[book.id] = book;
    notifyListeners();
    _reportWrite(repository.upsert(book));
  }

  Future<void> addBookAndWait(Book book) async {
    final repository = requireBookRepository();
    await addBookToRepositoryAndWait(repository, book);
  }

  Future<void> addBookToRepositoryAndWait(BookRepository repository, Book book) async {
    await repository.upsert(book);

    if (isBookRepositoryCurrent(repository) && !identical(_books[book.id], book)) {
      _books[book.id] = book;
      notifyListeners();
    }
  }

  void updateBook(Book book) {
    final repository = requireBookRepository();
    final previous = _books[book.id];
    _books[book.id] = book;
    notifyListeners();
    _reportWrite(updateBookAndWait(book, previous: previous, repository: repository));
  }

  void _reportWrite(Future<void> operation) {
    unawaited(
      operation.catchError((Object error, StackTrace stack) {
        FlutterError.reportError(FlutterErrorDetails(exception: error, stack: stack, library: 'papyrus library write'));
      }),
    );
  }

  Future<void> updateBookAndWait(
    Book book, {
    Book? previous,
    BookRepository? repository,
    String completionSource = 'manual',
    String? completionDeviceId,
  }) async {
    final target = repository ?? requireBookRepository();
    final baseline = previous ?? _books[book.id];

    if (trackingRepository != null && isBookRepositoryCurrent(target)) {
      final changes = completionChanges(book, baseline, source: completionSource, deviceId: completionDeviceId);
      await commitTracking(book: book, previousBook: baseline, activities: changes);
      return;
    }

    if (target is EditableBookRepository && baseline != null) {
      await target.update(book, previous: baseline);
      final saved = await target.getById(book.id);

      if (target.isCurrent && saved != null) {
        _books[book.id] = saved;
        notifyListeners();
      }
    } else {
      await addBookToRepositoryAndWait(target, book);
    }
  }

  Future<void> _saveEntity<T>(
    EntityRepository<T>? repository,
    T value,
    String id,
    T? previous,
    void Function(T) apply,
  ) {
    if (repository == null) {
      apply(value);
      notifyListeners();
      return Future.value();
    }

    final scope = requireBookRepository();

    return (() async {
      await repository.upsert(value, previous: previous);
      final saved = await repository.getById(id);

      if (isBookRepositoryCurrent(scope) && saved != null) {
        apply(saved);
        notifyListeners();
      }
    })();
  }

  Future<void> _deleteEntity<T>(EntityRepository<T>? repository, String id, void Function() apply) {
    if (repository == null) {
      apply();
      notifyListeners();
      return Future.value();
    }

    final scope = requireBookRepository();

    return (() async {
      await repository.delete(id);

      if (isBookRepositoryCurrent(scope)) {
        apply();
        notifyListeners();
      }
    })();
  }

  void deleteBook(String id) {
    requireBookRepository();
    _reportWrite(deleteBookAndWait(id));
  }

  Future<String?> prepareBookDeletion(BookRepository repository, String id) async {
    final book = await repository.getById(id);

    if (!isBookRepositoryCurrent(repository)) {
      throw StateError('The selected library changed.');
    }

    if (book != null) {
      await beforeBookDelete?.call(book);
    }

    return book?.fileHash;
  }

  Future<void> deleteBookAndWait(String id, {String? thumbnail}) async {
    final repository = requireBookRepository();
    final hash = await prepareBookDeletion(repository, id);
    await deletePreparedBooks(repository, {id: thumbnail}, {id: ?hash});
  }

  Future<void> deleteBookFromRepositoryAndWait(BookRepository repository, String id, {String? thumbnail}) async {
    if (thumbnail != null && repository is BookHistoryWriter) {
      await (repository as BookHistoryWriter).deleteWithThumbnail(id, thumbnail);
    } else {
      await repository.delete(id);
    }

    _applyBookDeletion(repository, {id: thumbnail});
  }

  Future<void> deletePreparedBooks(
    BookRepository repository,
    Map<String, String?> thumbnails,
    Map<String, String> hashesByBook, {
    bool Function()? isCurrent,
  }) async {
    Future<void> commit() async {
      if (!isBookRepositoryCurrent(repository) || (isCurrent != null && !isCurrent())) {
        throw StateError('The selected library changed.');
      }

      if (repository is BulkBookRepository && thumbnails.length > 1) {
        await repository.deleteBooks(thumbnails);
        _applyBookDeletion(repository, thumbnails);
      } else {
        final entry = thumbnails.entries.single;
        await deleteBookFromRepositoryAndWait(repository, entry.key, thumbnail: entry.value);
      }
    }

    final exclude = withBookExclusions;

    if (exclude == null || hashesByBook.isEmpty) {
      return commit();
    }

    await exclude(hashesByBook, commit);
  }

  void _applyBookDeletion(BookRepository repository, Map<String, String?> thumbnails) {
    if (!isBookRepositoryCurrent(repository)) {
      return;
    }

    final removed = <Book>[];

    for (final entry in thumbnails.entries) {
      final book = _books.remove(entry.key);

      if (book != null) {
        removed.add(entry.value == null ? book : book.copyWith(coverUrl: entry.value));
      }
    }

    if (removed.isNotEmpty) {
      _retainRemovedBooks(removed);
      notifyListeners();
    }
  }

  void replaceBooksFromSync(List<Book> books, {bool isLoaded = true}) {
    if (_disposed) {
      return;
    }

    final mergedBooks = books
        .map((book) {
          final localBook = _books[book.id];

          if (libraryRepository == null && book.coverMediaId == null && localBook?.coverMediaId != null) {
            // PowerSync can briefly emit the downloaded server row before its
            // pending local media-reference update is acknowledged. Keep the
            // established local reference through that transient null snapshot.
            return book.copyWith(coverMediaId: localBook!.coverMediaId);
          }

          return book;
        })
        .toList(growable: false);

    final syncedIds = mergedBooks.map((book) => book.id).toSet();

    if (libraryRepository == null && _activities.isNotEmpty) {
      _retainRemovedBooks(_books.values.where((book) => !syncedIds.contains(book.id)));
    }

    _removedBooks.removeWhere((id, _) => syncedIds.contains(id));
    _books
      ..clear()
      ..addEntries(mergedBooks.map((book) => MapEntry(book.id, book)));

    _bookShelfRelations.removeWhere((relation) => !syncedIds.contains(relation.bookId));
    _bookTagRelations.removeWhere((relation) => !syncedIds.contains(relation.bookId));
    _annotations.removeWhere((key, annotation) => !syncedIds.contains(annotation.bookId));
    _notes.removeWhere((key, note) => !syncedIds.contains(note.bookId));
    _bookmarks.removeWhere((key, bookmark) => !syncedIds.contains(bookmark.bookId));
    _isLoaded = isLoaded;
    notifyListeners();
  }

  // Book-only repositories have no separate history projection.
  void _retainRemovedBooks(Iterable<Book> removed) {
    late final readIds = _localHistoryIds.toSet();

    for (final book in removed) {
      if (_readBookIds.contains(book.id) ||
          readIds.contains(book.id) ||
          (book.completedAt != null && isAfterStatisticsReset(book.completedAt!))) {
        _removedBooks[book.id] = book;
      }
    }
  }

  /// Get a shelf by ID with computed bookCount and coverPreviews.
  Shelf? getShelf(String id) {
    final shelf = _shelves[id];

    if (shelf == null) {
      return null;
    }

    return shelf.copyWith(bookCount: getBookCountForShelf(id), coverPreviews: getCoverPreviewsForShelf(id));
  }

  Future<void> addShelf(Shelf shelf, {Shelf? previous, EntityRepository<Shelf>? repository}) => _saveEntity(
    repository ?? libraryRepository?.shelves,
    shelf,
    shelf.id,
    previous,
    (saved) => _shelves[shelf.id] = saved,
  );

  Future<void> updateShelf(Shelf shelf, {Shelf? previous, EntityRepository<Shelf>? repository}) => _saveEntity(
    repository ?? libraryRepository?.shelves,
    shelf,
    shelf.id,
    previous ?? _shelves[shelf.id],
    (saved) => _shelves[shelf.id] = saved,
  );

  Future<void> deleteShelf(String id, {EntityRepository<Shelf>? repository}) =>
      _deleteEntity(repository ?? libraryRepository?.shelves, id, () {
        _shelves.remove(id);
        _bookShelfRelations.removeWhere((book) => book.shelfId == id);
      });

  /// Get all books in a shelf.
  List<Book> getBooksInShelf(String shelfId) {
    final bookIds = _bookShelfRelations.booksIn(shelfId);
    return bookIds.map((id) => _books[id]).whereType<Book>().toList();
  }

  /// Get book count for a shelf.
  int getBookCountForShelf(String shelfId) {
    return _bookShelfRelations.booksIn(shelfId).length;
  }

  /// Get child shelves of a parent shelf, enriched with bookCount/coverPreviews.
  List<Shelf> getChildShelves(String parentShelfId) {
    return _shelves.values
        .where((shelf) => shelf.parentShelfId == parentShelfId)
        .map(
          (shelf) => shelf.copyWith(
            bookCount: getBookCountForShelf(shelf.id),
            coverPreviews: getCoverPreviewsForShelf(shelf.id),
          ),
        )
        .toList();
  }

  /// Get cover previews for a shelf (up to 4 books).
  List<CoverPreview> getCoverPreviewsForShelf(String shelfId, {int limit = 4}) {
    return _bookShelfRelations
        .booksIn(shelfId)
        .map((id) => _books[id])
        .whereType<Book>()
        .take(limit)
        .map((book) => CoverPreview(bookId: book.id, url: book.coverUrl, mediaId: book.coverMediaId, title: book.title))
        .toList();
  }

  Tag? getTag(String id) => _tags[id];

  Future<void> addTag(Tag tag, {Tag? previous, EntityRepository<Tag>? repository}) =>
      _saveEntity(repository ?? libraryRepository?.tags, tag, tag.id, previous, (saved) => _tags[tag.id] = saved);

  Future<void> updateTag(Tag tag, {Tag? previous, EntityRepository<Tag>? repository}) => _saveEntity(
    repository ?? libraryRepository?.tags,
    tag,
    tag.id,
    previous ?? _tags[tag.id],
    (saved) => _tags[tag.id] = saved,
  );

  Future<void> deleteTag(String id, {EntityRepository<Tag>? repository}) =>
      _deleteEntity(repository ?? libraryRepository?.tags, id, () {
        _tags.remove(id);
        _bookTagRelations.removeWhere((book) => book.tagId == id);
      });

  /// Get all books with a tag.
  List<Book> getBooksWithTag(String tagId) {
    final bookIds = _bookTagRelations.booksIn(tagId);
    return bookIds.map((id) => _books[id]).whereType<Book>().toList();
  }

  /// Get book count for a tag.
  int getBookCountForTag(String tagId) {
    return _bookTagRelations.booksIn(tagId).length;
  }

  Series? getSeries(String id) => _series[id];

  void addSeries(Series series) {
    _series[series.id] = series;
    notifyListeners();
  }

  void updateSeries(Series series) {
    _series[series.id] = series;
    notifyListeners();
  }

  void deleteSeries(String id) {
    _series.remove(id);
    // Set seriesId to null for books in this series

    for (final book in _books.values.where((book) => book.seriesId == id)) {
      _books[book.id] = book.copyWith(seriesId: null, seriesNumber: null);
    }

    notifyListeners();
  }

  /// Get all books in a series.
  List<Book> getBooksInSeries(String seriesId) {
    return _books.values.where((book) => book.seriesId == seriesId).toList()
      ..sort((left, right) => (left.seriesNumber ?? 0).compareTo(right.seriesNumber ?? 0));
  }

  Annotation? getAnnotation(String id) => _annotations[id];

  List<Annotation> getAnnotationsForBook(String bookId) {
    return _annotations.values.where((annotation) => annotation.bookId == bookId).toList();
  }

  Future<void> addAnnotation(Annotation annotation, {Annotation? previous, EntityRepository<Annotation>? repository}) =>
      _saveEntity(
        repository ?? libraryRepository?.annotations,
        annotation,
        annotation.id,
        previous,
        (saved) => _annotations[annotation.id] = saved,
      );

  Future<void> updateAnnotation(
    Annotation annotation, {
    Annotation? previous,
    EntityRepository<Annotation>? repository,
  }) => _saveEntity(
    repository ?? libraryRepository?.annotations,
    annotation,
    annotation.id,
    previous ?? _annotations[annotation.id],
    (saved) => _annotations[annotation.id] = saved,
  );

  Future<void> deleteAnnotation(String id, {EntityRepository<Annotation>? repository}) =>
      _deleteEntity(repository ?? libraryRepository?.annotations, id, () {
        _annotations.remove(id);
      });

  Note? getNote(String id) => _notes[id];

  List<Note> getNotesForBook(String bookId) {
    return _notes.values.where((note) => note.bookId == bookId).toList();
  }

  Future<void> addNote(Note note, {Note? previous, EntityRepository<Note>? repository}) =>
      _saveEntity(repository ?? libraryRepository?.notes, note, note.id, previous, (saved) => _notes[note.id] = saved);

  Future<void> updateNote(Note note, {Note? previous, EntityRepository<Note>? repository}) => _saveEntity(
    repository ?? libraryRepository?.notes,
    note,
    note.id,
    previous ?? _notes[note.id],
    (saved) => _notes[note.id] = saved,
  );

  Future<void> deleteNote(String id, {EntityRepository<Note>? repository}) =>
      _deleteEntity(repository ?? libraryRepository?.notes, id, () {
        _notes.remove(id);
      });

  Bookmark? getBookmark(String id) => _bookmarks[id];

  List<Bookmark> getBookmarksForBook(String bookId) {
    return _bookmarks.values.where((book) => book.bookId == bookId).toList();
  }

  Future<void> addBookmark(Bookmark bookmark, {Bookmark? previous, EntityRepository<Bookmark>? repository}) =>
      _saveEntity(
        repository ?? libraryRepository?.bookmarks,
        bookmark,
        bookmark.id,
        previous,
        (saved) => _bookmarks[bookmark.id] = saved,
      );

  Future<void> updateBookmark(Bookmark bookmark, {Bookmark? previous, EntityRepository<Bookmark>? repository}) =>
      _saveEntity(
        repository ?? libraryRepository?.bookmarks,
        bookmark,
        bookmark.id,
        previous ?? _bookmarks[bookmark.id],
        (saved) => _bookmarks[bookmark.id] = saved,
      );

  Future<void> deleteBookmark(String id, {EntityRepository<Bookmark>? repository}) =>
      _deleteEntity(repository ?? libraryRepository?.bookmarks, id, () {
        _bookmarks.remove(id);
      });

  ReadingSession? getReadingSession(String id) => _readingSessions[id];

  List<ReadingSession> getReadingSessionsForBook(String bookId) {
    return _readingSessions.values.where((item) => item.bookId == bookId).toList();
  }

  List<ReadingSession> getReadingSessionsInRange(DateTime start, DateTime end) {
    return _readingSessions.values
        .where(
          (item) =>
              item.startTime.isAfter(start.subtract(const Duration(seconds: 1))) &&
              item.startTime.isBefore(end.add(const Duration(seconds: 1))),
        )
        .toList();
  }

  void addReadingSession(ReadingSession session) {
    _readingSessions[session.id] = session;
    notifyListeners();
  }

  void updateReadingSession(ReadingSession session) {
    _readingSessions[session.id] = session;
    notifyListeners();
  }

  void deleteReadingSession(String id) {
    _readingSessions.remove(id);
    notifyListeners();
  }

  ReadingGoal? getReadingGoal(String id) => _readingGoals[id];

  List<ReadingGoal> get activeGoals {
    return readingGoals
        .where((goal) => goal.isActive && !goal.isArchived && goal.endDate.isAfter(DateTime.now().toUtc()))
        .toList();
  }

  List<ReadingGoal> get completedGoals {
    return readingGoals.where((goal) => goal.isArchived).toList();
  }

  Future<void> addReadingGoal(ReadingGoal goal) => commitTracking(goals: [goal]);
  Future<void> updateReadingGoal(ReadingGoal goal) => commitTracking(goals: [goal]);
  Future<void> deleteReadingGoal(String id) => commitTracking(deleteGoalId: id);

  Future<void> commitTracking({
    List<ReadingGoal> goals = const [],
    List<ReadingActivity> activities = const [],
    List<GoalPeriodRecord> periods = const [],
    DateTime? statisticsResetAt,
    String? deleteGoalId,
    String? deleteArchivedPeriodId,
    Book? book,
    Book? previousBook,
    TrackingRepository? repository,
  }) async {
    final target = repository ?? trackingRepository;
    final scope = requireBookRepository();

    if (target != null) {
      await target.commitTracking(
        goals: goals,
        activities: activities,
        periods: periods,
        statisticsResetAt: statisticsResetAt,
        deleteGoalId: deleteGoalId,
        deleteArchivedPeriodId: deleteArchivedPeriodId,
        book: book,
        previousBook: previousBook,
      );

      if (!target.isCurrent || !isBookRepositoryCurrent(scope)) {
        return;
      }

      // Publish the new cutoff together with the matching history and book index.
      final library = _bookRepository;
      if (statisticsResetAt != null && library is IndexedLibrary && _history != null) {
        await (library as IndexedLibrary).watchLibraryIndex().firstWhere(
          (snapshot) => !target.isCurrent || (snapshot.statisticsResetAt?.isBefore(statisticsResetAt) == false),
        );
        return;
      }
    } else if (book != null) {
      await scope.upsert(book);

      if (!isBookRepositoryCurrent(scope)) {
        return;
      }
    }

    if (statisticsResetAt != null && isAfterStatisticsReset(statisticsResetAt)) {
      _statisticsResetAt = statisticsResetAt;
    }

    for (final goal in goals) {
      _readingGoals[goal.id] = goal;
    }

    for (final activity in activities) {
      _activities[activity.id] = activity;
    }

    if (statisticsResetAt != null) {
      final retained = _localHistoryIds.toSet();
      _removedBooks.removeWhere(
        (id, book) =>
            !retained.contains(id) && (book.completedAt == null || !isAfterStatisticsReset(book.completedAt!)),
      );
    }

    for (final period in periods) {
      _goalPeriods[period.id] = period;
    }

    if (deleteArchivedPeriodId != null) {
      _goalPeriods.remove(deleteArchivedPeriodId);
    }

    if (deleteGoalId != null) {
      _readingGoals.remove(deleteGoalId);
    }

    if (book != null) {
      _books[book.id] = book;
    }

    notifyListeners();
  }

  List<ReadingActivity> completionChanges(
    Book book,
    Book? previous, {
    DateTime? at,
    String source = 'manual',
    String? deviceId,
  }) {
    final now = (at ?? DateTime.now()).toUtc();

    if (previous?.readingStatus != LibraryReadingStatus.completed &&
        book.readingStatus == LibraryReadingStatus.completed) {
      return [
        ReadingActivity(
          id: const Uuid().v4(),
          bookId: book.id,
          bookTitle: book.title,
          startTime: now,
          endTime: now,
          createdAt: DateTime.now().toUtc(),
          kind: 'completion',
          source: source,
          deviceId: deviceId ?? ReadingDeviceIdentity.current,
          shelfIds: getShelfIdsForBook(book.id),
        ),
      ];
    }

    if (previous?.readingStatus == LibraryReadingStatus.completed &&
        book.readingStatus != LibraryReadingStatus.completed) {
      return effectiveReadingActivities
          .where((activity) => activity.bookId == book.id && activity.kind == 'completion')
          .map((original) => reversalFor(original, at: now))
          .toList();
    }

    return [];
  }

  ReadingActivity reversalFor(ReadingActivity original, {DateTime? at, String? note}) {
    final now = (at ?? DateTime.now()).toUtc();

    return ReadingActivity(
      id: const Uuid().v4(),
      bookId: original.bookId,
      bookTitle: original.bookTitle,
      startTime: now,
      endTime: now,
      createdAt: now,
      kind: 'reversal',
      deviceId: ReadingDeviceIdentity.current,
      correctionOf: original.id,
      shelfIds: original.shelfIds,
      note: note,
    );
  }

  GoalProgress activityTotals(DateTime start, DateTime end, {String? timezone, String? bookId}) => projectReadingTotals(
    readingActivities,
    start,
    end,
    timezone: timezone ?? GoalCalendar.systemTimezone,
    bookId: bookId,
  );

  List<ReadingSession> _activitySessions() {
    final groups = <String, List<ReadingActivity>>{};

    for (final activity in effectiveReadingActivities.where((activity) => activity.kind == 'reading')) {
      var day = DateTime(
        activity.startTime.toLocal().year,
        activity.startTime.toLocal().month,
        activity.startTime.toLocal().day,
      );

      final last = activity.endTime.toLocal();

      do {
        groups.putIfAbsent('${activity.bookId}:${day.toIso8601String()}', () => []).add(activity);
        day = DateTime(day.year, day.month, day.day + 1);
      } while (day.isBefore(last));
    }

    return groups.entries.map((entry) {
      final first = entry.value.first;
      final day = DateTime.parse(entry.key.substring(first.bookId.length + 1));
      final end = DateTime(day.year, day.month, day.day + 1);
      final totals = activityTotals(day, end, bookId: first.bookId);

      return ReadingSession(
        id: entry.key,
        bookId: first.bookId,
        startTime: day,
        endTime: end,
        startPosition: 0,
        pagesRead: totals.pages.floor(),
        recordedSeconds: totals.seconds,
        createdAt: first.createdAt,
      );
    }).toList();
  }

  Future<void> updateBookMemberships({
    required Set<String> bookIds,
    List<String>? shelfIds,
    List<String>? tagIds,
    Set<String>? previousShelfIds,
    Set<String>? previousTagIds,
    bool additive = false,
    LibraryMembershipWriter? repository,
  }) async {
    final target = repository ?? libraryRepository?.memberships;

    if (target != null) {
      await target.updateMemberships(
        bookIds: bookIds,
        shelfIds: shelfIds,
        tagIds: tagIds,
        previousShelfIds: previousShelfIds,
        previousTagIds: previousTagIds,
        additive: additive,
      );

      return;
    }

    for (final bookId in bookIds) {
      if (shelfIds != null) {
        if (!additive) {
          for (final id in (previousShelfIds ?? getShelfIdsForBook(bookId).toSet()).difference(shelfIds.toSet())) {
            await removeBookFromShelf(bookId, id);
          }
        }

        for (final id in shelfIds) {
          await addBookToShelf(bookId, id);
        }
      }

      if (tagIds != null) {
        if (!additive) {
          for (final id in (previousTagIds ?? getTagIdsForBook(bookId).toSet()).difference(tagIds.toSet())) {
            await removeTagFromBook(bookId, id);
          }
        }

        for (final id in tagIds) {
          await addTagToBook(bookId, id);
        }
      }
    }
  }

  Future<void> addBookToShelf(String bookId, String shelfId) {
    final exists = _bookShelfRelations.groupsFor(bookId).contains(shelfId);

    if (exists) {
      return Future.value();
    }

    final relation = BookShelfRelation(bookId: bookId, shelfId: shelfId, addedAt: DateTime.now().toUtc());

    return _saveEntity<BookShelfRelation>(libraryRepository?.bookShelves, relation, '$bookId:$shelfId', null, (saved) {
      _bookShelfRelations.upsert(saved);
    });
  }

  Future<void> removeBookFromShelf(String bookId, String shelfId) => _deleteEntity(
    libraryRepository?.bookShelves,
    '$bookId:$shelfId',
    () => _bookShelfRelations.removeWhere((book) => book.bookId == bookId && book.shelfId == shelfId),
  );

  List<String> getShelfIdsForBook(String bookId) {
    return _bookShelfRelations.groupsFor(bookId).toList();
  }

  List<Shelf> getShelvesForBook(String bookId) {
    final shelfIds = getShelfIdsForBook(bookId);
    return shelfIds.map((id) => getShelf(id)).whereType<Shelf>().toList();
  }

  Future<void> addTagToBook(String bookId, String tagId) {
    final exists = _bookTagRelations.groupsFor(bookId).contains(tagId);

    if (exists) {
      return Future.value();
    }

    final relation = BookTagRelation(bookId: bookId, tagId: tagId, createdAt: DateTime.now().toUtc());

    return _saveEntity<BookTagRelation>(libraryRepository?.bookTags, relation, '$bookId:$tagId', null, (saved) {
      _bookTagRelations.upsert(saved);
    });
  }

  Future<void> removeTagFromBook(String bookId, String tagId) => _deleteEntity(
    libraryRepository?.bookTags,
    '$bookId:$tagId',
    () => _bookTagRelations.removeWhere((book) => book.bookId == bookId && book.tagId == tagId),
  );

  List<String> getTagIdsForBook(String bookId) {
    return _bookTagRelations.groupsFor(bookId).toList();
  }

  List<Tag> getTagsForBook(String bookId) {
    final tagIds = getTagIdsForBook(bookId);
    return tagIds.map((id) => _tags[id]).whereType<Tag>().toList();
  }

  void loadData({
    List<Book>? books,
    List<Shelf>? shelves,
    List<Tag>? tags,
    List<Series>? series,
    List<Annotation>? annotations,
    List<Note>? notes,
    List<Bookmark>? bookmarks,
    List<ReadingSession>? readingSessions,
    List<ReadingGoal>? readingGoals,
    List<BookShelfRelation>? bookShelfRelations,
    List<BookTagRelation>? bookTagRelations,
  }) {
    if (books != null) {
      _books.clear();

      for (final book in books) {
        _books[book.id] = book;
      }

      final repository = _bookRepository;

      if (repository is InMemoryBookRepository) {
        repository.replaceAll(books);
      }
    }

    if (shelves != null) {
      _shelves.clear();

      for (final shelf in shelves) {
        _shelves[shelf.id] = shelf;
      }
    }

    if (tags != null) {
      _tags.clear();

      for (final tag in tags) {
        _tags[tag.id] = tag;
      }
    }

    if (series != null) {
      _series.clear();

      for (final s in series) {
        _series[s.id] = s;
      }
    }

    if (annotations != null) {
      _annotations.clear();

      for (final annotation in annotations) {
        _annotations[annotation.id] = annotation;
      }
    }

    if (notes != null) {
      _notes.clear();

      for (final note in notes) {
        _notes[note.id] = note;
      }
    }

    if (bookmarks != null) {
      _bookmarks.clear();

      for (final bookmark in bookmarks) {
        _bookmarks[bookmark.id] = bookmark;
      }
    }

    if (readingSessions != null) {
      _readingSessions.clear();

      for (final session in readingSessions) {
        _readingSessions[session.id] = session;
      }
    }

    if (readingGoals != null) {
      _readingGoals.clear();

      for (final goal in readingGoals) {
        _readingGoals[goal.id] = goal;
      }
    }

    if (bookShelfRelations != null) {
      _bookShelfRelations.replace(bookShelfRelations);
    }

    if (bookTagRelations != null) {
      _bookTagRelations.replace(bookTagRelations);
    }

    _isLoaded = true;
    notifyListeners();
  }

  /// Clear all data.
  void clear() {
    _libraryLoadError = null;
    _books.clear();
    _shelves.clear();
    _tags.clear();
    _series.clear();
    _annotations.clear();
    _notes.clear();
    _bookmarks.clear();
    _readingSessions.clear();
    _readingGoals.clear();
    _statisticsResetAt = null;
    _history = null;
    _readBookIds = const {};
    _activities.clear();
    _removedBooks.clear();
    _goalPeriods.clear();
    _bookShelfRelations.replace(const []);
    _bookTagRelations.replace(const []);
    _isLoaded = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_bookSubscription?.cancel());
    unawaited(_librarySubscription?.cancel());
    super.dispose();
  }
}
