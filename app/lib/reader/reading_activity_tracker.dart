import 'dart:async';
import 'dart:convert';
import 'package:uuid/uuid.dart';
import 'package:papyrus/data/repositories/tracking_repository.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/reader/reader_book_adapter.dart';
import 'package:papyrus_reader/papyrus_reader.dart';

/// Checkpoints are durable intervals; failures retry the same IDs, never increments.
class ReadingActivityTracker {
  ReadingActivityTracker({
    required this.repository,
    required this.book,
    required List<String> shelfIds,
    required this.deviceId,
    required this.onError,
    DateTime Function()? now,
    this.checkpointInterval = const Duration(seconds: 10),
    this.exposureThreshold = const Duration(seconds: 10),
  }) : _now = now ?? DateTime.now,
       shelfIds = List.of(shelfIds) {
    _timer = Timer.periodic(checkpointInterval, (_) => unawaited(flush()));
  }

  final TrackingRepository repository;
  final Book book;
  List<String> shelfIds;
  final String deviceId;
  final void Function(Object) onError;
  final DateTime Function() _now;
  final Duration checkpointInterval;
  final Duration exposureThreshold;
  final String sessionId = const Uuid().v4();
  Timer? _timer;
  ReaderPageMap? pages;
  ReaderActivityEvent? _event;
  ReaderLocator? _locator;
  bool _foreground = true;
  bool _disposed = false;
  int _boundary = 0;
  int _sealed = 0;
  DateTime? _started;
  final Map<String, DateTime> _exposedSince = {};
  String _coverageKey = '';
  final List<ReadingActivity> _pending = [];
  Map<String, dynamic>? _pendingPatch;
  ReadingActivity? _pendingCompletion;
  Future<void> _writes = Future.value();

  bool get _active =>
      !_disposed && _foreground && _event?.ready == true && _event?.visible == true && repository.isCurrent;

  void onActivity(ReaderActivityEvent event, {bool savePosition = true}) {
    final wasActive = _active;
    final now = _now().toUtc();
    final key = jsonEncode(event.coverage.map((item) => [item.key, item.start, item.end, item.chapterCount]).toList());
    final changed = key != _coverageKey;

    if (changed || wasActive && (!event.ready || !event.visible)) {
      _capture(now);
    }

    _event = event;
    _coverageKey = key;

    if (!_active) {
      _started = null;
      _exposedSince.clear();
    } else {
      _started ??= now;
      _updateExposures(now);
    }

    if (savePosition && event.locator != null) {
      updateLocator(event.locator!);
    }

    // Capture every page boundary, but let the session save the batch when
    // navigation settles. The periodic checkpoint still bounds continuous use.
    if (wasActive && !_active) {
      unawaited(commitPending(finish: true));
    }
  }

  void resumeReading() {
    _pendingPatch = {...?_pendingPatch, 'reading_status': 'inProgress'};
    unawaited(commitPending());
  }

  void completeBook(DateTime at) {
    _capture(_now().toUtc());
    _pendingPatch = {...?_pendingPatch, 'reading_status': 'completed'};
    _pendingCompletion ??= ReadingActivity(
      id: const Uuid().v4(),
      bookId: book.id,
      bookTitle: book.title,
      startTime: at,
      endTime: at,
      createdAt: at,
      source: 'reader',
      kind: 'completion',
      deviceId: deviceId,
      shelfIds: List.of(shelfIds),
    );

    unawaited(commitPending(finish: true));
  }

  String _exposureKey(ReaderContentCoverage extent) =>
      extent.chapterCount == null ? extent.key : jsonEncode([extent.key, extent.start, extent.end]);

  void _updateExposures(DateTime now) {
    final keys = _event!.coverage.map(_exposureKey).toSet();
    _exposedSince.removeWhere((key, _) => !keys.contains(key));

    for (final key in keys) {
      _exposedSince.putIfAbsent(key, () => now);
    }
  }

  void updateScope(List<String> ids) {
    if (_disposed || ids.length == shelfIds.length && ids.every(shelfIds.contains)) {
      return;
    }

    _capture(_now().toUtc());
    shelfIds = List.of(ids);
    unawaited(commitPending(finish: true));
  }

  void setForeground(bool foreground) {
    if (_foreground == foreground) {
      return;
    }

    _capture(_now().toUtc());
    _foreground = foreground;
    _started = _active ? _now().toUtc() : null;
    _exposedSince.clear();

    if (_active) {
      _updateExposures(_started!);
    }

    unawaited(commitPending(finish: true));
  }

