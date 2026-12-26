import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/widgets/shared/collection_scroll_view.dart';
import 'package:papyrus/config/page_history.dart';
import 'package:papyrus/opds/opds_browser.dart';
import 'package:papyrus/opds/opds_catalogs.dart';
import 'package:papyrus/opds/opds_downloads.dart';
import 'package:papyrus/opds/opds_feed_controls.dart';
import 'package:papyrus/opds/opds_filter_route.dart';
import 'package:papyrus/opds/opds_filters.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/pages/catalog_book_page.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/input/search_field.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/opds/catalog_editor.dart';
import 'package:papyrus/widgets/opds/catalog_source_tile.dart';
import 'package:papyrus/widgets/opds/opds_download_actions.dart';
import 'package:papyrus/widgets/opds/opds_download_panel.dart';
import 'package:papyrus/widgets/opds/opds_feed_view.dart';
import 'package:papyrus/widgets/opds/opds_filter_row.dart';
import 'package:papyrus/widgets/opds/opds_sheet.dart';
import 'package:papyrus/widgets/shared/app_drawer.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:provider/provider.dart';

/// Retains controls during a results request, scoped to the current catalog instance.
class CatalogBrowseState {
  CatalogBrowseState(OpdsCatalogs catalogs, this.header, this.order, {this.filters, this.pageFilter, this.searchOrigin})
    : revision = catalogs.revision;

  // Built-in catalogs reuse the same instance across profiles.
  final int revision;
  final OpdsFeed? header;
  final OpdsPageOrder order;
  final OpdsFilters? filters;
  final String? pageFilter;
  final ({Uri location, CatalogBrowseState browse})? searchOrigin;
}

class CatalogsPage extends StatefulWidget {
  const CatalogsPage({
    super.key,
    this.catalogId,
    this.feedUri,
    this.section,
    this.page,
    this.query = '',
    this.criteria,
    this.localQuery,
    this.browse,
    this.httpClient,
  });

  factory CatalogsPage.fromRoute(GoRouterState state) {
    final params = state.uri.queryParameters;
    final feed = Uri.tryParse(params['feed'] ?? '');
    return CatalogsPage(
      catalogId: state.pathParameters['catalogId'],
      feedUri: feed != null && feed.hasScheme ? feed : null,
      section: params['section'],
      page: int.tryParse(params['page'] ?? ''),
      criteria: params['criteria'],
      localQuery: params['local'],
      browse: state.extra is CatalogBrowseState ? state.extra as CatalogBrowseState : null,
      query: params['q'] ?? '',
    );
  }

  final String? catalogId;
  final Uri? feedUri;
  final int? page;
  final String? section;
  final String query;
  final String? criteria;
  final String? localQuery;
  final CatalogBrowseState? browse;
  final OpdsHttpClient? httpClient;

  @override
  State<CatalogsPage> createState() => _CatalogsPageState();
}

class _CatalogsPageState extends State<CatalogsPage> {
  late final _browser = OpdsBrowser(httpClient: widget.httpClient ?? context.read<OpdsHttpClient>());
  late final _search = TextEditingController(text: widget.query);
  OpdsFilters? _filters;
  OpdsCredentials? _credentials;
  Object? _loadKey;
  bool _reloadRequested = false;
  bool _manualRefresh = false;
  OpdsFeed? _feedForHeader;
  String? _pendingQuery;
  String _pageFilter = '';
  OpdsPageOrder _pageOrder = OpdsPageOrder.original;

  final _feedScroll = CollectionScrollController();
  final _gridAvailableWidth = ValueNotifier(0.0);

  void _scheduleLoad(OpdsCatalogs catalogs) {
    final catalog = widget.catalogId == null ? null : catalogs.find(widget.catalogId!);
    final key = (
      catalogs.scope,
      catalogs.revision,
      widget.catalogId,
      widget.feedUri ?? catalog?.uri,
      widget.criteria,
      widget.localQuery,
      widget.query,
    );

    if (_loadKey == key && !_reloadRequested) {
      return;
    }

    final sameFeed = _loadKey == key;
    if (!sameFeed) {
      final state = widget.browse?.revision == catalogs.revision ? widget.browse : null;
      _filters = state?.filters;
      _feedForHeader = state?.header;
      _pageOrder = state?.order ?? OpdsPageOrder.original;
      _pageFilter = state?.pageFilter ?? widget.localQuery ?? '';
      _pendingQuery = null;
      final text = state?.pageFilter ?? widget.localQuery ?? widget.query;

      if (_search.text.trim() != text) {
        _search.text = text;
      }
    } else {
      _feedForHeader = _browser.feed ?? _feedForHeader;
    }

    _manualRefresh = sameFeed && _reloadRequested;
    _reloadRequested = false;
    _loadKey = key;
    _credentials = null;

    if (!sameFeed) {
      _browser.clear();
    }

    if (catalog == null) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _loadKey != key) {
        return;
      }

