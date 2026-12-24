import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/models/library_view.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';

/// Filter options for shelf occupancy.
enum ShelfContentsFilter { all, withBooks, empty }

/// Filter options for shelf type.
enum ShelfTypeFilter { all, regular, smart }

/// Sort options for shelves.
enum ShelfSortOption { name, bookCount, dateCreated, dateModified }

class ShelvesView implements CollectionView {
  const ShelvesView({
    required this.contents,
    required this.type,
    required this.sort,
    required this.ascending,
    required this.mode,
    required this.coverWidth,
  });

  final ShelfContentsFilter contents;
  final ShelfTypeFilter type;
  final ShelfSortOption sort;
  final bool ascending;
  @override
  final LibraryViewMode mode;
  @override
  final double coverWidth;

  @override
  bool operator ==(Object other) =>
      other is ShelvesView &&
      contents == other.contents &&
      type == other.type &&
      sort == other.sort &&
      ascending == other.ascending &&
      mode == other.mode &&
      coverWidth == other.coverWidth;

  @override
  int get hashCode => Object.hash(contents, type, sort, ascending, mode, coverWidth);

  @override
  Map<String, Object?> toJson() => {
    'contents': contents.name,
    'type': type.name,
    'sort': sort.name,
    'ascending': ascending,
    'mode': mode.name,
    'coverWidth': coverWidth,
  };

  factory ShelvesView.fromJson(Map<String, dynamic> json) => ShelvesView(
    contents: ShelfContentsFilter.values.byName(json['contents'] as String),
    type: ShelfTypeFilter.values.byName(json['type'] as String),
    sort: ShelfSortOption.values.byName(json['sort'] as String),
    ascending: json['ascending'] as bool,
    mode: LibraryViewMode.values.byName(json['mode'] as String),
    coverWidth: CollectionGridSize.normalize((json['coverWidth'] as num).toDouble()),
  );
}
