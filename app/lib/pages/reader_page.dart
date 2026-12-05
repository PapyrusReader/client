import 'package:papyrus/config/page_history.dart';
import 'package:papyrus/services/reading_device_identity.dart';
import 'dart:async';
import 'dart:convert';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:papyrus/themes/app_accessibility.dart';
import 'package:papyrus/widgets/shared/app_page_bar.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/reader/reading_activity_tracker.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/media/media_cache_service.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/reader/reader_book_adapter.dart';
import 'package:papyrus/reader/reader_session.dart';
import 'package:papyrus/reader/reader_panel_route.dart';
import 'package:papyrus/reader/reader_library.dart';
import 'package:papyrus/reader/reader_bookmark_button.dart';
import 'package:papyrus/reader/reader_library_panel.dart';
import 'package:papyrus/services/book_import_service_stub.dart'
    if (dart.library.js_interop) 'package:papyrus/services/book_import_service.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

class ReaderPage extends StatefulWidget {
  const ReaderPage({super.key, required this.bookId, this.location});

  final String bookId;
  final String? location;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  final _controller = ReaderController(registry: ReaderEngineRegistry.defaults());
  ReaderLibrary? _library;
  Book? _book;
  ReaderDocument? _document;
  ReaderLocator? _initialLocator;
  ReaderPreferences? _initialPreferences;
  ReaderPreferences? _lastReaderPreferences;
  ReaderSession? _session;
  String? _error;
  bool _startedLoading = false;
  final Map<int, Offset> _viewportPointers = {};
  ReadingActivityTracker? _tracker;
  DataStore? _trackingStore;
  Timer? _finishTimer;
  bool _finishPrompted = false;
  bool _promptOpen = false;
  bool _closing = false;
  bool _foreground = true;
  String? _trackingError;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_observeScrollKey);

    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
        _tracker?.setForeground(_foreground && !_promptOpen);

        if (!_foreground) {
          _finishTimer?.cancel();
          _finishTimer = null;
        }
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    if (_startedLoading) {
      return;
    }

    _startedLoading = true;
    _load();
  }

  Future<void> _load() async {
    final dataStore = context.read<DataStore>();
    final repository = dataStore.requireBookRepository();
    final trackingRepository = dataStore.trackingRepository;
    final bookId = widget.bookId;

    bool checkLibrary() {
      if (dataStore.isBookRepositoryCurrent(repository) && trackingRepository?.isCurrent != false) {
        return true;
      }

      setState(() => _error = 'Your library changed. Reopen this book from the library.');
      return false;
    }

    Book? book;
    var lookupFailed = false;

    try {
      // A tracking write can commit before the library snapshot publishes the new locator.
      book = await repository.getById(bookId);
    } catch (_) {
      lookupFailed = true;
    }

    if (!mounted || !checkLibrary()) {
      return;
    }

    book ??= dataStore.getBook(bookId);

    if (book == null && !lookupFailed && !dataStore.isLoaded) {
      await dataStore.waitUntilLoaded();

      if (!mounted || !checkLibrary()) {
        return;
      }

      book = dataStore.getBook(bookId);
    }

    if (book == null) {
      setState(() => _error = lookupFailed ? 'Could not load this book.' : 'Book not found.');
      return;
    }

    final format = ReaderBookAdapter.formatFor(book.fileFormat);

    if (format == null) {
      setState(() {
        _book = book;
        _error = 'This book format is not supported yet.';
      });

      return;
    }

    final ReaderLocator? launchLocator;

    try {
      launchLocator = widget.location == null
          ? ReaderBookAdapter.restoreLocator(book)
          : ReaderBookAdapter.decodeLocation(book, widget.location!);
    } on FormatException {
      setState(() => _error = 'This saved location could not be opened.');
      return;
    }

    try {
      final importService = context.read<BookImportService>();

      final bytes = await context.read<MediaCacheService>().ensureBookFileCached(
        book,
        readLocalBookFile: importService.getBookFile,
        writeLocalBookFile: importService.storeBookFile,
        downloadMedia: context.read<AuthProvider>().downloadMedia,
      );

      if (!mounted || !checkLibrary()) {
        return;
      }

      ReadingActivityTracker? tracker;

      if (trackingRepository != null) {
        tracker = ReadingActivityTracker(
          repository: trackingRepository,
          book: book,
          shelfIds: dataStore.getShelfIdsForBook(book.id),
          deviceId: ReadingDeviceIdentity.current,
          onError: (error) {
            if (!mounted || _trackingError != null) {
              return;
            }

            _trackingError = error.toString();

            ScaffoldMessenger.maybeOf(
              context,
            )?.showSnackBar(const SnackBar(content: Text('Reading activity could not be saved. Retrying.')));
          },
        );

        tracker.setForeground(_foreground);
      }

      _tracker = tracker;
      _library = ReaderLibrary(store: dataStore, bookId: book.id);
      _trackingStore = dataStore;
      dataStore.addListener(_scopeChanged);

      final session = ReaderSession(
        book: book,
        preserveLocation: widget.location != null,
        tracker: tracker,
        saveBook: (updated) => unawaited(dataStore.updateBookAndWait(updated, repository: repository, previous: book)),
      );

      final preferenceStore = context.read<PreferencesProvider>();
      final auth = context.read<AuthProvider>();
      final viewScope = auth.user == null ? 'guest' : jsonEncode([auth.serverKey, auth.user!.userId]);
      PdfViewState? savedView;

      if (widget.location == null) {
        try {
          savedView = PdfViewState.fromJson(preferenceStore.pdfView(viewScope, book.id));
        } on FormatException {
          savedView = null;
        }
      }

      final preferences = ReaderBookAdapter.preferencesFor(
        context.read<PreferencesProvider>(),
        Theme.of(context).colorScheme,
        pdf: format == ReaderFormat.pdf,
      );

      setState(() {
        _book = book;

        _document = ReaderDocument(
          id: book!.id,
          format: format,
          title: book.title,
          author: book.author,
          loadBytes: () async => bytes,
          initialPdfView: savedView,
          onPdfViewChanged: (view) {
            if (!session.isLocationVisit && dataStore.isBookRepositoryCurrent(repository)) {
              unawaited(preferenceStore.savePdfView(viewScope, book!.id, view.toJson()));
            }
          },
          onOpenLink: (uri) async {
            if (!{'https', 'http', 'mailto'}.contains(uri.scheme.toLowerCase()) ||
                !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
              throw StateError('This link could not be opened.');
            }
          },
        );

        _initialLocator = launchLocator;
        _initialPreferences = preferences;
        _lastReaderPreferences = preferences;
        _session = session;
      });
    } catch (_) {
      if (!mounted) {
        return;
      }

      setState(() => _error = 'Could not open this book file.');
    }
  }

  void _scopeChanged() {
    _tracker?.updateScope(_trackingStore!.getShelfIdsForBook(widget.bookId));

    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_observeScrollKey);
    _trackingStore?.removeListener(_scopeChanged);
    _finishTimer?.cancel();
    _lifecycle.dispose();
    _session?.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;

    if (error != null) {
      return Scaffold(
        appBar: AppPageBar(context: context, leading: const AppBackButton()),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(error, textAlign: TextAlign.center),
          ),
        ),
      );
    }

    final book = _book;
    final document = _document;
    final preferences = _initialPreferences;

    if (book == null || document == null || preferences == null) {
      return Scaffold(
        backgroundColor: Theme.of(context).colorScheme.surface,
        body: ReaderSystemTextScope(
          child: SafeArea(
            child: ReaderOpeningView(onBack: _close, child: _openingIndicator),
          ),
        ),
      );
    }

    final readerPage = Scaffold(
      body: ReaderSystemTextScope(
        child: PapyrusReader(
          document: document,
          controller: _controller,
          theme: ReaderThemeData.fromTheme(Theme.of(context)).copyWith(sidePanelWidth: 420),
          highlights: _library!.highlights,
          onEditHighlight: (highlight) => _library!.editHighlight(context, highlight),
          onRemoveHighlight: (highlight) => _library!.removeHighlight(context, highlight),
          onAnnotate: (selection) => _library!.annotate(context, _controller.snapshot, selection),
          initialLocator: _initialLocator,
          initialPreferences: preferences,
          builders: ReaderUiBuilders(
            viewport: (_, viewport) => Listener(
              onPointerDown: (event) {
                _session?.clearScrollIntent();
                _viewportPointers[event.pointer] = event.position;
              },
              onPointerMove: (event) {
                final start = _viewportPointers[event.pointer];

                if (_viewportPointers.length == 1 &&
                    start != null &&
                    (event.position.dy - start.dy).abs() > kTouchSlop) {
                  _recordScrollIntent();
                }
              },
              onPointerUp: (event) => _viewportPointers.remove(event.pointer),
              onPointerCancel: (event) => _viewportPointers.remove(event.pointer),
              onPointerSignal: (event) {
                if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
                  _recordScrollIntent();
                }
              },
              onPointerPanZoomUpdate: (event) {
                if (event.panDelta.dy != 0 && event.scale == 1) {
                  _recordScrollIntent();
                }
              },
              child: viewport.viewport,
            ),
            searchEmpty: (_) => const EmptyState.compact(
              icon: Icons.search_off,
              title: 'No results found',
              subtitle: 'Try a different word or phrase.',
            ),
            loading: (context, state) => _openingIndicator,
            tableOfContents: (context, panel) => ReaderLibraryPanel(
              library: _library!,
              panel: panel,
              onLocationVisit: _session!.beginLocationVisit,
            ),
            toolbarActions: (context, state) => [
              ReaderBookmarkButton(
                library: _library!,
                snapshot: state.snapshot,
                isBusy: state.isBusy,
                // Flutter invokes the menu command after dismissing its overlay.
                onMenuToggle: state.actionsInMenu ? () => _library!.toggleBookmark(context, state.snapshot) : null,
              ),
              if (state.actionsInMenu)
                MenuItemButton(
                  leadingIcon: const Icon(Icons.note_add_outlined),
                  onPressed: state.isBusy || !_library!.isCurrent ? null : () => _library!.addNote(context),
                  child: const Text('New note'),
                )
              else
                IconButton(
                  tooltip: 'New note',
                  icon: const Icon(Icons.note_add_outlined),
                  onPressed: state.isBusy || !_library!.isCurrent ? null : () => _library!.addNote(context),
                ),
            ],
            compactPanelRoute: (_, panel) =>
                buildReaderPanelRoute(context, panel, bookTitle: book.title, showTitle: false),
          ),
          onLocatorChanged: _session!.updateLocator,
          onActivity: _onActivity,
          onPreferencesChanged: (updated) {
            if (_lastReaderPreferences == updated) {
              return;
            }

            _lastReaderPreferences = updated;

            ReaderBookAdapter.persistPreferences(
              context.read<PreferencesProvider>(),
              updated,
              pdf: document.format == ReaderFormat.pdf,
            );
          },
          onBack: _close,
        ),
      ),
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _close();
        }
      },
      child: readerPage,
    );
  }

  KeyEventResult _observeScrollKey(KeyEvent event) {
    if (!mounted ||
        event is KeyUpEvent ||
        ModalRoute.of(context)?.isCurrent != true ||
        !const [
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.arrowDown,
          LogicalKeyboardKey.pageUp,
          LogicalKeyboardKey.pageDown,
          LogicalKeyboardKey.space,
        ].contains(event.logicalKey)) {
      return KeyEventResult.ignored;
    }

    final focusContext = FocusManager.instance.primaryFocus?.context;

    if (focusContext?.widget is! EditableText && focusContext?.findAncestorWidgetOfExactType<EditableText>() == null) {
      _recordScrollIntent();
    }

    return KeyEventResult.ignored;
  }

  void _recordScrollIntent() {
    if (_controller.preferences.layoutMode == ReaderLayoutMode.scroll &&
        !HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isMetaPressed) {
      _session?.recordScrollIntent();
    }
  }

  void _onActivity(ReaderActivityEvent event) {
    _session?.onActivity(event);

    if (_session?.isLocationVisit == true || !event.atEnd || !event.visible || !event.ready) {
      _finishTimer?.cancel();
      _finishTimer = null;

      if (!event.atEnd) {
        _finishPrompted = false;
      }

      return;
    }

    if (_foreground &&
        !_finishPrompted &&
        _finishTimer == null &&
        context.read<DataStore>().getBook(widget.bookId)?.readingStatus != LibraryReadingStatus.completed) {
      _finishTimer = Timer(const Duration(seconds: 10), _confirmFinished);
    }
  }

  Future<void> _confirmFinished() async {
    _finishTimer = null;

    if (!mounted || _closing || !_foreground || _tracker?.repository.isCurrent == false) {
      return;
    }

    _finishPrompted = true;
    _promptOpen = true;
    _tracker?.setForeground(false);

    final finished = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Finished this book?'),
        content: const Text('Mark it as finished to update your library and reading goals.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not yet')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Mark finished')),
        ],
      ),
    );

    if (!mounted) {
      return;
    }

    try {
      if (finished == true && _tracker?.repository.isCurrent != false) {
        final store = context.read<DataStore>();
        final book = store.getBook(widget.bookId);

        if (book != null) {
          await store.updateBookAndWait(
            book.copyWith(readingStatus: LibraryReadingStatus.completed, completedAt: DateTime.now()),
            previous: book,
            completionSource: 'reader',
            completionDeviceId: _tracker?.deviceId,
          );
        }
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('Could not save completion. Please try again from book details.')),
        );
      }
    } finally {
      _promptOpen = false;
      _tracker?.setForeground(_foreground);
    }
  }

  Future<void> _close() async {
    if (_closing) {
      return;
    }

    _closing = true;
    _finishTimer?.cancel();

    try {
      await _tracker?.close();
      await _session?.flush();
    } catch (_) {
      _closing = false;

      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(const SnackBar(content: Text('Could not save reading activity. Please try leaving again.')));
      }

      return;
    }

    if (!mounted) {
      return;
    }

    if (context.canPop()) {
      popAppPage(context);
      return;
    }

    context.goNamed('BOOK_DETAILS', pathParameters: {'bookId': widget.bookId});
  }
}

const _openingIndicator = Center(child: AppCircularProgressIndicator(semanticsLabel: 'Opening book'));
