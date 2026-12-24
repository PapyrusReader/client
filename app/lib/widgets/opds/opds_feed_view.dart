import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/collection_scroll_view.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_feed_controls.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/opds/opds_navigation_tile.dart';
import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/widgets/library/collection_grid.dart';
import 'package:papyrus/widgets/library/collection_book_row.dart';
import 'package:papyrus/widgets/opds/opds_publication_tile.dart';
import 'package:papyrus/widgets/shared/pagination_controls.dart';

class OpdsFeedView extends StatelessWidget {
  const OpdsFeedView({
    super.key,
    required this.catalog,
    required this.feed,
    required this.httpClient,
    required this.onNavigate,
    required this.onOpenPublication,
    required this.isGridView,
    this.preferredWidth = CollectionGridSize.defaultWidth,
    required this.onPage,
    this.credentials,
    this.query = '',
    this.pageFilter = '',
    this.pageOrder = OpdsPageOrder.original,
    this.filterRow,
    this.page,
    this.scrollController,
    this.contentOverride,
    this.libraryBookId,
    this.status,
  });

  final OpdsCatalog catalog;
  final String? Function(OpdsPublication)? libraryBookId;
  final OpdsFeed feed;
  final OpdsHttpClient httpClient;
  final OpdsCredentials? credentials;
  final void Function(Uri uri, String? section) onNavigate;
  final int? page;
  final void Function(Uri uri, int? page) onPage;
  final ValueChanged<OpdsPublication> onOpenPublication;
  final bool isGridView;
  final double preferredWidth;
  final String query;
  final String pageFilter;
  final OpdsPageOrder pageOrder;
  final Widget? filterRow;
  final CollectionScrollController? scrollController;
  final Widget? contentOverride;
  final Widget? status;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final entries = OpdsPageEntries(feed, pageFilter, pageOrder);
    final rowExtent = isGridView ? null : CollectionBookRow.extent(context);
    final pagination = _pagination();
    final placeholder = contentOverride ?? (entries.isEmpty ? _emptyState(pagination) : null);

    return LayoutBuilder(
      builder: (context, constraints) {
        final grid = placeholder == null && isGridView
            ? CollectionGrid.geometry(
                context,
                constraints.maxWidth,
                preferredWidth: preferredWidth,
              )
            : null;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?filterRow,
            if (filterRow != null && isGridView) const SizedBox(height: Spacing.sm),
            ?status,
            Expanded(
              child:
                  placeholder ??
                  CollectionScrollView(
                    controller: scrollController,
                    child: CustomScrollView(
                      controller: scrollController,
                      // Use the same prefetch distance as the other collection grids.
                      // ignore: deprecated_member_use
                      cacheExtent: grid == null ? null : CollectionGrid.cacheExtent,
                      key: PageStorageKey('${catalog.id}/${feed.uri}'),
                      slivers: [
                        ..._entries(entries.navigation, entries.publications, grid, rowExtent),
                        for (final group in entries.groups) ...[
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.only(top: Spacing.lg, bottom: Spacing.md),
                              child: Row(
                                children: [
                                  Expanded(child: Text(group.title, style: text.titleMedium)),
                                  for (final link
                                      in group.links
                                          .where((link) => link.hasRel('self') || link.hasRel('collection'))
                                          .take(1))
                                    TextButton(
                                      onPressed: () => onNavigate(link.uri, group.title),
                                      child: const Text('View all'),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          ..._entries(group.navigation, group.publications, grid, rowExtent),
                        ],
                        if (pagination != null)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.only(top: Spacing.md),
                              child: pagination,
                            ),
                          ),
                        const SliverToBoxAdapter(child: SizedBox(height: Spacing.md)),
                      ],
                    ),
                  ),
            ),
          ],
        );
      },
    );
  }

  Widget _emptyState(Widget? pagination) {
    final local = pageFilter.trim();
    final term = local.isEmpty ? query.trim() : local;
    // A zero total rules out other matches. A missing total tells us nothing
    // about the linked pages, even when the current one is empty.
    final controls = feed.totalItems == 0 ? null : pagination;
    final sectionsOnly = local.isNotEmpty && !feed.hasBooks && (feed.navigation.isNotEmpty || feed.groups.isNotEmpty);
    final scope = local.isEmpty && controls == null ? 'in this catalog' : 'on this page';
    final noun = sectionsOnly ? 'sections' : 'books';

    return EmptyState(
      icon: Icons.search_off,
      title: 'No $noun found',
      subtitle: term.isEmpty ? 'This page has no books or sections.' : 'No $noun $scope match “$term”.',
      action: controls,
    );
  }

  Widget? _pagination() {
    final previous = feed.previousLink;
    final next = feed.nextLink;

    if (previous == null && next == null) {
      return null;
    }

    // Cursor links can be opaque. Only carry a position from a known page.
    final position = feed.currentPage ?? page;
    final current = position != null && position > 0 ? position : (previous == null ? 1 : null);
    final count = feed.pageCount;
    final consistent = count != null && current != null && (next == null ? current == count : current < count);

    return PaginationControls(
      page: current,
      pageCount: consistent ? count : null,
      onPrevious: previous == null
          ? null
          : () => onPage(previous.uri, current != null && current > 1 ? current - 1 : null),
      onNext: next == null ? null : () => onPage(next.uri, current == null ? null : current + 1),
    );
  }

  List<Widget> _entries(
    List<OpdsLink> navigation,
    List<OpdsPublication> publications,
    CollectionGridGeometry? grid,
    double? rowExtent,
  ) => [
    if (navigation.isNotEmpty)
      SliverPadding(
        padding: EdgeInsets.only(bottom: publications.isNotEmpty ? Spacing.md : 0),
        sliver: SliverList.separated(
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemCount: navigation.length,
          itemBuilder: (_, index) {
            final link = navigation[index];

            return OpdsNavigationTile(
              title: link.title ?? 'Browse section',
              description: link.description,
              onTap: () => onNavigate(link.uri, link.title),
              leading: link.imageUri != null && ['http', 'https'].contains(link.imageUri!.scheme)
                  ? OpdsCover(
                      catalog: catalog,
                      uri: link.imageUri,
                      httpClient: httpClient,
                      credentials: credentials,
                      width: 36,
                      height: 52,
                    )
                  : null,
            );
          },
        ),
      ),
    if (publications.isNotEmpty)
      if (grid != null)
        SliverGrid.builder(
          gridDelegate: grid.delegate,
          itemCount: publications.length,
          itemBuilder: (_, index) => _publication(publications[index], grid.metrics),
        )
      else
        SliverFixedExtentList.builder(
          itemExtent: rowExtent!,
          itemCount: publications.length,
          itemBuilder: (_, index) => _publication(publications[index]),
        ),
  ];

  Widget _publication(OpdsPublication publication, [CollectionGridCardMetrics? grid]) => OpdsPublicationTile(
    inLibrary: grid == null && libraryBookId?.call(publication) != null,
    key: ValueKey(publication.id),
    catalog: catalog,
    publication: publication,
    credentials: credentials,
    httpClient: httpClient,
    grid: grid,
    onOpen: () => onOpenPublication(publication),
  );
}
