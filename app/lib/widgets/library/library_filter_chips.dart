import 'package:papyrus/widgets/library/saved_library_views.dart';
import 'package:flutter/material.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/library_filter_options.dart';
import 'package:papyrus/models/library_filters.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/providers/enums/library_sort_option.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:papyrus/utils/book_language.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/widgets/library/collection_choice_chip.dart';
import 'package:papyrus/widgets/library/collection_multi_choice_chip.dart';
import 'package:papyrus/widgets/library/collection_filter_row.dart';
import 'package:papyrus/widgets/library/collection_view_sheet.dart';

class _ChipEntry {
  final String id;
  final bool isActive;
  final int defaultOrder;
  final Widget child;

  const _ChipEntry({required this.id, required this.isActive, required this.defaultOrder, required this.child});
}

class LibraryFilterChips extends StatelessWidget {
  final double? horizontalPadding;
  final LibraryFilterOptions? filterOptions;
  final bool showDownloading;
  final bool isDownloadingSelected;
  final VoidCallback? onDownloadingTapped;
  final VoidCallback? onLibraryFilterTapped;

  const LibraryFilterChips({
    super.key,
    this.horizontalPadding,
    this.filterOptions,
    this.showDownloading = false,
    this.isDownloadingSelected = false,
    this.onDownloadingTapped,
    this.onLibraryFilterTapped,
  });

  static final List<CollectionChoice<LibrarySortOption>> _sortOptions = [
    for (final option in LibrarySortOption.values)
      CollectionChoice<LibrarySortOption>(value: option, label: option.label),
  ];

