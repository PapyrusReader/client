import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../domain/reader_activity.dart';
import '../../domain/reader_capabilities.dart';
import '../../domain/reader_document.dart';
import '../../domain/reader_exception.dart';
import '../../domain/reader_locator.dart';
import '../../domain/reader_preferences.dart';
import '../../domain/reader_selection.dart';
import '../../domain/reader_snapshot.dart';
import '../../domain/reader_toc_entry.dart';
import '../../domain/reader_types.dart';
import '../../presentation/reader_highlight_interaction.dart';
import '../../presentation/reader_interaction_scope.dart';
import '../../presentation/reader_loading.dart';
import '../../presentation/reader_page_wheel.dart';
import '../../presentation/reader_swipe_tracker.dart';
import '../../presentation/reader_text_toolbar.dart';
import '../reader_engine.dart';
import 'epub_content_renderer.dart';
import 'epub_font_loader.dart';
import 'epub_links.dart';
import 'epub_page_layout.dart';
import 'epub_paginator.dart';
import 'epub_progress_index.dart';
import 'epub_rich_layout.dart';
import 'worker/epub_worker.dart';
import 'worker/epub_worker_factory.dart';

part 'epub_viewport.dart';
part 'epub_scroll_layout.dart';
part 'epub_pager.dart';
part 'epub_prefetch.dart';

typedef EpubWorkerFactory = Future<EpubWorker> Function();

typedef _EpubVisit = ({
  EpubReaderLocator location,
  EpubReaderLocator? referenceOrigin,
  Map<(int, int), double> tableOffsets,
});

final class EpubReaderEngine extends ReaderEngine implements ReaderHistory {
  EpubReaderEngine({
    this.renderer,
    EpubPaginator? paginator,
    EpubWorkerFactory workerFactory = createEpubWorker,
  }) : _paginator = paginator ?? EpubPaginator(),
       _workerFactory = workerFactory;

  final EpubContentRenderer? renderer;
  final EpubPaginator _paginator;
  final EpubWorkerFactory _workerFactory;
  EpubWorker? _worker;
  EpubFontLoader? _fonts;
  EpubWorker? _openingWorker;
  ReaderDocument? _document;
  ReaderPreferences _preferences = const ReaderPreferences();
  EpubReaderLocator? _locator;
  Map<String, Object?>? _currentChapter;
  VoidCallback? _cancelTurns;
  List<ReaderTocEntry> _toc = const [];
  List<EpubContentBlock> _blocks = const [];
  Map<String, int> _anchors = const {};
  static const _historyLimit = 64;
  final _back = <_EpubVisit>[];
  final _forward = <_EpubVisit>[];
  Map<(int, int), double> _tableOffsets = {};
  EpubReaderLocator? _referenceOrigin;
  EpubLinks _links = EpubLinks(const []);
  int _chapterCount = 0;
  int _documentRevision = 0;
  EpubProgressIndex? _progressIndex;
  final Map<int, Map<String, Object?>> _chapterCache = {};
  final Map<int, Future<Map<String, Object?>>> _chapterRequests = {};
  ReaderReadySnapshot? _displayed;
  ReaderNavigationCause? _pendingNavigation;
  Future<void> Function(
    EpubReaderLocator target,
    List<EpubContentBlock> blocks,
    bool Function() cancelled,
  )?
  prepareLocation;
  Future<void> _turnQueue = Future<void>.value();
  int _contentLength = 0;
  int _restorationRevision = 0;
  int _contentRevision = 0;
  int _navigationGeneration = 0;
  _EpubSeek? _activeSeek;
  bool _disposed = false;
  int _visiblePage = 1;
  int _pageCount = 0;
  bool _pageCountEstimated = false;
  List<ReaderContentCoverage> _coverage = const [];
  bool _viewportReady = false;
  bool _atEnd = false;
  bool _batchingViewport = false;

  /// The viewport owns page turns, including transitions across spine items.
  /// The engine handles boundaries when no paginated viewport is mounted.
  Future<bool> Function(int direction, {required bool animate})? moveViewport;

