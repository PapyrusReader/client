import 'package:flutter/material.dart';
import 'package:papyrus/providers/shelves_provider.dart';
import 'package:papyrus/widgets/library/collection_choice_chip.dart';
import 'package:papyrus/widgets/library/collection_filter_row.dart';
import 'package:papyrus/widgets/library/collection_view_sheet.dart';
import 'package:papyrus/widgets/library/saved_library_views.dart';
import 'package:provider/provider.dart';

typedef _ShelfSortSelection = ({ShelfSortOption option, bool ascending});

class ShelvesFilterChips extends StatelessWidget {
  final double? horizontalPadding;

  const ShelvesFilterChips({super.key, this.horizontalPadding});

  static const List<CollectionChoice<ShelfContentsFilter>> _contentsOptions = [
    CollectionChoice(value: ShelfContentsFilter.all, label: 'Any'),
    CollectionChoice(value: ShelfContentsFilter.withBooks, label: 'With books', icon: Icons.auto_stories_outlined),
    CollectionChoice(value: ShelfContentsFilter.empty, label: 'Empty', icon: Icons.inventory_2_outlined),
  ];

  static const List<CollectionChoice<ShelfTypeFilter>> _typeOptions = [
    CollectionChoice(value: ShelfTypeFilter.all, label: 'Any'),
    CollectionChoice(value: ShelfTypeFilter.regular, label: 'Regular', icon: Icons.shelves),
    CollectionChoice(value: ShelfTypeFilter.smart, label: 'Smart', icon: Icons.auto_awesome_outlined),
  ];

  static const List<CollectionChoice<_ShelfSortSelection>> _sortOptions = [
    CollectionChoice(value: (option: ShelfSortOption.name, ascending: true), label: 'Name (A-Z)'),
    CollectionChoice(value: (option: ShelfSortOption.name, ascending: false), label: 'Name (Z-A)'),
    CollectionChoice(value: (option: ShelfSortOption.bookCount, ascending: true), label: 'Book count (Ascending)'),
    CollectionChoice(value: (option: ShelfSortOption.bookCount, ascending: false), label: 'Book count (Descending)'),
    CollectionChoice(value: (option: ShelfSortOption.dateCreated, ascending: false), label: 'Date created (newest)'),
    CollectionChoice(value: (option: ShelfSortOption.dateCreated, ascending: true), label: 'Date created (oldest)'),
    CollectionChoice(value: (option: ShelfSortOption.dateModified, ascending: false), label: 'Date modified (newest)'),
    CollectionChoice(value: (option: ShelfSortOption.dateModified, ascending: true), label: 'Date modified (oldest)'),
  ];

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<ShelvesProvider>();
    final hasContentsFilter = provider.contentsFilter != ShelfContentsFilter.all;
    final hasTypeFilter = provider.typeFilter != ShelfTypeFilter.all;
    final hasCustomSort = provider.shelfSortOption != ShelfSortOption.name || !provider.shelfSortAscending;

    final chips = [
      (
        id: 'contents',
        child: CollectionChoiceChip<ShelfContentsFilter>(
          title: 'Shelf contents',
          label: hasContentsFilter ? null : 'Contents',
          icon: Icons.auto_stories_outlined,
          isSelected: hasContentsFilter,
          tooltip: 'Filter by shelf contents',
          options: _contentsOptions,
          selectedValue: provider.contentsFilter,
          onSelected: provider.setContentsFilter,
        ),
      ),
      (
        id: 'sort',
        child: CollectionChoiceChip<_ShelfSortSelection>.sort(
          title: 'Sort shelves',
          semanticLabel: 'Shelf sorting',
          isSelected: hasCustomSort,
          options: _sortOptions,
          selectedValue: (option: provider.shelfSortOption, ascending: provider.shelfSortAscending),
          onSelected: (selection) => provider.setShelfSortOption(selection.option, ascending: selection.ascending),
        ),
      ),
      (
        id: 'type',
        child: CollectionChoiceChip<ShelfTypeFilter>(
          title: 'Shelf type',
          label: hasTypeFilter ? null : 'Type',
          icon: Icons.shelves,
          isSelected: hasTypeFilter,
          tooltip: 'Filter by shelf type',
          options: _typeOptions,
          selectedValue: provider.typeFilter,
          onSelected: provider.setTypeFilter,
        ),
      ),
    ];

    return CollectionFilterRow(
      chips: [
        if (provider.viewScope != null) (id: 'saved-views', child: buildSavedViewsChip(context, provider)),
        (id: 'view', child: buildCollectionViewChip(context, provider)),
        ...chips.where((chip) => chip.child.isSelected),
        ...chips.where((chip) => !chip.child.isSelected),
      ],
      gridAvailableWidth: provider.gridAvailableWidth,
      horizontalPadding: horizontalPadding,
      onClear: provider.hasActiveShelfControls ? provider.clearShelfControls : null,
    );
  }
}
