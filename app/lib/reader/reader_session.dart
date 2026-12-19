import 'dart:async';
import 'package:papyrus/reader/reading_activity_tracker.dart';

import 'package:papyrus/models/book.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/reader/reader_book_adapter.dart';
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

    if (_locationVisit &&
        _confirmed &&
        event.cause != ReaderNavigationCause.restore &&
        event.cause != ReaderNavigationCause.reflow &&
        locator != null &&
        locator != _observedLocator) {
      _locationVisit = false;
      updateLocator(locator);
    }

    if (locator != null) {
      _observedLocator = locator;
    }

    if (event.cause == ReaderNavigationCause.turn || event.cause == ReaderNavigationCause.jump) {
      if (!_locationVisit) _navigationOrigin ??= _visibleLocator;
    } else if (event.cause == ReaderNavigationCause.reflow) {
      _navigationOrigin = null;
    }

    if (event.ready && event.visible && _foreground && locator != null) {
      _visibleLocator = locator;
    }

    _lastActivity = event;
    tracker?.onActivity(event, savePosition: !_locationVisit);
    _updateReadingStatus();
  }

  void _updateReadingStatus() {
    final event = _lastActivity;

    if (_disposed ||
        !_foreground ||
        _locationVisit ||
        event == null ||
        !event.ready ||
        !event.visible ||
        tracker?.repository.isCurrent == false) {
      return;
    }

    if (event.atEnd && _book.readingStatus != LibraryReadingStatus.completed) {
      final at = _now().toUtc();
      _book = _book.copyWith(readingStatus: LibraryReadingStatus.completed, completedAt: _book.completedAt ?? at);
      tracker?.completeBook(at);
    } else if (!event.atEnd &&
        _navigationOrigin != null &&
        event.locator != _navigationOrigin &&
        event.locator != null &&
        _book.readingStatus == LibraryReadingStatus.completed) {
      _book = _book.copyWith(readingStatus: LibraryReadingStatus.inProgress);
      tracker?.resumeReading();
    } else {
      return;
    }

    _navigationOrigin = null;
    if (tracker == null) {
      _fallbackDirty = true;
      unawaited(flush().catchError((Object _) {}));
    }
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
