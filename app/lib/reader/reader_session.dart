import 'dart:async';

import 'package:papyrus/models/book.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/reader/reader_book_adapter.dart';
import 'package:papyrus/reader/reading_activity_tracker.dart';
import 'package:papyrus_reader/papyrus_reader.dart';

typedef BookSaveCallback = FutureOr<void> Function(Book book);
typedef ReaderClock = DateTime Function();

final class ReaderSession {
  ReaderSession({
    required Book book,
    required BookSaveCallback saveBook,
    this.tracker,
    bool preserveLocation = false,
    this.debounceDuration = const Duration(milliseconds: 500),
    ReaderClock? now,
  }) : _book = book,
       _locationVisit = preserveLocation,
       _saveBook = saveBook,
       _now = now ?? DateTime.now;

  final ReadingActivityTracker? tracker;
  final BookSaveCallback _saveBook;
  final ReaderClock _now;
  final Duration debounceDuration;

  Book _book;
  ReaderPageMap? _pages;

  ReaderLocator? _pendingLocator;
  Timer? _timer;
  bool _disposed = false;
  bool _locationVisit;
  ReaderLocator? _observedLocator;
  bool _confirmed = false;
  ReaderLocator? _navigationOrigin;
  ReaderLocator? _visibleLocator;
  Future<void>? _fallbackWrite;
  bool _fallbackDirty = false;
  bool _foreground = true;
  ReaderActivityEvent? _lastActivity;

  void setPageMap(ReaderPageMap pages) {
    _pages = pages;
    tracker?.pages = pages;
  }

  void setForeground(bool foreground) {
    _foreground = foreground;
    tracker?.setForeground(foreground);
    _updateReadingStatus();
  }

  /// Saved-location visits do not replace resume data until reading continues.
  bool get isLocationVisit => _locationVisit;

  bool get needsConfirmation => _locationVisit && !_confirmed;

  void confirmNavigation() {
    _confirmed = true;
  }

  void beginLocationVisit() {
    _confirmed = false;
    _locationVisit = true;
    clearScrollIntent();
  }

  void recordScrollIntent() {
    _navigationOrigin ??= _visibleLocator;
  }

  void clearScrollIntent() {
    _navigationOrigin = null;
  }

  void onActivity(ReaderActivityEvent event) {
    if (_disposed) {
      return;
    }

    final locator = event.locator;

    if (locator != null) {
      _observeLocation(locator, event.cause);
    }

    _trackNavigation(event.cause);

    if (_isVisible(event) && locator != null) {
      _visibleLocator = locator;
    }

    _lastActivity = event;
    tracker?.onActivity(event, savePosition: !_locationVisit);
    _updateReadingStatus();
  }

  bool _isVisible(ReaderActivityEvent event) => _foreground && event.ready && event.visible;

  void _observeLocation(ReaderLocator locator, ReaderNavigationCause cause) {
    final automatic = cause == ReaderNavigationCause.restore || cause == ReaderNavigationCause.reflow;

    final moved = !automatic && locator != _observedLocator;

    if (_locationVisit && _confirmed && moved) {
      _locationVisit = false;
      updateLocator(locator);
    }

    _observedLocator = locator;
  }

  void _trackNavigation(ReaderNavigationCause cause) {
    switch (cause) {
      case ReaderNavigationCause.turn:
      case ReaderNavigationCause.jump:
        if (!_locationVisit) {
          recordScrollIntent();
        }
      case ReaderNavigationCause.reflow:
        clearScrollIntent();
      case ReaderNavigationCause.restore:
      case ReaderNavigationCause.viewport:
        break;
    }
  }

  void _updateReadingStatus() {
    final event = _lastActivity;

    if (_disposed || _locationVisit || event == null) {
      return;
    }

    if (!_isVisible(event) || tracker?.repository.isCurrent == false) {
      return;
    }

    final status = _statusFor(event);

    if (status == _book.readingStatus) {
      return;
    }

    if (status == LibraryReadingStatus.completed) {
      final at = _now().toUtc();
      _book = _book.copyWith(readingStatus: status, completedAt: _book.completedAt ?? at);
      tracker?.completeBook(at);
    } else {
      _book = _book.copyWith(readingStatus: status);
      tracker?.resumeReading();
    }

    clearScrollIntent();

    if (tracker == null) {
      _fallbackDirty = true;
      unawaited(flush().catchError((Object _) {}));
    }
  }

  LibraryReadingStatus _statusFor(ReaderActivityEvent event) {
    if (event.atEnd) {
      return LibraryReadingStatus.completed;
    }

    final moved = _navigationOrigin != null && event.locator != null && event.locator != _navigationOrigin;

    if (moved && _book.readingStatus == LibraryReadingStatus.completed) {
      return LibraryReadingStatus.inProgress;
    }

    return _book.readingStatus;
  }

  void updateLocator(ReaderLocator locator) {
    if (_disposed || _locationVisit) {
      return;
    }

    _pendingLocator = locator;
    tracker?.updateLocator(locator);
    _timer?.cancel();
    _timer = Timer(debounceDuration, () {
      // The visible page is still being read. Only persist completed intervals.
      unawaited((tracker?.commitPending() ?? flush()).catchError((Object _) {}));
    });
  }

  Future<void> flush() async {
    final locator = _pendingLocator;

    _timer?.cancel();
    _timer = null;
    _pendingLocator = null;

    if (tracker != null) {
      await tracker!.flush();
      return;
    }

    if (locator != null) {
      _book = ReaderBookAdapter.applyLocator(_book, locator, now: _now(), pages: _pages);
      _fallbackDirty = true;
    }

    await _savePendingBook();
  }

  Future<void> _savePendingBook() async {
    while (_fallbackDirty || _fallbackWrite != null) {
      final pending = _fallbackWrite;

      if (pending != null) {
        await pending;
        continue;
      }

      _fallbackDirty = false;
      final save = Future.sync(() => _saveBook(_book));
      _fallbackWrite = save;

      try {
        await save;
      } catch (_) {
        _fallbackDirty = true;
        rethrow;
      } finally {
        _fallbackWrite = null;
      }
    }
  }

  void dispose() {
    if (_disposed) {
      return;
    }

    unawaited(flush().catchError((Object _) {}));
    unawaited(tracker?.close().catchError((Object error) => tracker!.onError(error)));
    _disposed = true;
  }
}