  String get currentChapterHtml => _currentChapter?['html'] as String? ?? '';
  List<EpubContentBlock> get blocks => _blocks;
  int get restorationRevision => _restorationRevision;
  int get contentRevision => _contentRevision;
  int get contentLength => _contentLength;
  int get chapterCount => _chapterCount;
  bool get pageCountEstimated => _pageCountEstimated;
  int get documentRevision => _documentRevision;
  EpubReaderLocator get locator => _locator!;
  ReaderPreferences get preferences => _preferences;

  @override
  Set<ReaderFormat> get supportedFormats => const {
    ReaderFormat.epub,
    ReaderFormat.mobi,
    ReaderFormat.azw3,
    ReaderFormat.txt,
  };
  @override
  ReaderCapabilities get capabilities => ReaderCapabilities.forFormat(
    _document?.format ?? ReaderFormat.epub,
    publisherFonts:
        renderer == null ||
        preferences.layoutMode == ReaderLayoutMode.paginated,
  );
  @override
  ReaderSnapshot snapshot = const ReaderIdleSnapshot();

  @override
  Future<void> load(
    ReaderDocument document, {
    ReaderLocator? initialLocator,
    required ReaderPreferences preferences,
  }) async {
    if (!supportedFormats.contains(document.format) ||
        (initialLocator != null && initialLocator is! EpubReaderLocator)) {
      throw const ReaderException(
        ReaderErrorCode.invalidDocument,
        'The text document or initial locator has the wrong format.',
      );
    }
    cancelPendingSeek();
    _cancelTurns?.call();
    final generation = ++_navigationGeneration;
    EpubWorker? candidate;

    try {
      final bytes = await document.loadBytes();
      _requireCurrent(generation);
      candidate = await _workerFactory();
      _requireCurrent(generation);
      _openingWorker = candidate;
      final metadata = await candidate.request(
        document.format == ReaderFormat.epub
            ? 'open'
            : 'open_${document.format.name}',
        bytes,
      );
      _requireCurrent(generation);
      final count = metadata['count'] as int;
      final progress = EpubProgressIndex(
        (metadata['lengths'] as List?)?.cast<int>() ?? List.filled(count, 1),
        pageCount: document.pagination?.pageCount,
        pages: [
          for (final page in metadata['pages'] as List? ?? const [])
            (page as List).cast<int>(),
        ],
      );

      final target = _initialLocation(
        initialLocator as EpubReaderLocator?,
        progress,
        (metadata['filteredSpine'] as List?)?.cast<int>() ?? const [],
      );
      final chapter = await candidate.chapter(target.spineIndex);
      _requireCurrent(generation);

      _activateWorker(candidate);
      _document = document;
      _preferences = preferences;
      _chapterCount = count;
      _documentRevision++;
      _progressIndex = progress;
      _openChapter(chapter, target, metadata);
      document.pagination?.onReady(progress);
      _publish();
    } on ReaderException {
      rethrow;
    } catch (error) {
      throw ReaderException(
        ReaderErrorCode.invalidDocument,
        'The text document is invalid or malformed.',
        cause: error,
      );
    } finally {
      if (!identical(candidate, _worker)) candidate?.dispose();
      if (identical(candidate, _openingWorker)) _openingWorker = null;
    }
  }

  void _activateWorker(EpubWorker worker) {
    _fonts?.dispose();
    _worker?.dispose();
    _worker = worker;
    _fonts = EpubFontLoader(worker);
    _openingWorker = null;
  }

  EpubReaderLocator _initialLocation(
    EpubReaderLocator? restored,
    EpubProgressIndex progress,
    List<int> filteredSpine,
  ) {
    if (restored == null) return _locatorFor(0, count: progress.lengths.length);
    final index = restored.spineIndex;

    if (index >= progress.lengths.length) {
      throw const ReaderException(
        ReaderErrorCode.invalidDocument,
        'The EPUB locator is outside the document spine.',
      );
    }

    final offset = restored.textOffset;

    // An index alone cannot distinguish the two orders. Keep the full spine
    // unless only the filtered order reproduces the saved text position.
    if (index >= filteredSpine.length ||
        filteredSpine[index] == index ||
        offset == null ||
        restored.anchor != null ||
        progress.progress(index, offset: offset) == restored.totalProgression) {
      return restored;
    }

    final chapter = filteredSpine[index];
    if (offset > progress.lengths[chapter]) return restored;

    final filtered = EpubProgressIndex([
      for (final item in filteredSpine) progress.lengths[item],
    ]);

    if (filtered.progress(index, offset: offset) != restored.totalProgression) {
      return restored;
    }

    return EpubReaderLocator(
      spineIndex: chapter,
      localProgression: restored.localProgression,
      totalProgression: progress.progress(chapter, offset: offset),
      textOffset: offset,
    );
  }