      _scrollToTop();

      try {
        final credentials = await catalogs.credentials(catalog.id);

        if (!mounted || _loadKey != key) {
          return;
        }

        _credentials = credentials;
        final uri = widget.feedUri ?? catalog.uri;
        if (_filters == null && widget.criteria != null) {
          final restored = await _browser.restoreFilters(catalog, uri, widget.criteria!, credentials);
          if (!mounted || _loadKey != key) {
            return;
          }
          _filters = restored;
        }
        await _browser.load(
          catalog,
          _filters?.firstPage.first ?? uri,
          credentials: credentials,
          filters: _filters,
          forceRefresh: _manualRefresh,
        );

        if (mounted && _loadKey == key && widget.feedUri == null && _browser.feed != null) {
          catalogs.rememberRoot(catalog, _browser.feed!);
        }
      } catch (error) {
        if (mounted && _loadKey == key) {
          // A catalog can withdraw a facet between requests. Keep the last
          // usable results instead of showing a connection error and Retry.
          if (error is OpdsFilterUnavailable && _searchPage && _filters?.selected.isNotEmpty == true) {
            final route = GoRouterState.of(context).uri;
            final location = route.replace(queryParameters: {...route.queryParameters}..remove('criteria'));
            Router.neglect(
              context,
              () => context.replace(
                location.toString(),
                extra: CatalogBrowseState(
                  catalogs,
                  _feedForHeader,
                  _pageOrder,
                  filters: _filters!.clear(),
                  searchOrigin: widget.browse?.searchOrigin,
                ),
              ),
            );
            _message('This search does not support the selected filters. Showing all matches.');
            return;
          }

          if (error is OpdsFilterUnavailable && ModalRoute.of(context)?.isCurrent == true && context.canPop()) {
            _message(error.message);
            popAppPage(context);
            return;
          }
          setState(() => _browser.recordFailure(error));
        }
      }
    });
  }

  Future<void> _edit(OpdsCatalogs catalogs, [OpdsCatalog? catalog]) =>
      CatalogEditor.show(context, catalogs: catalogs, catalog: catalog);

  Future<void> _remove(OpdsCatalogs catalogs, OpdsCatalog catalog) async {
    final scope = catalogs.scope;
    ScaffoldMessenger.of(context).clearSnackBars();

    final confirmed = await showOpdsSheet<bool>(
      context,
      title: 'Delete catalog',
      cancelLabel: 'Cancel',
      saveLabel: 'Delete',
      onSave: () => Navigator.of(context, rootNavigator: true).pop(true),
      child: Text(
        'This will delete “${catalog.name}” and its saved credentials. '
        'Downloaded books will remain in your library.',
      ),
    );

    if (confirmed != true || !mounted || catalogs.scope != scope) {
      return;
    }

    try {
      await catalogs.remove(catalog.id);

      if (!mounted || catalogs.scope != scope) {
        return;
      }

      if (widget.catalogId == catalog.id && ModalRoute.isCurrentOf(context) == true) {
        context.go('/library/catalogs');
      }
    } catch (error) {
      if (mounted) {
        _message(opdsErrorMessage(error));
      }
    }
  }

  void _navigate(
    OpdsCatalog catalog,
    Uri uri, {
    String query = '',
    String? section,
    int? page,
    CatalogBrowseState? browse,
  }) {
    try {
      validateOpdsUri(uri);

      final location = Uri(
        path: '/library/catalogs/${Uri.encodeComponent(catalog.id)}',
        queryParameters: {
          'feed': uri.toString(),
          'section': ?section,
          if (page != null && page > 1) 'page': page.toString(),
          if (query.isNotEmpty) 'q': query,
          'criteria': ?browse?.filters?.criteria,
          if (browse?.pageFilter?.isNotEmpty == true) 'local': browse!.pageFilter!,
        },
      ).toString();

      if (query.isEmpty || query == widget.query) {
        context.push(location, extra: browse);
      } else if (widget.query.isEmpty) {
        // Keep the editor mounted while the results change under it.
        context.replace(location, extra: browse);
      } else {
        Router.neglect(context, () => context.replace(location, extra: browse));
      }
    } catch (error) {
      _message(opdsErrorMessage(error));
    }
  }

  // A cleared search can have older result pages underneath it. Back from
  // the restored catalog root should go straight to the catalog list.
  bool get _clearedSearch => widget.feedUri == null && widget.browse != null;

  bool get _searchPage => widget.query.isNotEmpty && (widget.browse == null || widget.browse!.searchOrigin != null);

  void _back(OpdsCatalog? catalog) {
    final router = GoRouter.of(context);
    final origin = widget.browse?.searchOrigin;

    if (_clearedSearch) {
      router.go('/library/catalogs');
    } else if (_searchPage && catalog != null) {
      if (origin == null || widget.browse?.revision != context.read<OpdsCatalogs>().revision) {
        router.go('/library/catalogs/${Uri.encodeComponent(catalog.id)}');
        return;
      }

      Router.neglect(context, () => router.replace(origin.location.toString(), extra: origin.browse));
    } else if (router.routerDelegate.currentConfiguration.last is ImperativeRouteMatch && router.canPop()) {
      popAppPage(context);
    } else if (catalog != null && widget.feedUri != null && widget.feedUri != catalog.uri) {
      // A refreshed/shared subsection has no earlier visit in its route stack.
      // Return to this catalog's root before leaving the catalog altogether.
      router.go('/library/catalogs/${Uri.encodeComponent(catalog.id)}');
    } else {
      router.go('/library/catalogs');
    }
  }

  Future<void> _searchCatalog(OpdsCatalog catalog, String query) async {
    final catalogs = context.read<OpdsCatalogs>();
    final header = _browser.feed ?? _feedForHeader;

    if (query.isEmpty) {
      _pendingQuery = null;

      if (widget.query.isNotEmpty) {
        context.replace(
          '/library/catalogs/${Uri.encodeComponent(catalog.id)}',
          extra: CatalogBrowseState(catalogs, header, OpdsPageOrder.original),
        );
      }

      return;
    }

    if (query == widget.query || query == _pendingQuery) {
      return;
    }

    final origin = widget.query.isEmpty
        ? (
            location: GoRouterState.of(context).uri,
            browse: CatalogBrowseState(catalogs, header, _pageOrder, filters: _filters),
          )
        : widget.browse?.searchOrigin;

    final key = _loadKey;
    _pendingQuery = query;
    bool current() =>
        mounted &&
        key == _loadKey &&
        query == _pendingQuery &&
        query == _search.text.trim() &&
        ModalRoute.isCurrentOf(context) == true;

    try {
      final uri = await _browser.search(query, fallback: header?.searchLink ?? _filters?.base.searchLink);

      if (!current()) {
        return;
      }

      _navigate(
        catalog,
        uri,
        query: query,
        browse: CatalogBrowseState(
          catalogs,
          header,
          _pageOrder,
          filters: header == null ? null : (_filters ?? OpdsFilters(header)).search(uri),
          searchOrigin: origin,
        ),
      );
    } catch (error) {
      if (current()) {
        _message(opdsErrorMessage(error));
      }
    } finally {
      if (key == _loadKey && _pendingQuery == query) {
        _pendingQuery = null;
      }
    }
  }

  void _message(String text) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(snackBarAnimationStyle: AppMotion.animationStyle(context), SnackBar(content: Text(text)));

  @override
  void dispose() {
    _browser.dispose();
    _search.dispose();
    _feedScroll.dispose();
    _gridAvailableWidth.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final catalogs = context.watch<OpdsCatalogs>();
    _scheduleLoad(catalogs);
    final catalog = widget.catalogId == null ? null : catalogs.find(widget.catalogId!);
    final desktop = MediaQuery.sizeOf(context).width >= Breakpoints.desktopSmall;

    return SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final gutter = constraints.maxWidth < Breakpoints.tablet ? Spacing.md : Spacing.lg;

          if (catalog != null) {
            return PopScope(
              canPop: !_searchPage && !_clearedSearch,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) {
                  _back(catalog);
                }
              },
              child: AnimatedBuilder(
                animation: Listenable.merge([_browser, context.read<OpdsDownloads>().library]),
                builder: (_, _) => _catalogPage(catalogs, catalog, libraryPageHorizontalPadding(context)),
              ),
            );
          }

          final content = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(catalogs, catalog),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(gutter, gutter, gutter, 0),
                  child: CollectionScrollView(child: _catalogContent(catalogs)),
                ),
              ),
            ],
          );

          if (desktop || widget.catalogId != null) {
            return content;
          }

          return Stack(
            fit: StackFit.expand,
            children: [
              content,
              Positioned(
                right: Spacing.md,
                bottom: Spacing.md,
                child: FloatingActionButton(
                  tooltip: 'Add catalog',
                  onPressed: catalogs.scope == null ? null : () => _edit(catalogs),
                  child: const Icon(Icons.add),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _catalogPage(OpdsCatalogs catalogs, OpdsCatalog catalog, double gutter) {
    final feed = _browser.authorizationFailed || _browser.cacheInvalidated ? null : _browser.feed ?? _feedForHeader;
    final remoteSearch =
        feed?.searchLink != null ||
        catalogs.supportsSearch(catalog) ||
        widget.query.isNotEmpty ||
        (_clearedSearch && _browser.feed == null);
    final compact = MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall;
    final showSection = feed != null && (!compact || widget.query.isEmpty);
    final toolbar = feed == null && !remoteSearch
        ? null
        : LibraryToolbar(
            search: _searchField(catalog, remote: remoteSearch),
            actions: [_refreshButton()],
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(catalogs, catalog, section: showSection ? _sectionTitle(catalog, feed) : null),
        SizedBox(height: compact ? Spacing.sm : Spacing.md),
        if (toolbar != null)
          Padding(
            padding: EdgeInsets.fromLTRB(gutter, 0, gutter, Spacing.sm),
            child: toolbar,
          ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: ListenableBuilder(
              listenable: catalogs.viewChanges,
              builder: (_, _) => _feedView(catalog, feed, remoteSearch ? null : _pageFilter),
            ),
          ),
        ),
      ],
    );
  }

  void _scrollToTop() {
    if (_feedScroll.hasClients) {
      _feedScroll.jumpTo(0);
    }
  }

  String? _sectionTitle(OpdsCatalog catalog, OpdsFeed feed) {
    final title = feed.sectionTitle(catalog.name);
    final selected = widget.section?.trim() ?? '';
    final redundant =
        title.isEmpty || title == catalog.name || const {'browse', 'untitled catalog'}.contains(title.toLowerCase());
    final generic = redundant || const {'all books', 'books', 'liste des ebooks'}.contains(title.toLowerCase());

    if (generic && widget.query.isNotEmpty) {
      return 'Results for “${widget.query}”';
    }

    if (generic && selected.isNotEmpty) {
      return selected;
    }

    return redundant ? null : title;
  }

  Widget _searchField(OpdsCatalog catalog, {required bool remote}) {
    final phone = MediaQuery.sizeOf(context).width < Breakpoints.tablet;

    return SearchField(
      controller: _search,
      hintText: remote ? (phone ? 'Search' : 'Search this catalog') : 'Search this page',
      submitTooltip: remote ? 'Search catalog' : 'Search this page',
      submitAtStart: phone,
      onChanged: (query) {
        if (remote) {
          unawaited(_searchCatalog(catalog, query));
        } else if (query != _pageFilter) {
          setState(() => _pageFilter = query);
          _scrollToTop();
        }
      },
    );
  }

  Widget _refreshButton() {
    final refreshing = _manualRefresh && _browser.loading;
    final unavailable = _browser.feed == null && _browser.error == null;

    return IconButton(
      key: const Key('opds-refresh'),
      tooltip: _waitingToRetry && _browser.feed != null ? _retryLabel : 'Refresh catalog',
      onPressed: refreshing || unavailable ? null : _retryAction,
      icon: refreshing && _browser.feed != null
          ? const SizedBox.square(
              dimension: 24,
              child: AppCircularProgressIndicator(strokeWidth: 2, semanticsLabel: 'Refreshing catalog'),
            )
          : const Icon(Icons.refresh),
    );
  }

  Widget _header(OpdsCatalogs catalogs, OpdsCatalog? catalog, {String? section}) {
    final mobile = MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall;
    final downloads = context.read<OpdsDownloads>();

    final downloadsButton = OpdsDownloadsButton(
      compact: mobile,
      downloads: downloads,
      onRetry: (job) => unawaited(retryOpdsDownload(context, job)),
      menuItems: mobile && catalog != null
          ? [
              PopupMenuItem(value: () => _edit(catalogs, catalog), child: const Text('Edit')),
              PopupMenuItem(value: () => _remove(catalogs, catalog), child: const Text('Delete')),
            ]
          : null,
    );

    if (widget.catalogId == null) {
      return LibraryCollectionHeader(
        title: 'Catalogs',
        onMenuPressed: () => openAppDrawer(context, Scaffold.maybeOf(context)),
        actions: [
          downloadsButton,
          if (!mobile)
            LibraryAddButton(label: 'Add catalog', onPressed: catalogs.scope == null ? null : () => _edit(catalogs)),
        ],
      );
    }

    return LibraryPageHeader(
      compact: mobile,
      key: mobile ? const Key('catalog-mobile-header') : null,
      title: catalog?.name ?? 'Catalogs',
      titleStyle: LibraryCollectionHeader.titleStyle(context),
      titleMaxLines: mobile ? 1 : 2,
      section: section,
      dividerKey: const Key('catalog-header-divider'),
      leading: IconButton(
        tooltip: 'Back',
        icon: mobile ? const BackButtonIcon() : const Icon(Icons.arrow_back),
        onPressed: () => _back(catalog),
      ),
      actions: [
        downloadsButton,
        if (!mobile && catalog != null)
          IconButton(
            tooltip: 'Edit catalog',
            onPressed: () => _edit(catalogs, catalog),
            icon: const Icon(Icons.settings_outlined),
          ),
      ],
    );
  }

  Widget _catalogContent(OpdsCatalogs catalogs) {
    if (catalogs.error != null) {
      return _empty(
        'Could not load catalogs',
        detail: catalogs.error,
        action: 'Retry',
        onAction: catalogs.reload,
        icon: Icons.cloud_off_outlined,
      );
    }

    if (catalogs.scope == null) {
      return const Center(child: Text('Waiting for your library…'));
    }

    if (widget.catalogId != null) {
      return _empty(
        'Catalog unavailable',
        detail: 'This catalog is not saved for the active account.',
        action: 'All catalogs',
        onAction: () => context.go('/library/catalogs'),
      );
    }

    final sources = catalogs.catalogs;
    if (sources.isEmpty) {
      return const EmptyState(
        icon: Icons.local_library_outlined,
        title: 'No catalogs yet',
        subtitle: 'Add an OPDS catalog to browse books.',
      );
    }

    return ListView.separated(
      key: ValueKey(catalogs.scope),
      padding: EdgeInsets.only(bottom: MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall ? 96 : Spacing.lg),
      itemCount: sources.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (_, index) {
        final catalog = sources[index];
        return CatalogSourceTile(
          key: ValueKey(catalog.id),
          catalog: catalog,
          onOpen: () => context.push('/library/catalogs/${Uri.encodeComponent(catalog.id)}'),
          onEdit: () => _edit(catalogs, catalog),
          onRemove: () => _remove(catalogs, catalog),
        );
      },
    );
  }

  bool get _waitingToRetry => (_browser.retrySeconds ?? 0) > 0;

  String get _retryLabel => _waitingToRetry ? 'Retry in ${_browser.retrySeconds}s' : 'Retry';

  VoidCallback? get _retryAction => _waitingToRetry ? null : _reloadFeed;

  void _reloadFeed() => setState(() => _reloadRequested = true);

  Widget _feedError() {
    final limited = _browser.retrySeconds != null;

    return _empty(
      limited ? 'Too many requests' : 'Could not open this catalog',
      detail: switch (_browser.retrySeconds) {
        null => _browser.error,
        0 => 'You can retry this page now.',
        _ => 'Please wait before retrying.',
      },
      action: _retryLabel,
      onAction: _retryAction,
      icon: limited ? Icons.schedule_outlined : Icons.cloud_off_outlined,
    );
  }

  Widget _feedView(OpdsCatalog catalog, OpdsFeed? feed, String? pageFilter) {
    Widget? status;

    if (_browser.error != null && _browser.feed == null) {
      status = _feedError();
    } else if (_browser.feed == null) {
      status = const Center(child: AppCircularProgressIndicator());
    }

    if (feed == null) {
      return status ?? const SizedBox.shrink();
    }

    final filters = _filters ?? OpdsFilters(feed);
    OpdsPageOrder effectiveOrder() => feed.sortLinks.isEmpty ? _pageOrder : OpdsPageOrder.original;
    final view = CatalogViewControls(
      context.read<OpdsCatalogs>(),
      catalog,
      feed.hasBooks ? feed : filters.base,
      _gridAvailableWidth,
    );

    void apply(OpdsFilters next, {int? page}) {
      try {
        _navigate(
          catalog,
          next.firstPage.first,
          query: widget.query,
          section: widget.section,
          page: page,
          browse: CatalogBrowseState(
            context.read<OpdsCatalogs>(),
            feed,
            effectiveOrder(),
            filters: next,
            pageFilter: pageFilter,
          ),
        );
      } on OpdsException catch (error) {
        _message(error.message);
      }
    }

    return OpdsFeedView(
      libraryBookId: (publication) => context.read<OpdsDownloads>().libraryBookId(catalog, publication),
      status: _manualRefresh && _browser.feed != null && _browser.error != null
          ? Padding(
              padding: const EdgeInsets.only(bottom: Spacing.sm),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: Spacing.sm,
                children: [
                  Text(
                    _browser.retrySeconds != null
                        ? 'Too many requests. Showing saved content.'
                        : 'Showing saved content. Could not refresh this catalog.',
                  ),
                  TextButton(onPressed: _retryAction, child: Text(_retryLabel)),
                ],
              ),
            )
          : null,
      contentOverride: status,
      scrollController: _feedScroll,
      catalog: catalog,
      feed: feed,
      credentials: _credentials,
      httpClient: _browser.httpClient,
      query: widget.query,
      filterRow: OpdsFilterRow(
        view: view,
        feed: feed,
        pending: _browser.feed == null,
        order: effectiveOrder(),
        onOrder: (order) {
          setState(() => _pageOrder = order);
          _scrollToTop();
        },
        filters: filters,
        onFilters: apply,
        onSort: (link) {
          try {
            apply(filters.sorted(link, _browser.sources));
          } on OpdsException catch (error) {
            _message(error.message);
          }
        },
      ),
      pageFilter: pageFilter ?? '',
      pageOrder: effectiveOrder(),
      isGridView: view.viewMode == LibraryViewMode.grid,
      preferredWidth: view.gridDensity.width,
      onNavigate: (uri, section) => _navigate(catalog, uri, section: section),
      page: widget.page,
      onPage: (uri, page) => apply(filters.page(_browser.sources, uri), page: page),
      onOpenPublication: (publication) => context.push(
        Uri(
          path: '/library/catalogs/${Uri.encodeComponent(catalog.id)}/book',
          queryParameters: {
            'feed': (_browser.sourceFor(publication) ?? widget.feedUri ?? catalog.uri).toString(),
            'publication': publication.id,
            'section': ?widget.section,
            'page': ?widget.page?.toString(),
            if (widget.query.isNotEmpty) 'q': widget.query,
          },
        ).toString(),
        extra: CatalogBookSelection(
          catalog: catalog,
          publication: publication,
          scope: context.read<OpdsCatalogs>().scope,
          cached: _browser.isCached,
        ),
      ),
    );
  }

  Widget _empty(
    String title, {
    String? detail,
    required String action,
    required VoidCallback? onAction,
    IconData? actionIcon,
    IconData icon = Icons.local_library_outlined,
  }) => EmptyState(
    icon: icon,
    title: title,
    subtitle: detail,
    action: EmptyStateAction(label: action, icon: actionIcon, onPressed: onAction),
  );
}