  static final List<CollectionChoice<FavoriteFilter>> _favoriteOptions = [
    const CollectionChoice(value: FavoriteFilter.any, label: 'Any'),
    const CollectionChoice(value: FavoriteFilter.favorites, label: 'Favorites', icon: Icons.favorite_outline),
    const CollectionChoice(
      value: FavoriteFilter.notFavorites,
      label: 'Not favorites',
      icon: Icons.heart_broken_outlined,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<LibraryProvider>();
    final dataStore = context.watch<DataStore>();
    final filterOptions = this.filterOptions ?? LibraryFilterOptions.fromDataStore(dataStore);

    final statusOptions = [
      for (final option in filterOptions.readingStatuses)
        CollectionChoice<LibraryReadingStatus>(value: option.value, label: option.label, icon: option.value.icon),
    ];

    final effectiveStatusOptions = _withSelectedSelectionOptions(
      statusOptions,
      provider.selectedStatuses,
      (status) => status.label,
    );

    final authorOptions = _withIcon(
      _withSelectedFilterOptions(
        filterOptions.authors,
        provider.selectedAuthors,
        (value) => _authorLabel(dataStore.books, value),
      ),
      Icons.person_outline_rounded,
    );

    final languageOptions = _withIcon(
      _withSelectedFilterOptions(
        filterOptions.languages,
        provider.selectedLanguages,
        (value) => _languageLabel(dataStore.books, value),
      ),
      Icons.language_rounded,
    );

    final formatOptions = _withIcon(
      _withSelectedFilterOptions(
        filterOptions.formats,
        provider.selectedFormats,
        (value) => _formatLabel(dataStore.books, value),
      ),
      Icons.description_outlined,
    );

    final topicOptions = _withIcon(
      _withSelectedFilterOptions(
        filterOptions.topics,
        provider.selectedTopicIds,
        (value) => _topicLabel(dataStore, value),
      ),
      Icons.label_outline_rounded,
    );

    final shelfOptions = _withIcon(
      _withSelectedFilterOptions(
        filterOptions.shelves,
        provider.selectedShelfIds,
        (value) => _shelfLabel(dataStore, value),
      ),
      Icons.folder_outlined,
    );

    final hasCustomSort = provider.sortOption != LibraryProvider.defaultSortOption;
    final selectedFavorite = _favoriteOptions.firstWhere((option) => option.value == provider.favoriteFilter);

    final chips = <_ChipEntry>[
      _ChipEntry(
        id: 'status',
        defaultOrder: 0,
        isActive: provider.selectedStatuses.isNotEmpty,
        child: CollectionMultiChoiceChip<LibraryReadingStatus>(
          category: 'Status',
          title: 'Reading status',
          semanticLabel: 'Reading status',
          icon: Icons.auto_stories_outlined,
          options: effectiveStatusOptions,
          selectedValues: provider.selectedStatuses,
          onSelected: (values) {
            provider.setStatusFilters(values);
            onLibraryFilterTapped?.call();
          },
        ),
      ),
      _ChipEntry(
        id: 'sort',
        defaultOrder: 1,
        isActive: hasCustomSort,
        child: CollectionChoiceChip<LibrarySortOption>.sort(
          title: 'Sort books',
          semanticLabel: 'Book sorting',
          options: _sortOptions,
          selectedValue: provider.sortOption,
          isSelected: hasCustomSort,
          onSelected: (option) {
            provider.setSortOption(option);
            onLibraryFilterTapped?.call();
          },
        ),
      ),
      _ChipEntry(
        id: 'favorites',
        defaultOrder: 2,
        isActive: provider.favoriteFilter != FavoriteFilter.any,
        child: CollectionChoiceChip<FavoriteFilter>(
          title: 'Favorite state',
          label: provider.favoriteFilter == FavoriteFilter.any ? 'Favorites' : selectedFavorite.label,
          tooltip: 'Filter by favorite state',
          icon: selectedFavorite.icon ?? Icons.favorite_outline,
          options: _favoriteOptions,
          selectedValue: provider.favoriteFilter,
          isSelected: provider.favoriteFilter != FavoriteFilter.any,
          onSelected: (option) {
            provider.setFavoriteFilter(option);
            onLibraryFilterTapped?.call();
          },
        ),
      ),
      _ChipEntry(
        id: 'author',
        defaultOrder: 3,
        isActive: provider.selectedAuthors.isNotEmpty,
        child: CollectionMultiChoiceChip<String>(
          category: 'Author',
          title: 'Authors',
          semanticLabel: 'Author',
          icon: Icons.person_outline_rounded,
          options: authorOptions,
          selectedValues: provider.selectedAuthors,
          onSelected: (values) {
            provider.setAuthorFilters(values);
            onLibraryFilterTapped?.call();
          },
          searchable: true,
        ),
      ),
      _ChipEntry(
        id: 'language',
        defaultOrder: 4,
        isActive: provider.selectedLanguages.isNotEmpty,
        child: CollectionMultiChoiceChip<String>(
          category: 'Language',
          title: 'Languages',
          semanticLabel: 'Language',
          icon: Icons.language_rounded,
          options: languageOptions,
          selectedValues: provider.selectedLanguages,
          onSelected: (values) {
            provider.setLanguageFilters(values);
            onLibraryFilterTapped?.call();
          },
          searchable: true,
        ),
      ),
      _ChipEntry(
        id: 'format',
        defaultOrder: 5,
        isActive: provider.selectedFormats.isNotEmpty,
        child: CollectionMultiChoiceChip<String>(
          category: 'Format',
          title: 'Formats',
          semanticLabel: 'Format',
          icon: Icons.description_outlined,
          options: formatOptions,
          selectedValues: provider.selectedFormats,
          onSelected: (values) {
            provider.setFormatFilters(values);
            onLibraryFilterTapped?.call();
          },
        ),
      ),
      _ChipEntry(
        id: 'topic',
        defaultOrder: 6,
        isActive: provider.selectedTopicIds.isNotEmpty,
        child: CollectionMultiChoiceChip<String>(
          category: 'Topic',
          title: 'Topics',
          semanticLabel: 'Topic',
          icon: Icons.label_outline_rounded,
          options: topicOptions,
          selectedValues: provider.selectedTopicIds,
          onSelected: (values) {
            provider.setTopicFilters(values);
            onLibraryFilterTapped?.call();
          },
          searchable: true,
        ),
      ),
      _ChipEntry(
        id: 'shelf',
        defaultOrder: 7,
        isActive: provider.selectedShelfIds.isNotEmpty,
        child: CollectionMultiChoiceChip<String>(
          category: 'Shelf',
          title: 'Shelves',
          semanticLabel: 'Shelf',
          icon: Icons.folder_outlined,
          options: shelfOptions,
          selectedValues: provider.selectedShelfIds,
          onSelected: (values) {
            provider.setShelfFilters(values);
            onLibraryFilterTapped?.call();
          },
          searchable: true,
        ),
      ),
      _ChipEntry(
        id: 'view-mode',
        defaultOrder: 8,
        isActive: provider.viewMode != LibraryViewMode.grid,
        child: buildCollectionViewChip(context, provider, onChanged: onLibraryFilterTapped),
      ),
    ];

    chips.sort((left, right) {
      final viewComparison = (right.id == 'view-mode' ? 1 : 0).compareTo(left.id == 'view-mode' ? 1 : 0);

      if (viewComparison != 0) {
        return viewComparison;
      }

      final activeComparison = (right.isActive ? 1 : 0).compareTo(left.isActive ? 1 : 0);
      return activeComparison != 0 ? activeComparison : left.defaultOrder.compareTo(right.defaultOrder);
    });

    return CollectionFilterRow(
      chips: [
        if (provider.viewScope != null)
          (
            id: 'saved-views',
            child: CollectionFilterChip(
              label: provider.activeViewName ?? 'Views',
              semanticLabel: 'Views',
              icon: Icons.bookmarks_outlined,
              isSelected: provider.activeViewName != null,
              tooltip: 'Switch view',
              maxLabelWidth: (MediaQuery.sizeOf(context).width * .35).clamp(0, 180).toDouble(),
              onPressed: () async {
                final applied = await showSavedLibraryViews(context, provider);

                if (applied == true && context.mounted) {
                  onLibraryFilterTapped?.call();
                }
              },
            ),
          ),
        for (final chip in chips) (id: chip.id, child: chip.child),
      ],
      gridAvailableWidth: provider.gridAvailableWidth,
      horizontalPadding: horizontalPadding,
      onClear: provider.canResetQuickFilters || isDownloadingSelected
          ? () {
              provider.resetQuickFilters();

              if (isDownloadingSelected) {
                onDownloadingTapped?.call();
              }

              onLibraryFilterTapped?.call();
            }
          : null,
    );
  }

  static List<CollectionChoice<String>> _withIcon(List<LibraryFilterOption<String>> options, IconData icon) {
    return [for (final option in options) CollectionChoice(value: option.value, label: option.label, icon: icon)];
  }

  static List<CollectionChoice<T>> _withSelectedSelectionOptions<T>(
    List<CollectionChoice<T>> options,
    Set<T> selectedValues,
    String Function(T value) labelForValue,
  ) {
    return [
      ...options,
      for (final value in selectedValues)
        if (!options.any((option) => option.value == value))
          CollectionChoice(value: value, label: labelForValue(value)),
    ];
  }

  static List<LibraryFilterOption<String>> _withSelectedFilterOptions(
    List<LibraryFilterOption<String>> options,
    Set<String> selectedValues,
    String Function(String value) labelForValue,
  ) {
    return [
      ...options,
      for (final value in selectedValues)
        if (!options.any((option) => option.value == value))
          LibraryFilterOption(value: value, label: labelForValue(value)),
    ];
  }

  static String _authorLabel(Iterable<Book> books, String value) {
    for (final book in books) {
      for (final author in [book.author, ...book.coAuthors]) {
        if (author.trim().toLowerCase() == value) {
          return author.trim();
        }
      }
    }

    return 'Unknown author ($value)';
  }

  static String _formatLabel(Iterable<Book> books, String value) {
    for (final book in books) {
      if (book.formatLabel.toLowerCase() == value) {
        return book.formatLabel;
      }
    }

    return 'Unknown format ($value)';
  }

  static String _languageLabel(Iterable<Book> books, String value) {
    for (final book in books) {
      if (normalizeBookLanguage(book.language) == value) {
        return bookLanguageLabel(book.language ?? value);
      }
    }

    final label = bookLanguageLabel(value);
    return label == value ? 'Unknown language ($value)' : label;
  }

  static String _topicLabel(DataStore dataStore, String value) {
    for (final topic in dataStore.tags) {
      if (topic.id == value) {
        return topic.name;
      }
    }

    return 'Unknown topic ($value)';
  }

  static String _shelfLabel(DataStore dataStore, String value) {
    for (final shelf in dataStore.shelves) {
      if (shelf.id == value) {
        return shelf.name;
      }
    }

    return 'Unknown shelf ($value)';
  }
}