  void _openChapter(
    Map<String, Object?> chapter,
    EpubReaderLocator target,
    Map<String, Object?> metadata,
  ) {
    final entries = metadata['toc'] as List<Object?>;
    _links = EpubLinks(
      (metadata['paths'] as List?)?.cast<String>() ?? const [],
    );
    _back.clear();
    _forward.clear();
    _tableOffsets = {};
    _referenceOrigin = null;
    _chapterCache.clear();
    _chapterRequests.clear();
    _cacheChapter(target.spineIndex, chapter);
    _displayed = null;
    _pendingNavigation = null;
    _toc = [
      for (final entry in entries)
        _tocEntry(Map<String, Object?>.from(entry as Map), _chapterCount),
    ];
    _setChapter(chapter, target);
  }

  ReaderTocEntry _tocEntry(Map<String, Object?> entry, int count) {
    final index = entry['index'] as int;
    return ReaderTocEntry(
      title: entry['title'] as String,
      locator: _locatorFor(
        index,
        count: count,
        anchor: entry['anchor'] as String?,
      ),
      children: [
        for (final child in entry['children'] as List)
          _tocEntry(Map<String, Object?>.from(child as Map), count),
      ],
    );
  }

  EpubReaderLocator _locatorFor(
    int index, {
    int? count,
    double local = 0,
    int? textOffset,
    String? anchor,
  }) {
    return EpubReaderLocator(
      spineIndex: index,
      localProgression: local,
      totalProgression:
          _progressIndex?.progress(index, offset: textOffset, local: local) ??
          ((index + local) / (count ?? _chapterCount)).clamp(0, 1),
      textOffset: textOffset,
      anchor: anchor,
    );
  }

  EpubContentBlocks _chapterBlocks(Map<String, Object?> chapter) =>
      EpubContentBlocks(
        chapter['blocks'] as List,
        loader: _fonts,
        fonts: chapter['fonts'] as List? ?? const [],
      );

  void _setChapter(
    Map<String, Object?> chapter,
    EpubReaderLocator target, {
    bool restore = true,
  }) {
    _coverage = const [];
    _viewportReady = false;
    _atEnd = false;
    _currentChapter = chapter;
    _blocks = _chapterBlocks(chapter);
    _anchors = (chapter['anchors'] as Map).cast<String, int>();
    _contentLength = chapter['length'] as int;
    _toc = [
      for (final entry in _toc) _resolveTocEntry(entry, target.spineIndex),
    ];
    _locator = _resolveLocation(target);
    _paginator.clear();
    _contentRevision++;
    _pageCount = 0;
    if (restore) {
      _restorationRevision++;
    } else {
      _referenceOrigin = null;
    }
  }

  EpubReaderLocator _resolveLocation(EpubReaderLocator target) {
    final offset = target.anchor == null
        ? target.textOffset
        : _anchors[target.anchor] ?? target.textOffset;

    return _locatorFor(
      target.spineIndex,
      local: target.localProgression,
      textOffset: offset?.clamp(0, _contentLength),
    );
  }

  ReaderTocEntry _resolveTocEntry(ReaderTocEntry entry, int spineIndex) {
    final locator = entry.locator as EpubReaderLocator;
    int? offset;
    if (locator.spineIndex == spineIndex) {
      offset = locator.anchor == null ? 0 : _anchors[locator.anchor];
    }
    return ReaderTocEntry(
      title: entry.title,
      locator: offset == null
          ? locator
          : _locatorFor(
              spineIndex,
              textOffset: offset,
              local: _contentLength == 0 ? 0 : offset / _contentLength,
              anchor: locator.anchor,
            ),
      children: [
        for (final child in entry.children) _resolveTocEntry(child, spineIndex),
      ],
    );
  }

