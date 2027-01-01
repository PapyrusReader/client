import 'package:papyrus/config/page_history.dart';
import 'package:papyrus/services/reading_device_identity.dart';
import 'dart:async';
import 'dart:convert';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:papyrus/themes/app_accessibility.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_page_bar.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/reader/reading_activity_tracker.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/services/book_download_service.dart';
import 'package:papyrus/media/media_cache_service.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/book_storage_status_controller.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/reader/reader_book_adapter.dart';
import 'package:papyrus/reader/reading_defaults.dart';
import 'package:papyrus/reader/reader_session.dart';
import 'package:papyrus/reader/reader_panel_route.dart';
import 'package:papyrus/reader/reader_library.dart';
import 'package:papyrus/reader/reader_bookmark_button.dart';
import 'package:papyrus/reader/reader_library_panel.dart';
import 'package:papyrus/reader/dictionary/reader_dictionary.dart';
import 'package:papyrus/reader/reader_lookup.dart';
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
  ReaderDictionary? _dictionary;
  ReaderDocument? _document;
  ReaderLocator? _initialLocator;
  ReaderPreferences? _initialPreferences;
  ReaderPreferences? _lastReaderPreferences;
  ReaderSession? _session;
  String? _error;
  VoidCallback? _retryDownload;
  bool _startedLoading = false;
  final Map<int, Offset> _viewportPointers = {};
  ReadingActivityTracker? _tracker;
  DataStore? _trackingStore;
  bool _closing = false;
  bool _confirmingNavigation = false;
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
        _session?.setForeground(_foreground);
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

      setState(() {
        _retryDownload = null;
        _error = 'Your library changed. Reopen this book from the library.';
      });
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

      context.read<BookStorageStatusController?>()?.markAvailable(book.id);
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
      }

      _tracker = tracker;
      _library = ReaderLibrary(store: dataStore, bookId: book.id);
      _trackingStore = dataStore;
      dataStore.addListener(_scopeChanged);

      final session = ReaderSession(
        book: book,
        preserveLocation: widget.location != null,
        tracker: tracker,
        saveBook: (updated) async {
          if (dataStore.isBookRepositoryCurrent(repository)) {
            await dataStore.updateBookAndWait(
              updated,
              repository: repository,
              previous: dataStore.getBook(bookId),
              completionSource: 'reader',
            );
          }
        },
      )..setForeground(_foreground);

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

      final preferences = preferenceStore.readerPreferences(format, Theme.of(context).colorScheme);

      setState(() {
        _book = book;
        _dictionary = ReaderDictionary.forLanguage(book!.language);

        _document = ReaderDocument(
          id: book.id,
          format: format,
          title: book.title,
          author: book.author,
          loadBytes: () async => bytes,
          pagination: (pageCount: book.pageCount, onReady: session.setPageMap),
          initialPdfView: savedView,
          onPdfViewChanged: (view) {
            if (!session.isLocationVisit && dataStore.isBookRepositoryCurrent(repository)) {
              unawaited(preferenceStore.savePdfView(viewScope, book!.id, view.toJson()));
            }
          },
          onOpenLink: (uri) async {
            final webLink = uri.isScheme('https') && uri.host.isNotEmpty && uri.userInfo.isEmpty;
            final email = uri.isScheme('mailto') && !uri.hasAuthority && uri.path.isNotEmpty;

            if (!(webLink || email) || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
              throw StateError('This link could not be opened.');
            }
          },
        );

        _initialLocator = launchLocator;
        _initialPreferences = preferences;
        _lastReaderPreferences = preferences;
        _session = session;
      });
    } catch (error) {
      if (mounted) {
        _showOpeningError(error, checkLibrary);
      }
    }
  }

  void _showOpeningError(Object error, bool Function() checkLibrary) {
    final unavailable = isServiceUnavailable(error);

    void retry() {
      if (_retryDownload == null || !checkLibrary()) {
        return;
      }

      setState(() {
        _retryDownload = null;
        _error = null;
      });
      unawaited(_load());
    }

    setState(() {
      _error = unavailable ? bookDownloadUnavailableMessage : 'Could not open this book file.';
      _retryDownload = unavailable ? retry : null;
    });
  }

  void _scopeChanged() {
    _tracker?.updateScope(_trackingStore!.getShelfIdsForBook(widget.bookId));
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_observeScrollKey);
    _trackingStore?.removeListener(_scopeChanged);
    _lifecycle.dispose();
    _session?.dispose();
    _controller.dispose();

    for (final dictionary in ReaderDictionary.available) {
      dictionary.release();
    }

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
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(error, textAlign: TextAlign.center),
                if (_retryDownload != null) TextButton(onPressed: _retryDownload, child: const Text('Retry')),
              ],
            ),
          ),
        ),
      );
    }

    final mobile = MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall;
    final height = mobile ? AppPageToolbar.height(context) : null;
    final readerTheme = ReaderThemeData.fromTheme(Theme.of(context)).copyWith(
      sidePanelWidth: 420,
      compactToolbarHeight: height,
      wideToolbarHeight: height,
    );

    return AppBarTheme(
      data: AppBarTheme.of(context).copyWith(
        leadingWidth: mobile ? AppPageToolbar.padding.horizontal + TouchTargets.mobileRecommended : null,
      ),
      child: _buildReader(context, readerTheme),
    );
  }

  Widget _buildReader(BuildContext context, ReaderThemeData readerTheme) {
    final book = _book;
    final document = _document;
    final preferences = _initialPreferences;

    if (book == null || document == null || preferences == null) {
      return Scaffold(
        backgroundColor: Theme.of(context).colorScheme.surface,
        body: ReaderSystemTextScope(
          child: SafeArea(
            child: ReaderOpeningView(theme: readerTheme, onBack: _close, child: _openingIndicator),
          ),
        ),
      );
    }

    // Progress and sync acknowledgements do not change the open document.
    // The bookmark button and library panel listen for their own updates.
    context.select<DataStore, List<Object?>>(
      (store) => [
        _library!.isCurrent,
        for (final annotation in store.getAnnotationsForBook(book.id))
          if (annotation.location.selection != null) [annotation.id, annotation.color, annotation.location.selection],
      ],
    );

    final readerPage = Scaffold(
      body: ReaderSystemTextScope(
        child: PapyrusReader(
          document: document,
          controller: _controller,
          theme: readerTheme,
          highlights: _library!.highlights,
          onEditHighlight: (highlight) => _library!.editHighlight(context, highlight),
          onRemoveHighlight: (highlight) => _library!.removeHighlight(context, highlight),
          onSelectionStarted: () => _prepareDictionary().ignore(),
          onAnnotate: (selection) => _library!.annotate(context, _controller.snapshot, selection),
          onDefine: (selection) => defineSelection(
            context,
            selection.text,
            initialDictionary: _dictionary,
            onSelected: (entry) => _dictionary = entry,
          ),
          onTranslate: !kIsWeb && defaultTargetPlatform == TargetPlatform.android
              ? (selection) => translateSelection(context, selection.text)
              : null,
          initialLocator: _initialLocator,
          initialPreferences: preferences,
          fontFamilies: readingFonts,
          builders: ReaderUiBuilders(
            viewport: (_, viewport) => Listener(
              onPointerDown: (event) {
                _session?.clearScrollIntent();
                _viewportPointers[event.pointer] = event.position;
              },
              onPointerMove: (event) {
                final start = _viewportPointers[event.pointer];

                if (_viewportPointers.length == 1 && start != null && (event.position - start).distance > kTouchSlop) {
                  _recordScrollIntent();
                }
              },
              onPointerUp: (event) => _viewportPointers.remove(event.pointer),
              onPointerCancel: (event) => _viewportPointers.remove(event.pointer),
              onPointerSignal: (event) {
                if (event is PointerScrollEvent && event.scrollDelta != Offset.zero) {
                  _recordScrollIntent();
                }
              },
              onPointerPanZoomUpdate: (event) {
                if (event.panDelta != Offset.zero && event.scale == 1) {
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
              onLocationVisit: () => setState(_session!.beginLocationVisit),
            ),
            toolbarActions: (context, state) => [
              ReaderBookmarkButton(
                library: _library!,
                snapshot: state.snapshot,
                // Flutter invokes the menu command after dismissing its overlay.
                onMenuToggle: state.actionsInMenu ? () => _library!.toggleBookmark(context, state.snapshot) : null,
              ),
              if (state.actionsInMenu)
                MenuItemButton(
                  leadingIcon: const Icon(Icons.note_add_outlined),
                  onPressed: _library!.isCurrent ? () => _library!.addNote(context) : null,
                  child: const Text('New note'),
                )
              else
                IconButton(
                  tooltip: 'New note',
                  icon: const Icon(Icons.note_add_outlined),
                  onPressed: _library!.isCurrent ? () => _library!.addNote(context) : null,
                ),
            ],
            compactPanelRoute: (_, panel) =>
                buildReaderPanelRoute(context, panel, bookTitle: book.title, showTitle: false),
          ),
          confirmNavigation: _session!.needsConfirmation ? _confirmNavigation : null,
          onLocatorChanged: _session!.updateLocator,
          onActivity: _session!.onActivity,
          onPreferencesChanged: (updated) {
            if (_lastReaderPreferences == updated) {
              return;
            }

            _lastReaderPreferences = updated;

            context.read<PreferencesProvider>().saveReaderPreferences(document.format, updated);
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

  Future<bool> _confirmNavigation() async {
    if (_confirmingNavigation || _closing || !_library!.isCurrent) {
      return false;
    }

    if (!_session!.needsConfirmation) {
      return true;
    }

    _confirmingNavigation = true;

    try {
      final confirmed = await showDialog<bool>(
        context: context,
        animationStyle: AppMotion.animationStyle(context),
        builder: (context) => AlertDialog(
          title: const Text('Update reading position?'),
          content: const Text('Continuing from here will replace your saved reading position.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Continue reading')),
          ],
        ),
      );

      if (!mounted || confirmed != true || _closing || !_library!.isCurrent) {
        return false;
      }

      setState(_session!.confirmNavigation);
      return true;
    } finally {
      _confirmingNavigation = false;
    }
  }

  Future<void> _prepareDictionary() async {
    final initial = _dictionary;
    final entry = initial ?? await ReaderDictionary.firstInstalled(ReaderDictionary.available);

    if (entry == null || entry.progress.value != null || (initial != null && !await entry.checkInstallation())) {
      return;
    }

    if (mounted && _dictionary == initial) {
      _dictionary = entry;
      await entry.load();
    }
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
    if (!HardwareKeyboard.instance.isControlPressed && !HardwareKeyboard.instance.isMetaPressed) {
      _session?.recordScrollIntent();
    }
  }

  Future<void> _close() async {
    if (_closing) {
      return;
    }

    _closing = true;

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
