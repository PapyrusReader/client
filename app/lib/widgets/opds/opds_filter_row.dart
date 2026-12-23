import 'package:flutter/material.dart';
import 'package:papyrus/opds/opds_feed_controls.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/opds/opds_filters.dart';
import 'package:papyrus/providers/collection_grid_density.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/widgets/library/collection_view_sheet.dart';
import 'package:papyrus/widgets/library/collection_multi_choice_chip.dart';
import 'package:papyrus/widgets/library/collection_choice_chip.dart';
import 'package:papyrus/widgets/library/collection_filter_row.dart';

class OpdsFilterRow extends StatelessWidget {
  const OpdsFilterRow({
    super.key,
    required this.feed,
    required this.pending,
    required this.view,
    required this.order,
    required this.onOrder,
    required this.filters,
    required this.onFilters,
    required this.onSort,
  });

  final OpdsFeed feed;
  final bool pending;
  final CollectionViewControls view;
  final OpdsPageOrder order;
  final ValueChanged<OpdsPageOrder> onOrder;
  final OpdsFilters filters;
  final ValueChanged<OpdsFilters> onFilters;
  final ValueChanged<OpdsLink> onSort;

  bool get _showView => feed.hasBooks || filters.base.hasBooks;
  bool get _listView => _showView && view.viewMode == LibraryViewMode.list;
  bool get _canClear =>
      _listView || order != OpdsPageOrder.original || filters.selected.isNotEmpty || filters.hasCustomSort;

  void _clear() {
    if (_listView) {
      view.setViewMode(LibraryViewMode.grid);
    }

    if (order != OpdsPageOrder.original) {
      onOrder(OpdsPageOrder.original);
    }

    if (filters.selected.isNotEmpty || filters.hasCustomSort) {
      onFilters(filters.clear());
    }
  }

  @override
  Widget build(BuildContext context) {
    final sorts = feed.sortLinks;
    final groups = filters.groupsFor(feed);
    final canSort =
        sorts.isNotEmpty ||
        _showView ||
        feed.navigation.isNotEmpty ||
        feed.groups.isNotEmpty ||
        filters.base.navigation.isNotEmpty;

    if (!canSort && groups.isEmpty) {
      return const SizedBox.shrink();
    }

    return CollectionFilterRow(
      horizontalPadding: 0,
      gridAvailableWidth: view.gridAvailableWidth,
      onClear: _canClear ? _clear : null,
      chips: [
        if (_showView) (id: 'view-mode', child: buildCollectionViewChip(context, view)),
        for (final group in groups.where((group) => filters.selected.containsKey(group.title)))
          (id: 'facet-${group.title}', child: _filter(context, group)),
        if (canSort) (id: 'sort', child: _availableWhenLoaded(_sort(sorts))),
        for (final group in groups.where((group) => !filters.selected.containsKey(group.title)))
          (id: 'facet-${group.title}', child: _availableWhenLoaded(_filter(context, group))),
      ],
    );
  }

  Widget _availableWhenLoaded(Widget chip) => ExcludeFocus(
    excluding: pending,
    child: IgnorePointer(
      ignoring: pending,
      child: Opacity(opacity: pending ? 0.5 : 1, child: chip),
    ),
  );

  Widget _filter(BuildContext context, OpdsGroup group) {
    final icon = _icon(group.title);
    final labels = {for (final link in group.links) opdsFacetLabel(group.title, link)};
    final selected =
        filters.selected[group.title]?.values ??
        {
          for (final link in group.links.where(feed.isCurrentFacet)) opdsFacetLabel(group.title, link),
        };

    return CollectionMultiChoiceChip<String>(
      category: group.title,
      title: group.title,
      icon: icon,
      options: [for (final label in labels) CollectionChoice(value: label, label: label, icon: icon)],
      selectedValues: selected,
      label: selected.length > 1 ? '${group.title} (${selected.length})' : null,
      maxLabelWidth: (MediaQuery.sizeOf(context).width * .35).clamp(0, 180).toDouble(),
      searchable: labels.length > 6,
      onSelected: (values) => onFilters(filters.change(group, values)),
    );
  }

  Widget _sort(List<OpdsLink> links) {
    if (links.isNotEmpty) {
      return CollectionChoiceChip<OpdsLink>.sort(
        title: 'Sort catalog',
        options: [for (final link in links) CollectionChoice(value: link, label: opdsSortLabel(link))],
        selectedValue: links
            .where((link) => filters.sort == null ? feed.isCurrentFacet(link) : opdsSortLabel(link) == filters.sort)
            .firstOrNull,
        isSelected: filters.hasCustomSort,
        onSelected: onSort,
      );
    }

    return CollectionChoiceChip<OpdsPageOrder>.sort(
      title: 'Sort this page',
      options: [
        const CollectionChoice(value: OpdsPageOrder.original, label: 'Default'),
        const CollectionChoice(value: OpdsPageOrder.title, label: 'By title'),
        if (_showView) const CollectionChoice(value: OpdsPageOrder.author, label: 'By author'),
      ],
      selectedValue: order,
      isSelected: order != OpdsPageOrder.original,
      onSelected: onOrder,
    );
  }

  IconData _icon(String title) => switch (title.trim().toLowerCase()) {
    'author' => Icons.person_outline_rounded,
    'language' => Icons.language_rounded,
    'format' => Icons.description_outlined,
    'keyword' || 'subject' || 'topic' => Icons.label_outline_rounded,
    'license' || 'licence' => Icons.copyright_rounded,
    'collection' => Icons.collections_bookmark_outlined,
    _ => Icons.filter_alt_outlined,
  };
}