  void updateLocator(ReaderLocator locator) {
    _locator = locator;

    final position = switch (locator) {
      EpubReaderLocator(:final totalProgression) => totalProgression,
      PdfReaderLocator(:final totalProgression) => totalProgression,
    };

    _pendingPatch = {
      ...?_pendingPatch,
      ReaderBookAdapter.locatorMetadataKey: locator.toJson(),
      ReaderBookAdapter.pagesMetadataKey: ReaderBookAdapter.pageMetadata(book, locator, pages),
      'current_position': position,
      'last_read_at': _now().toUtc().toIso8601String(),
      if (locator is PdfReaderLocator) 'current_page': locator.pageIndex + 1,
    };
  }

  // The sync schema accepts up to 100,000 pages per unit and 1,000 ranges
  // per activity. Partition oversized books without changing the displayed total.
  void _addPageCoverage(
    List<PageCoverage> coverage,
    String key,
    double from,
    double to,
    double pages,
    bool estimated,
  ) {
    if (to <= from) return;

    final units = (pages / 100000).ceil();
    final start = from * units;
    final end = to * units;

    for (var unit = start.floor(); unit < end && coverage.length < 1000; unit++) {
      coverage.add(
        PageCoverage(
          key: units == 1 ? key : '$key:$units:$unit',
          start: (start - unit).clamp(0, 1),
          end: (end - unit).clamp(0, 1),
          pagesPerUnit: pages / units,
          estimated: estimated,
        ),
      );
    }
  }

  void _capture(DateTime now) {
    final start = _started;

    if (start == null || !_active || !now.isAfter(start)) {
      return;
    }

    final coverage = <PageCoverage>[];

    for (final extent in _event!.coverage) {
      final exposedSince = _exposedSince[_exposureKey(extent)];

      if (extent.end <= extent.start || exposedSince == null || now.difference(exposedSince) < exposureThreshold) {
        continue;
      }

      final pageMap = pages;
      final locator = _event!.locator;

      if (pageMap != null && locator is EpubReaderLocator) {
        for (final range in pageMap.coverage(locator.spineIndex, extent.start, extent.end)) {
          _addPageCoverage(
            coverage,
            PageCoverage.bookKey(book.id),
            range.start,
            range.end,
            range.pagesPerUnit,
            pageMap.estimated,
          );
        }

        continue;
      }

      final chapterCount = extent.chapterCount;
      final pageCount = book.pageCount;

      if (chapterCount != null && (pageCount == null || pageCount <= 0)) {
        continue;
      }

      _addPageCoverage(
        coverage,
        '${book.id}:${extent.key}',
        chapterCount == null ? 0 : extent.start,
        chapterCount == null ? 1 : extent.end,
        chapterCount == null ? 1 : pageCount! / chapterCount,
        chapterCount != null,
      );
    }

    _pending.add(
      ReadingActivity(
        id: const Uuid().v4(),
        bookId: book.id,
        bookTitle: book.title,
        startTime: start,
        endTime: now,
        createdAt: now,
        source: 'reader',
        sessionId: sessionId,
        deviceId: deviceId,
        shelfIds: shelfIds,
        coverage: coverage,
      ),
    );

    _started = now;
    final locator = _locator;

    if (locator != null) {
      updateLocator(locator);
    }
  }

  Future<void> flush() {
    _capture(_now().toUtc());
    return commitPending();
  }

  Future<void> commitPending({bool finish = false}) {
    if (finish) _boundary++;
    final boundary = _boundary;
    final operation = _writes.then((_) async {
      if (!repository.isCurrent ||
          boundary == _sealed && _pending.isEmpty && _pendingPatch == null && _pendingCompletion == null) {
        return;
      }

      final batch = List<ReadingActivity>.from(_pending);
      final patch = _pendingPatch;
      final completion = _pendingCompletion;

      try {
        await repository.commitTracking(
          activities: batch,
          readerBookId: book.id,
          readerSessionId: sessionId,
          finishReaderInterval: boundary != _sealed,
          readerCompletion: completion,
          readerPatch: patch,
        );

        _sealed = boundary;
        _pending.removeWhere((activity) => batch.any((saved) => saved.id == activity.id));

        if (identical(_pendingCompletion, completion)) {
          _pendingCompletion = null;
        }

        if (identical(_pendingPatch, patch)) {
          _pendingPatch = null;
        }
      } catch (error) {
        onError(error);
      }
    });

    _writes = operation;
    return operation;
  }

  Future<void> close() async {
    _timer?.cancel();
    _capture(_now().toUtc());
    _disposed = true;
    await commitPending(finish: true);

    if (repository.isCurrent &&
        (_sealed != _boundary || _pending.isNotEmpty || _pendingPatch != null || _pendingCompletion != null)) {
      _disposed = false;
      _started = _active ? _now().toUtc() : null;
      _timer = Timer.periodic(checkpointInterval, (_) => unawaited(flush()));
      throw StateError('Reading activity is still pending a local write.');
    }
  }
}
