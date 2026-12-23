import 'package:papyrus/config/page_history.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/opds/opds_browser.dart';
import 'package:papyrus/opds/opds_gutenberg.dart';
import 'package:papyrus/opds/opds_catalogs.dart';
import 'package:papyrus/opds/opds_downloads.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/opds/opds_parser.dart';
import 'package:papyrus/opds/opds_resource_cache.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/library/library_page_header.dart';
import 'package:papyrus/widgets/opds/opds_download_panel.dart';
import 'package:papyrus/widgets/opds/opds_download_actions.dart';
import 'package:papyrus/widgets/shared/app_page_bar.dart';
import 'package:papyrus/widgets/opds/opds_publication_details.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:provider/provider.dart';

/// An optional in-memory preview, never a substitute for a reloadable URL.
class CatalogBookSelection {
  const CatalogBookSelection({
    required this.catalog,
    required this.publication,
    required this.scope,
    this.cached = false,
  });

  final OpdsCatalog catalog;
  final OpdsPublication publication;
  final String? scope;
  final bool cached;
}

GoRoute catalogBookRoute() => GoRoute(
  path: 'book',
  name: 'CATALOG_BOOK',
  pageBuilder: (_, state) => NoTransitionPage(
    key: state.pageKey,
    child: CatalogBookPage(
      catalogId: state.pathParameters['catalogId']!,
      source: Uri.tryParse(state.uri.queryParameters['feed'] ?? ''),
      publicationId: state.uri.queryParameters['publication'] ?? '',
      section: state.uri.queryParameters['section'],
      page: state.uri.queryParameters['page'],
      query: state.uri.queryParameters['q'] ?? '',
      initial: state.extra is CatalogBookSelection ? state.extra as CatalogBookSelection : null,
    ),
  ),
);

class CatalogBookPage extends StatefulWidget {
  const CatalogBookPage({
    super.key,
    required this.catalogId,
    required this.source,
    required this.publicationId,
    this.query = '',
    this.section,
    this.page,
    this.initial,
  });

  final String catalogId;
  final Uri? source;
  final String publicationId;
  final String query;
  final String? section;
  final String? page;
  final CatalogBookSelection? initial;

  @override
  State<CatalogBookPage> createState() => _CatalogBookPageState();
}

class _CatalogBookPageState extends State<CatalogBookPage> {
  late final _browser = _createBrowser();
  OpdsCacheToken? _previewCacheToken;
  String? _loadKey;
  OpdsPublication? _publication;
  OpdsCredentials? _credentials;
  String? _error;
  bool _loading = true;

  OpdsBrowser _createBrowser() {
    final browser = OpdsBrowser(httpClient: context.read<OpdsHttpClient>());
    browser.httpClient.cache?.addListener(_cacheChanged);
    return browser;
  }

  void _cacheChanged() {
    final token = _previewCacheToken;

    if (!mounted || token == null || _browser.httpClient.cache!.isCurrent(token)) {
      return;
    }

    _previewCacheToken = null;

    setState(() {
      _publication = null;
      _loading = false;
      _error = 'Catalog data changed. Refresh to load it again.';
    });
  }

  void _scheduleLoad(OpdsCatalogs catalogs, OpdsCatalog? catalog) {
    final key = '${catalogs.scope}/${catalogs.revision}/${widget.catalogId}/${widget.source}/${widget.publicationId}';

    if (key == _loadKey) {
      return;
    }

    _loadKey = key;
    _browser.clear();
    _previewCacheToken = null;
    _credentials = null;
    _publication = null;
    _error = null;
    _loading = catalog != null;

    if (catalog == null) {
      return;
    }

    _previewCacheToken = _browser.httpClient.cache?.capture(catalog, catalog.uri);
    final initial = widget.initial;
    OpdsPublication? publication;

    if (initial != null &&
        initial.scope == catalogs.scope &&
        identical(initial.catalog, catalog) &&
        initial.publication.id == widget.publicationId) {
      publication = initial.publication;
    }

    final resolveSource = publication == null || initial?.cached == true;

    if (resolveSource) {
      publication = _readCachedPublication(catalog) ?? publication;
    }

    // A complete cached book can stay visible while the catalog refreshes.
    // Keep partial feed entries local until their details have resolved.
    if (publication?.unresolvedDetail == null) {
      _publication = publication;
    }

    bool isCurrent() => mounted && key == _loadKey && _loading;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!isCurrent()) {
        return;
      }

