import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/models/library_filters.dart';
import 'package:papyrus/providers/enums/library_sort_option.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';

abstract interface class CollectionView {
  LibraryViewMode get mode;
  double get coverWidth;
  Map<String, Object?> toJson();
}

/// The Books controls that travel together when switching views.
class LibraryView implements CollectionView {
  const LibraryView({required this.filters, required this.sort, required this.mode, required this.coverWidth});

  final LibraryFilters filters;
  final LibrarySortOption sort;
  @override
  final LibraryViewMode mode;
  @override
  final double coverWidth;

  @override
  bool operator ==(Object other) =>
      other is LibraryView &&
      filters == other.filters &&
      sort == other.sort &&
      mode == other.mode &&
      coverWidth == other.coverWidth;

  @override
  int get hashCode => Object.hash(filters, sort, mode, coverWidth);

  @override
  Map<String, Object?> toJson() => {
    'filters': filters.toJson(),
    'sort': sort.name,
    'mode': mode.name,
    'coverWidth': coverWidth,
  };

  factory LibraryView.fromJson(Map<String, dynamic> json) => LibraryView(
    filters: LibraryFilters.fromJson(json['filters'] as Map<String, dynamic>),
    sort: LibrarySortOption.values.byName(json['sort'] as String),
    mode: LibraryViewMode.values.byName(json['mode'] as String),
    coverWidth: CollectionGridSize.normalize((json['coverWidth'] as num).toDouble()),
  );

  // Ignore additional shelf restrictions saved by older versions.
  factory LibraryView.fromShelfJson(Map<String, dynamic> json) {
    final filters = json['filters'] as Map<String, dynamic>;
    if (!filters.containsKey('shelfIds')) {
      return LibraryView.fromJson(json);
    }

    return LibraryView.fromJson({
      ...json,
      'filters': {...filters}..remove('shelfIds'),
    });
  }
}
