import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/opds/opds_resource_cache.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/book/cover_thumbnail.dart';
import 'package:papyrus/widgets/book/cover_loading_placeholder.dart';
import 'package:papyrus/widgets/library/book_cover_stack.dart';
import 'package:papyrus/widgets/library/collection_book_row.dart';
import 'package:papyrus/widgets/library/collection_grid.dart';
import 'package:papyrus/widgets/library/collection_grid_card.dart';
import 'package:papyrus/widgets/library/collection_grid_card_body.dart';

class OpdsPublicationTile extends StatelessWidget {
  const OpdsPublicationTile({
    super.key,
    required this.catalog,
    required this.publication,
    required this.onOpen,
    required this.httpClient,
    this.credentials,
    this.grid,
    this.inLibrary = false,
  });

  final OpdsCatalog catalog;
  final OpdsPublication publication;
  final VoidCallback onOpen;
  final OpdsHttpClient httpClient;
  final OpdsCredentials? credentials;
  final CollectionGridCardMetrics? grid;
  final bool inLibrary;

  Widget _cover({double width = double.infinity, double height = double.infinity}) => OpdsCover(
    catalog: catalog,
    uri: publication.thumbnail?.uri,
    credentials: credentials,
    httpClient: httpClient,
    width: width,
    height: height,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final formats = publication.formats;
    final available = [
      ...formats,
      if (formats.isEmpty && publication.acquisitions.any((link) => link.isSample)) 'Sample',
    ].join(', ');
    final author = publication.authors.join(', ');

    if (grid case final metrics?) {
      final badge = metrics.compact && formats.length > 1 ? '${formats.first} +${formats.length - 1}' : available;
      return CollectionGridCard(
        child: InkWell(
          onTap: onOpen,
          child: Builder(
            builder: (context) => CollectionGridCardBody(
              preview: BookCoverStack(
                cover: _cover(),
                formatLabel: badge.isEmpty ? null : badge,
              ),
              title: publication.title,
              titleFocused: Focus.of(context).hasFocus,
              subtitle: author,
              compact: metrics.compact,
              metadataHeight: metrics.metadataHeight,
            ),
          ),
        ),
      );
    }

    final caption = switch ((inLibrary, available)) {
      (false, _) => available,
      (true, '') => 'In library',
      _ => 'In library ($available)',
    };

    return CollectionBookRow(
      title: publication.title,
      author: author,
      cover: _cover(width: ComponentSizes.bookCoverWidthList, height: ComponentSizes.bookCoverHeightList),
      onTap: onOpen,
      details: [
        if (caption.isNotEmpty) ...[
          const SizedBox(height: Spacing.xs),
          Text(
            caption,
            style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ],
    );
  }
}

class OpdsCover extends StatefulWidget {
  const OpdsCover({
    super.key,
    required this.catalog,
    required this.uri,
    required this.httpClient,
    this.credentials,
    this.thumbnail = true,
    this.width = 40,
    this.height = 56,
  });

  final OpdsCatalog catalog;
  final Uri? uri;
  final OpdsHttpClient httpClient;
  final OpdsCredentials? credentials;
  final bool thumbnail;
  final double width;
  final double height;

  @override
  State<OpdsCover> createState() => _OpdsCoverState();
}

class _OpdsCoverState extends State<OpdsCover> {
  OpdsCancellation _token = OpdsCancellation();
  Uint8List? _bytes;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant OpdsCover oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.uri != widget.uri ||
        oldWidget.catalog != widget.catalog ||
        oldWidget.credentials != widget.credentials) {
      _load();
    }
  }

  Future<void> _load() async {
    _token.cancel();
    final token = _token = OpdsCancellation();
    _bytes = null;
    _loading = widget.uri != null && ['http', 'https'].contains(widget.uri!.scheme);

    if (!_loading) {
      return;
    }

    final cache = widget.httpClient.cache;
    OpdsCacheToken? cacheToken;

    try {
      cacheToken = cache?.capture(widget.catalog, widget.uri!);
      final cached = cacheToken == null ? null : cache?.read(cacheToken);

      if (cached != null && cached.response.headers['content-type']?.startsWith('image/') == true) {
        _bytes = cached.response.bytes;
        _loading = false;

        if (DateTime.now().difference(cached.fetchedAt) < const Duration(days: 1)) {
          return;
        }
      }

      final response = await widget.httpClient.get(
        widget.catalog,
        widget.uri!,
        credentials: widget.credentials,
        cancellation: token,
      );

      if (!mounted || token.isCancelled || (cacheToken != null && !cache!.isCurrent(cacheToken))) {
        return;
      }

      setState(() => _bytes = response.bytes);

      if (cacheToken != null && response.headers['content-type']?.startsWith('image/') == true) {
        await cache!.write(cacheToken, response);
      }
    } on OpdsAuthorizationException {
      if (mounted && !token.isCancelled) {
        setState(() => _bytes = null);
      }

      if (cacheToken != null) {
        await cache!.remove(cacheToken);
      }
    } catch (_) {
      // Catalog artwork is optional; keep the themed cover placeholder.
    } finally {
      if (mounted && !token.isCancelled && _loading) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  void dispose() {
    _token.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.menu_book,
          size: widget.width <= 60 ? IconSizes.medium : IconSizes.display,
          color: colors.onSurfaceVariant.withValues(alpha: 0.5),
        ),
      ),
    );

    Widget image({int? cacheWidth}) => Image.memory(
      _bytes!,
      cacheWidth: cacheWidth,
      fit: BoxFit.cover,
      frameBuilder: CoverLoadingPlaceholder.untilFirstFrame,
      errorBuilder: (_, _, _) => placeholder,
    );

    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: switch (_loading) {
        true => const CoverLoadingPlaceholder(),
        false when _bytes == null => placeholder,
        false when widget.thumbnail => CoverThumbnail(builder: (_, size) => image(cacheWidth: size.width)),
        false => image(),
      },
    );
  }
}
