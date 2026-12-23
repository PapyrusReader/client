import 'opds_models.dart';

enum OpdsPageOrder { original, title, author }

final _sortPrefix = RegExp(r'^sort(?:ed)? by\s+', caseSensitive: false);
const _sortGroups = {'order', 'sort', 'sort by', 'sort order', 'sorting', 'order by'};

bool _isSort(OpdsGroup group, OpdsLink link) {
  final title = link.title?.trim() ?? '';
  return title.isNotEmpty && (_sortGroups.contains(group.title.trim().toLowerCase()) || _sortPrefix.hasMatch(title));
}

String opdsSortLabel(OpdsLink link) {
  final label = link.title!.trim().replaceFirst(_sortPrefix, '');
  return switch (label.toLowerCase()) {
    'newest' || 'newest first' => 'Newest first',
    'oldest' || 'oldest first' => 'Oldest first',
    'popular' || 'popularity' => 'Most popular',
    'title' => 'By title',
    'author' => 'By author',
    _ => label,
  };
}

final _formatPrefix = RegExp(r'^ebooks available in format:\s*', caseSensitive: false);

String _formatLabel(String value) {
  final format = value.replaceFirst(_formatPrefix, '');
  return RegExp(r'^[a-zA-Z0-9]{2,6}$').hasMatch(format) ? format.toUpperCase() : format;
}

String opdsFacetLabel(String group, OpdsLink link) {
  final title = link.title?.trim() ?? '';
  if (title.isEmpty) {
    return 'Filter';
  }
  final prefix = '${group.trim().toLowerCase()}:';
  final value = title.toLowerCase().startsWith(prefix) ? title.substring(prefix.length).trim() : title;
  return group.toLowerCase() == 'format' ? _formatLabel(value) : value;
}

// A null group identifies a sort order regardless of the catalog's group name.
typedef OpdsFacetKey = (String?, String);

OpdsFacetKey opdsFacetKey(OpdsGroup group, OpdsLink link) =>
    _isSort(group, link) ? (null, opdsSortLabel(link)) : (group.title, opdsFacetLabel(group.title, link));

extension OpdsFeedControls on OpdsFeed {
  List<OpdsLink> get sortLinks => [
    for (final group in facets)
      for (final link in group.links)
        if (_isSort(group, link)) link,
  ];

  Iterable<OpdsGroup> get filters sync* {
    for (final group in facets) {
      final links = group.links.where((link) => !_isSort(group, link)).toList();
      if (links.isNotEmpty) {
        yield OpdsGroup(title: group.title, links: links);
      }
    }
  }

  bool isCurrentFacet(OpdsLink link) => link.activeFacet || link.hasRel('self') || link.uri == uri;

  String sectionTitle(String catalogName) {
    final original = title.trim();
    if (original.toLowerCase() == '${catalogName.toLowerCase()} catalog') {
      return '';
    }
    if (sortLinks.isEmpty) {
      return original;
    }

    // Some feeds describe the active sort differently in the title and the facet.
    final label = original.replaceFirst(RegExp(r'\s+[-–—]\s+sorted by .+$', caseSensitive: false), '');
    if (label != original && label.toLowerCase().startsWith('${catalogName.toLowerCase()} ')) {
      final section = label.substring(catalogName.length).trimLeft();
      return _formatPrefix.hasMatch(section) ? _formatLabel(section) : section;
    }
    return label;
  }
}

/// Local operations only affect the loaded page and never reorder the cached feed.
class OpdsPageEntries {
  OpdsPageEntries(this.feed, String query, this.order) : _term = query.trim().toLowerCase();

  final OpdsFeed feed;
  final String _term;
  final OpdsPageOrder order;

  late final navigation = _navigation(feed.navigation);
  late final publications = _publications(feed.publications);
  late final groups = _groups().toList();

  bool get isEmpty => navigation.isEmpty && publications.isEmpty && groups.isEmpty;

  bool _matches(String text) => text.toLowerCase().contains(_term);

  List<OpdsLink> _navigation(List<OpdsLink> links) {
    final results = _term.isEmpty ? links : links.where((link) => _matches(link.title ?? '')).toList();
    if (order != OpdsPageOrder.title) {
      return results;
    }
    return results.toList()..sort((a, b) => _compare(a.title, b.title));
  }

  List<OpdsPublication> _publications(List<OpdsPublication> books) {
    final results = _term.isEmpty
        ? books
        : books.where((book) => _matches(book.title) || book.authors.any(_matches)).toList();
    if (order == OpdsPageOrder.original) {
      return results;
    }
    return results.toList()..sort((a, b) {
      if (order == OpdsPageOrder.author) {
        final byAuthor = _compare(a.authors.firstOrNull, b.authors.firstOrNull);
        if (byAuthor != 0) {
          return byAuthor;
        }
      }
      return _compare(a.title, b.title);
    });
  }

  int _compare(String? a, String? b) {
    if (a == null || b == null) {
      return a == b ? 0 : (a == null ? 1 : -1);
    }
    return a.toLowerCase().compareTo(b.toLowerCase());
  }

  Iterable<OpdsGroup> _groups() sync* {
    for (final group in feed.groups) {
      if (group.navigation.isEmpty &&
          group.publications.isEmpty &&
          !group.links.any((link) => link.hasRel('self') || link.hasRel('collection'))) {
        continue;
      }

      if (_term.isEmpty && order == OpdsPageOrder.original) {
        yield group;
        continue;
      }
      final links = _navigation(group.navigation);
      final books = _publications(group.publications);
      if (_term.isEmpty || links.isNotEmpty || books.isNotEmpty) {
        yield OpdsGroup(title: group.title, links: group.links, navigation: links, publications: books);
      }
    }
  }
}