  void _requireCurrent(int generation) {
    if (_disposed || generation != _navigationGeneration) {
      throw const ReaderException(
        ReaderErrorCode.engineUnavailable,
        'The document was closed or replaced.',
      );
    }
  }

  @override
  bool get canReturn => _back.isNotEmpty;

  @override
  bool get canGoForward => _forward.isNotEmpty;

  @override
  Future<void> returnToPrevious() => _restoreHistory(_back, _forward);

  @override
  Future<void> goForward() => _restoreHistory(_forward, _back);

  Future<void> _restoreHistory(
    List<_EpubVisit> source,
    List<_EpubVisit> destination,
  ) async {
    if (_disposed || source.isEmpty) {
      return;
    }

    final visit = source.last;
    await _goTo(
      visit.location,
      onCommit: (previous) {
        source.removeLast();
        destination.add(previous);
        _referenceOrigin = visit.referenceOrigin;
        _tableOffsets = visit.tableOffsets;
      },
    );
  }

  Future<void> followLink(
    String href, {
    Future<bool> Function()? confirmNavigation,
  }) async {
    final uri = Uri.tryParse(href.trim());

    if (_disposed || _worker == null || uri == null) {
      return;
    }

    final revision = _documentRevision;

    try {
      if (isExternalEpubLink(uri)) {
        await _document?.onOpenLink?.call(uri);
        return;
      }

      final previous = locator;
      final generation = _navigationGeneration;
      bool stale() =>
          generation != _navigationGeneration || previous != locator;

      final target = await _linkTarget(previous, uri);

      if (target == null || stale()) {
        return;
      }

      if (confirmNavigation != null &&
          (!await confirmNavigation() || stale())) {
        return;
      }

      await _goTo(target, onCommit: _rememberLink);
    } catch (error) {
      if (_disposed || revision != _documentRevision) {
        return;
      }

      throw ReaderException(
        ReaderErrorCode.engineUnavailable,
        'This link could not be opened.',
        cause: error,
      );
    }
  }

  Future<EpubReaderLocator?> _linkTarget(
    EpubReaderLocator previous,
    Uri uri,
  ) async {
    final destination = _links.resolve(previous.spineIndex, uri);

    if (destination == null) {
      return null;
    }

    final sameChapter = destination.spine == previous.spineIndex;
    final chapter = sameChapter
        ? _currentChapter!
        : await chapterContent(destination.spine);

    if (chapter['missing'] == true) {
      return null;
    }

    final offset = destination.anchor == null
        ? 0
        : (chapter['anchors'] as Map)[destination.anchor] as int?;

    if (offset == null || (sameChapter && previous.textOffset == offset)) {
      return null;
    }

    return _locatorFor(
      destination.spine,
      textOffset: offset,
      local: offset / math.max(1, chapter['length'] as int),
    );
  }

  void _rememberLink(_EpubVisit previous) {
    if (_back.length == _historyLimit) {
      _back.removeAt(0);
    }

    _back.add(previous);
    _forward.clear();
    _tableOffsets = {};

    // A link can land directly on a single-page endnote at the end of the
    // spine. Retain the reading position until the viewport checks the page.
    if (locator.spineIndex == _chapterCount - 1) {
      _referenceOrigin = previous.referenceOrigin ?? previous.location;
    }
  }

  void _clearForward(_EpubVisit previous) {
    if (previous.location != _locator) {
      _tableOffsets = {};
      _forward.clear();
    }
  }

  @override
  Future<void> goTo(ReaderLocator locator) =>
      _goTo(locator, onCommit: _clearForward);