      try {
        final credentials = await catalogs.credentials(catalog.id);

        if (!isCurrent()) {
          return;
        }

        _credentials = credentials;

        if (resolveSource) {
          final source = widget.source;

          if (source == null || !source.hasScheme || widget.publicationId.isEmpty) {
            throw const OpdsException('This book link is incomplete. Return to the catalog and select the book again.');
          }

          await _browser.load(catalog, source, credentials: credentials);

          if (!isCurrent()) {
            return;
          }

          if (_browser.authorizationFailed || _browser.cacheInvalidated) {
            publication = null;
          }

          final feed = _browser.feed;

          if (feed == null) {
            throw OpdsException(_browser.error ?? 'Could not load this book.');
          }

          if (_browser.error != null) {
            _error = 'Showing saved content. ${_browser.error}';
          }

          publication = [
            ...feed.publications,
            for (final group in feed.groups) ...group.publications,
          ].where((book) => book.id == widget.publicationId).firstOrNull;

          if (publication == null) {
            throw const OpdsException('This book is no longer available in this catalog feed.');
          }
        }

        final detail = publication!.unresolvedDetail;

        if (detail != null && detail.uri != widget.source) {
          await _browser.load(catalog, detail.uri, credentials: credentials);

          if (!isCurrent()) {
            return;
          }

          if (_browser.authorizationFailed || _browser.cacheInvalidated) {
            publication = null;
            throw OpdsException(_browser.error!);
          }

          final books = _browser.feed?.publications ?? <OpdsPublication>[];
          final resolved = _resolveDetails(publication!, books);

          if (resolved != null) {
            publication = resolved;

            if (_browser.error != null) {
              _error = 'Showing saved content. ${_browser.error}';
            }
          } else if (_browser.error != null) {
            _error = _browser.error;
          }
        }
      } catch (error) {
        if (!isCurrent()) {
          return;
        }

        _error = opdsErrorMessage(error);
      } finally {
        if (isCurrent()) {
          setState(() {
            _publication = publication;
            _loading = false;
          });
        }
      }
    });
  }

  OpdsPublication? _readCachedPublication(OpdsCatalog catalog) {
    final source = widget.source;

    if (source == null) {
      return null;
    }

    final feed = _readCachedFeed(catalog, source);

    if (feed == null) {
      return null;
    }

    final publication = [
      ...feed.publications,
      for (final group in feed.groups) ...group.publications,
    ].where((book) => book.id == widget.publicationId).firstOrNull;

    final detail = publication?.unresolvedDetail;

    if (detail == null || detail.uri == source) {
      return publication;
    }

    final books = _readCachedFeed(catalog, detail.uri)?.publications ?? <OpdsPublication>[];
    return _resolveDetails(publication!, books) ?? publication;
  }

  OpdsPublication? _resolveDetails(OpdsPublication preview, List<OpdsPublication> books) {
    if (preview.editionFeed != null) {
      return Gutenberg.resolve(preview, books);
    }

    final standalone = preview.detailLink?.isPublicationDocument == true;

    final detail =
        books.where((book) => book.id == preview.id).firstOrNull ??
        (standalone && books.length == 1 ? books.single : null);
    return detail?.withPreview(preview);
  }

  OpdsFeed? _readCachedFeed(OpdsCatalog catalog, Uri source) {
    final cache = _browser.httpClient.cache;

    if (cache == null) {
      return null;
    }

    try {
      final token = cache.capture(catalog, source);
      final response = token == null ? null : cache.read(token)?.response;

      if (response == null) {
        return null;
      }

      return OpdsParser.parse(response.text, response.uri, contentType: response.headers['content-type']);
    } catch (_) {
      return null;
    }
  }

  void _back() {
    if (context.canPop()) {
      popAppPage(context);
    } else {
      _navigate(widget.source, replace: true);
    }
  }

  void _navigate(Uri? uri, {bool replace = false}) {
    final location = Uri(
      path: '/library/catalogs/${Uri.encodeComponent(widget.catalogId)}',
      queryParameters: {
        if (uri != null) 'feed': uri.toString(),
        if (replace) 'section': ?widget.section,
        if (replace) 'page': ?widget.page,
        if (widget.query.isNotEmpty) 'q': widget.query,
      },
    ).toString();

    if (replace) {
      context.go(location);
    } else {
      context.push(location);
    }
  }

  Future<void> _download(OpdsCatalog catalog, OpdsPublication publication, OpdsLink link) async {
    if (!mounted) {
      return;
    }

    final catalogs = context.read<OpdsCatalogs>();
    final downloads = context.read<OpdsDownloads>();
    final scope = catalogs.scope;
    final revision = catalogs.revision;

    if (!identical(catalogs.find(catalog.id), catalog)) {
      _message('The catalog or account changed. Close these details and reopen the book.');
      return;
    }

    try {
      final credentials = await catalogs.credentials(catalog.id);

      if (!mounted || scope != catalogs.scope || revision != catalogs.revision) {
        return;
      }

      await downloads.start(catalog, publication, link, credentials: credentials);
    } catch (error) {
      if (mounted) {
        _message(opdsErrorMessage(error));
      }
    }
  }

  void _message(String message) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

  void _retry() {
    final catalogs = context.read<OpdsCatalogs>();

    if (catalogs.error != null) {
      catalogs.reload();
    }

    setState(() => _loadKey = null);
  }

  @override
  void dispose() {
    _browser.httpClient.cache?.removeListener(_cacheChanged);
    _browser.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final catalogs = context.watch<OpdsCatalogs>();
    final catalog = catalogs.find(widget.catalogId);
    final downloads = context.read<OpdsDownloads>();
    _scheduleLoad(catalogs, catalog);
    final publication = _publication;

    return SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall)
              AppPageToolbar(
                key: const Key('catalog-book-mobile-header'),
                leading: IconButton(tooltip: 'Back to catalog', onPressed: _back, icon: const BackButtonIcon()),
                content: Text(
                  catalog?.name ?? 'Book details',
                  style: LibraryCollectionHeader.titleStyle(context),
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  OpdsDownloadsButton(
                    compact: true,
                    downloads: downloads,
                    onRetry: (job) => unawaited(retryOpdsDownload(context, job)),
                  ),
                ],
              )
            else ...[
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: ComponentSizes.appBarHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Spacing.md, vertical: Spacing.sm),
                  child: Row(
                    children: [
                      IconButton(tooltip: 'Back to catalog', onPressed: _back, icon: const Icon(Icons.arrow_back)),
                      const SizedBox(width: Spacing.sm),
                      Expanded(
                        child: Text(
                          catalog?.name ?? 'Book details',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: LibraryCollectionHeader.titleStyle(context),
                        ),
                      ),
                      OpdsDownloadsButton(
                        compact: MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall,
                        downloads: downloads,
                        onRetry: (job) => unawaited(retryOpdsDownload(context, job)),
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(key: Key('catalog-book-header-divider'), height: 1),
            ],
            Expanded(
              child: Padding(
                padding: publication != null && constraints.maxWidth < Breakpoints.desktopSmall
                    ? EdgeInsets.zero
                    : EdgeInsets.all(constraints.maxWidth < Breakpoints.tablet ? Spacing.md : Spacing.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_error != null && publication != null)
                      Padding(
                        padding: constraints.maxWidth < Breakpoints.desktopSmall
                            ? const EdgeInsets.all(Spacing.md)
                            : const EdgeInsets.only(bottom: Spacing.md),
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: Spacing.sm,
                          children: [
                            Text(_error!),
                            TextButton(onPressed: _retry, child: const Text('Retry')),
                          ],
                        ),
                      ),
                    Expanded(
                      child: switch (catalog) {
                        null => _unavailable(catalogs.error ?? 'This catalog is not saved for the active account.'),
                        _ when _loading && publication == null => const Center(
                          child: AppCircularProgressIndicator(semanticsLabel: 'Loading book details'),
                        ),
                        _ when publication == null => _unavailable(_error ?? 'This book is unavailable.'),
                        final catalog => OpdsPublicationDetails(
                          key: ValueKey('${catalogs.scope}/${catalogs.revision}/${publication.id}'),
                          catalog: catalog,
                          publication: publication,
                          httpClient: _browser.httpClient,
                          credentials: _credentials,
                          downloads: downloads,
                          onNavigate: _navigate,
                          onDownload: (link) => unawaited(_download(catalog, publication, link)),
                        ),
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _unavailable(String message) => Center(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.menu_book_outlined, size: 48),
          const SizedBox(height: Spacing.md),
          Text('Book unavailable', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: Spacing.sm),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: Spacing.md),
          Wrap(
            spacing: Spacing.sm,
            children: [
              TextButton(onPressed: _retry, child: const Text('Retry')),
              FilledButton(onPressed: _back, child: const Text('Back to catalog')),
            ],
          ),
        ],
      ),
    ),
  );
}