  Future<void> _goTo(
    ReaderLocator locator, {
    _EpubSeek? seek,
    ReaderNavigationCause cause = ReaderNavigationCause.jump,
    ValueChanged<_EpubVisit>? onCommit,
  }) async {
    if (seek == null) {
      cancelPendingSeek();
    }

    if (locator is! EpubReaderLocator ||
        locator.spineIndex >= _chapterCount ||
        _worker == null) {
      throw const ReaderException(
        ReaderErrorCode.invalidDocument,
        'The locator is not valid for the current EPUB.',
      );
    }

    final previous = _locator!;
    _cancelTurns?.call();
    final generation = ++_navigationGeneration;

    if (locator.spineIndex == previous.spineIndex) {
      final target = _resolveLocation(locator);
      await _prepare(target, _blocks, seek);
      _requireCurrent(generation);
      _locator = target;
      _coverage = const [];
      _viewportReady = false;
      _atEnd = false;
      _restorationRevision++;
    } else {
      final request = chapterContent(locator.spineIndex);
      final chapter = await (seek?.wait(request) ?? request);
      _requireCurrent(generation);
      await _prepare(
        _locatorFor(
          locator.spineIndex,
          local: locator.localProgression,
          textOffset: locator.anchor == null
              ? locator.textOffset
              : (chapter['anchors'] as Map)[locator.anchor] as int? ??
                    locator.textOffset,
        ),
        _chapterBlocks(chapter),
        seek,
      );
      _requireCurrent(generation);
      _setChapter(chapter, locator);
    }

    _pendingNavigation = cause;
    final visit = (
      location: previous,
      referenceOrigin: _referenceOrigin,
      tableOffsets: _tableOffsets,
    );
    _referenceOrigin = null;
    onCommit?.call(visit);
    _publish();
  }

  Future<void> _prepare(
    EpubReaderLocator target,
    List<EpubContentBlock> blocks,
    _EpubSeek? seek,
  ) async {
    final preparation = prepareLocation?.call(
      target,
      blocks,
      () => seek?.cancelled ?? false,
    );
    if (preparation != null) await (seek?.wait(preparation) ?? preparation);
  }

  @override
  void cancelPendingSeek() {
    final seek = _activeSeek;
    if (seek == null || seek.cancelled) return;
    _navigationGeneration++;
    seek.cancel();
  }

  @override
  Future<void> goToProgress(double progress) async {
    if (!progress.isFinite || progress < 0 || progress > 1) {
      throw ArgumentError.value(
        progress,
        'progress',
        'must be between 0 and 1',
      );
    }
    if (_worker == null) {
      throw const ReaderException(
        ReaderErrorCode.engineUnavailable,
        'No EPUB document is loaded.',
      );
    }
    cancelPendingSeek();
    final seek = _EpubSeek();
    _activeSeek = seek;

    try {
      await _goTo(
        _progressLocator(progress),
        seek: seek,
        onCommit: _clearForward,
      );
    } catch (_) {
      // A cancelled request must not report a late preparation failure.
      if (!seek.cancelled) rethrow;
    } finally {
      if (identical(_activeSeek, seek)) _activeSeek = null;
    }
  }

  EpubReaderLocator _progressLocator(double progress) {
    final index = _progressIndex!;
    final position = index.position(progress);

    return _locatorFor(
      position.chapter,
      local: progress == 1
          ? 1
          : position.offset / math.max(1, index.lengths[position.chapter]),
      textOffset: position.offset,
    );
  }

  @override
  Future<void> goNext() => turnPage(1);
  @override
  Future<void> goPrevious() => turnPage(-1);

  Future<void> turnPage(int direction, {bool animate = true}) {
    // Mounted pagers serialize commands and pointer turns together. Keeping a
    // second queue here would replay old commands after a seek or reflow.
    if (moveViewport != null &&
        _preferences.layoutMode == ReaderLayoutMode.paginated) {
      return _move(direction, animate: animate);
    }

    final turn = _turnQueue.then((_) => _move(direction, animate: animate));
    _turnQueue = turn.catchError((Object _) {});
    return turn;
  }

  Future<Map<String, Object?>> chapterContent(int index) async {
    final cached = _chapterCache.remove(index);

    if (cached != null) {
      _chapterCache[index] = cached;
      return cached;
    }

    final pending = _chapterRequests[index];

    if (pending != null) {
      return pending;
    }

    final request = _readChapter(index);
    _chapterRequests[index] = request;

    try {
      return await request;
    } finally {
      if (identical(_chapterRequests[index], request)) {
        _chapterRequests.remove(index);
      }
    }
  }

  Future<Map<String, Object?>> _readChapter(int index) async {
    final worker = _worker!;
    final chapter = await worker.chapter(index);

    if (_disposed || !identical(worker, _worker)) {
      throw const ReaderException(
        ReaderErrorCode.engineUnavailable,
        'The document was closed.',
      );
    }

    _cacheChapter(index, chapter);
    return chapter;
  }

  void _cacheChapter(int index, Map<String, Object?> chapter) {
    _chapterCache[index] = chapter;
    var size = _chapterCache.values.fold<int>(
      0,
      (sum, chapter) => sum + (chapter['html'] as String).length,
    );

    while (_chapterCache.length > 3 || size > 4 * 1024 * 1024) {
      final removed = _chapterCache.remove(_chapterCache.keys.first)!;
      size -= (removed['html'] as String).length;
    }
  }

  Future<void> _move(int direction, {required bool animate}) async {
    if (_locator == null) {
      throw const ReaderException(
        ReaderErrorCode.engineUnavailable,
        'No EPUB document is loaded.',
      );
    }
    if (await moveViewport?.call(direction, animate: animate) ?? false) return;
    final index = _locator!.spineIndex + direction;
    if (index < 0 || index >= _chapterCount) {
      throw const ReaderException(
        ReaderErrorCode.navigationBoundary,
        'There is no page in that direction.',
      );
    }
    await _goTo(
      _locatorFor(index, local: direction < 0 ? 1 : 0),
      cause: ReaderNavigationCause.turn,
    );
  }

  void viewportChanged(
    double local, {
    required int textOffset,
    required int pageNumber,
    required int pageCount,
    bool pageCountEstimated = false,
    required int coverageStart,
    required int coverageEnd,
    required List<({int start, int end})> pageRanges,
    required bool atEnd,
  }) {
    _batchingViewport = true;
    _pageCount = pageCount;
    _pageCountEstimated = pageCountEstimated;
    viewportPositionChanged(
      local,
      textOffset: textOffset,
      pageNumber: pageNumber,
    );
    viewportCoverageChanged(
      coverageStart,
      coverageEnd,
      pageRanges: pageRanges,
      atEnd: atEnd,
    );
    _batchingViewport = false;
    _publish();
  }

  void viewportPositionChanged(
    double local, {
    int? textOffset,
    int? pageNumber,
  }) {
    if (_disposed || _locator == null) return;
    final next = _locatorFor(
      _locator!.spineIndex,
      local: local.clamp(0, 1),
      textOffset: textOffset,
    );
    if (pageNumber != null) _visiblePage = pageNumber;
    if (next == _locator) return;
    _locator = next;
    _publish();
  }

  void viewportCoverageChanged(
    int start,
    int end, {
    List<({int start, int end})> pageRanges = const [],
    bool atEnd = false,
  }) {
    if (_disposed || _locator == null) return;
    final coverage = _visibleCoverage(start, end, pageRanges);
    if (!atEnd) _referenceOrigin = null;
    final nextEnd =
        atEnd &&
        _referenceOrigin == null &&
        _locator!.spineIndex == _chapterCount - 1;
    final needsCompletion = nextEnd && _locator!.totalProgression != 1;

    if (_viewportReady &&
        !needsCompletion &&
        _atEnd == nextEnd &&
        listEquals(_coverage, coverage)) {
      return;
    }

    _viewportReady = true;
    _coverage = coverage;
    _atEnd = nextEnd;

    if (nextEnd) {
      final position = _locator!;
      _locator = EpubReaderLocator(
        spineIndex: position.spineIndex,
        localProgression: position.localProgression,
        totalProgression: 1,
        textOffset: position.textOffset,
      );
    }

    _publish();
  }

  List<ReaderContentCoverage> _visibleCoverage(
    int start,
    int end,
    List<({int start, int end})> pages,
  ) {
    if (_contentLength <= 0 || end <= start) return const [];

    final coverage = <ReaderContentCoverage>[];

    for (final page in pages) {
      final visibleStart = math.max(start, page.start);
      final visibleEnd = math.min(end, page.end);
      if (visibleEnd <= visibleStart) continue;

      coverage.add(
        ReaderContentCoverage(
          key: 'epub:${_locator!.spineIndex}:${page.start}:$_contentLength',
          start: visibleStart / _contentLength,
          end: (visibleEnd / _contentLength).clamp(0, 1),
        ),
      );
    }

    return coverage;
  }

  void viewportPreparing() {
    if (_disposed || !_viewportReady) return;
    _viewportReady = false;
    _coverage = const [];
    _publish();
  }

  void viewportPaginationChanged(
    int count,
    int visiblePage, {
    bool estimated = false,
  }) {
    if (_disposed ||
        (_pageCount == count &&
            _visiblePage == visiblePage &&
            _pageCountEstimated == estimated)) {
      return;
    }
    _pageCount = count;
    _pageCountEstimated = estimated;
    _visiblePage = visiblePage;
    _publish();
  }

  @override
  Future<ReaderLocator?> currentLocator() async => _locator;
  @override
  Future<void> updatePreferences(ReaderPreferences preferences) async {
    if (_document == null) {
      throw const ReaderException(
        ReaderErrorCode.engineUnavailable,
        'No EPUB document is loaded.',
      );
    }
    if (_preferences == preferences) return;
    final geometryChanged =
        preferences.copyWith(
          backgroundColor: _preferences.backgroundColor,
          foregroundColor: _preferences.foregroundColor,
          brightness: _preferences.brightness,
          followAppTheme: _preferences.followAppTheme,
          pageTurnAnimation: _preferences.pageTurnAnimation,
        ) !=
        _preferences;
    _preferences = preferences;
    if (geometryChanged) {
      _cancelTurns?.call();
      _coverage = const [];
      _viewportReady = false;
      _atEnd = false;
      _restorationRevision++;
    }
    _publish();
  }

  String get _locationLabel {
    final locator = _locator!;
    final chapter = 'Chapter ${locator.spineIndex + 1} of $_chapterCount';
    final pages = _progressIndex!;

    if (_document!.pagination != null) {
      final number = pages.pageNumber(locator);
      return '$chapter · Page $number of ${pages.pageCount}';
    }

    if (_pageCount <= 0) return chapter;
    return '$chapter · Page $_visiblePage of $_pageCount';
  }

  void _publish() {
    if (_disposed || _batchingViewport) return;
    snapshot = ReaderReadySnapshot(
      document: _document!,
      coverage: _coverage,
      contentReady: _viewportReady,
      navigationCause: _pendingNavigation,
      atEnd: _atEnd,
      resumeLocator: _viewportReady
          ? _referenceOrigin
          : _displayed?.resumeLocator,
      preferences: _preferences,
      capabilities: capabilities,
      locator: !_viewportReady && _displayed != null
          ? _displayed!.locator
          : _locator,
      toc: _toc,
      locationLabel: !_viewportReady && _displayed != null
          ? _displayed!.locationLabel
          : _locationLabel,
    );
    if (_viewportReady) {
      _displayed = snapshot as ReaderReadySnapshot;
      _pendingNavigation = null;
    }

    notifyListeners();
  }

  @override
  Widget buildViewport(BuildContext context) {
    if (_document == null) {
      throw const ReaderException(
        ReaderErrorCode.engineUnavailable,
        'The EPUB viewport is not ready.',
      );
    }
    return _EpubViewport(engine: this);
  }

  @override
  void dispose() {
    if (_disposed) return;
    cancelPendingSeek();
    _cancelTurns?.call();
    _cancelTurns = null;
    _currentChapter = null;
    _back.clear();
    _forward.clear();
    _tableOffsets = {};
    _referenceOrigin = null;
    _disposed = true;
    _navigationGeneration++;
    _fonts?.dispose();
    _fonts = null;
    _blocks = const [];
    _openingWorker?.dispose();
    _worker?.dispose();
    _worker = null;
    _openingWorker = null;
    moveViewport = null;
    prepareLocation = null;
    _chapterCache.clear();
    _chapterRequests.clear();
    super.dispose();
  }
}

final class _EpubSeek {
  final _cancellation = Completer<void>();
  bool get cancelled => _cancellation.isCompleted;
  void cancel() => _cancellation.complete();

  Future<T> wait<T>(Future<T> operation) => Future.any([
    operation,
    _cancellation.future.then<T>((_) => throw const _CancelledSeek()),
  ]);
}

final class _CancelledSeek implements Exception {
  const _CancelledSeek();
}
