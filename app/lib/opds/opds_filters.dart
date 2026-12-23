import 'opds_feed_controls.dart';
import 'opds_models.dart';
import 'opds_unglue.dart';

class OpdsFilterUnavailable extends OpdsException {
  const OpdsFilterUnavailable() : super('This filter is unavailable for these results.');
}

typedef OpdsSelection = ({OpdsGroup group, Set<String> values});

/// Each selection remembers the options offered immediately before it was made.
/// New choices must come from the current results, never from the root catalog.
class OpdsFilters {
  OpdsFilters(
    this.base, {
    this.searchUri,
    this.selected = const {},
    this.sort,
    this.targets,
    this.previous = const [],
    this.pageChoices,
  });

  final OpdsFeed base;
  final Uri? searchUri;
  final Map<String, OpdsSelection> selected;
  final String? sort;
  final List<Uri>? targets;
  final List<List<Uri>> previous;
  final Set<OpdsFacetKey>? pageChoices;

  bool get hasCustomSort =>
      sort != null && !base.sortLinks.any((link) => base.isCurrentFacet(link) && opdsSortLabel(link) == sort);

  Iterable<OpdsGroup> groupsFor(OpdsFeed feed) sync* {
    for (final entry in selected.values) {
      final group = entry.group;
      if (group.title == selected.keys.last) {
        yield group;
      } else {
        // Earlier selections can be narrowed. Adding another branch would
        // require knowing whether it supports all the later selections.
        yield OpdsGroup(
          title: group.title,
          links: group.links.where((link) => entry.values.contains(opdsFacetLabel(group.title, link))).toList(),
        );
      }
    }

    yield* feed.filters.where((group) => !selected.containsKey(group.title));
  }

  OpdsFilters change(OpdsGroup group, Set<String> values) {
    final next = {...selected};

    if (values.isEmpty) {
      next.remove(group.title);
    } else {
      next[group.title] = (group: selected[group.title]?.group ?? group, values: values);
    }

    final returningToBase = next.isEmpty && searchUri == null;
    final keepSort = !returningToBase || base.sortLinks.any((link) => opdsSortLabel(link) == sort);
    return OpdsFilters(base, searchUri: searchUri, selected: next, sort: keepSort ? sort : null);
  }

  OpdsFilters search(Uri uri) {
    // Unglue's title results do not offer the browsing feed's facets.
    if (Unglue.isTitleSearch(uri)) {
      return OpdsFilters(base, searchUri: uri);
    }

    return OpdsFilters(base, searchUri: uri, selected: selected, sort: sort);
  }

  OpdsFilters clear() => OpdsFilters(base, searchUri: searchUri);

  OpdsFilters sorted(OpdsLink link, List<OpdsFeed> sources) {
    final label = opdsSortLabel(link);
    // A later combined page may have run out of books from one of the feeds.
    // Start again from the original selection to sort every matching feed.
    return OpdsFilters(
      base,
      searchUri: searchUri,
      selected: selected,
      sort: label,
      targets: sources.isEmpty || previous.isNotEmpty
          ? null
          : sources.map((feed) => _sortLink(feed, label).uri).toSet().toList(),
    );
  }

  OpdsFilters page(List<OpdsFeed> sources, Uri uri) {
    final combined = sources.length > 1 || previous.isNotEmpty;
    final forward = sources.any((feed) => uri == feed.nextLink?.uri);
    final history = [...previous];
    var urls = [uri];

    if (combined && forward) {
      history.add(sources.map((feed) => feed.uri).toList());
      urls = {for (final feed in sources) ?feed.nextLink?.uri}.toList();
    } else if (combined) {
      urls = history.removeLast();
    }

    return OpdsFilters(
      base,
      searchUri: searchUri,
      selected: selected,
      sort: sort,
      targets: urls,
      previous: history,
      // Do not unlock new options when a shorter branch runs out of pages.
      pageChoices: pageChoices ?? (combined ? _commonChoices(sources) : null),
    );
  }

  static OpdsLink _sortLink(OpdsFeed feed, String label) =>
      feed.sortLinks.where((link) => opdsSortLabel(link) == label).firstOrNull ?? (throw const OpdsFilterUnavailable());

  static Uri _choiceUri(OpdsGroup group, String value) {
    final choice = group.links.where((link) => opdsFacetLabel(group.title, link) == value).firstOrNull;
    return choice?.uri ?? (throw const OpdsFilterUnavailable());
  }

  static Iterable<Uri> _selectedLinks(OpdsFeed feed, OpdsSelection facet) {
    final group = feed.filters.where((group) => group.title == facet.group.title).firstOrNull;

    if (group == null) {
      throw const OpdsFilterUnavailable();
    }

    return facet.values.map((value) => _choiceUri(group, value));
  }

  static List<Uri> _links(List<OpdsFeed> feeds, OpdsSelection facet) =>
      feeds.expand((feed) => _selectedLinks(feed, facet)).toSet().toList();

  List<Uri> get firstPage {
    if (targets != null) {
      return targets!;
    }

    if (searchUri != null) {
      return [searchUri!];
    }

    if (selected.isNotEmpty) {
      return _links([base], selected.values.first);
    }

    return [sort == null ? base.uri : _sortLink(base, sort!).uri];
  }

  bool get needsBatch {
    if (previous.isNotEmpty || firstPage.length > 1) {
      return true;
    }

    // A concrete page or sort target already includes the earlier choices.
    if (targets != null) {
      return false;
    }

    // Each operation after the first needs links from the preceding response.
    final steps = selected.length + (searchUri == null ? 0 : 1) + (sort == null ? 0 : 1);
    return steps > 1;
  }

  Future<List<OpdsFeed>> load(Future<OpdsFeed> Function(Uri, bool) read) async {
    Future<List<OpdsFeed>> readAll(List<Uri> urls, {bool intermediate = false}) async {
      final feeds = <OpdsFeed>[];

      // Limit simultaneous network requests even when many options are checked.
      for (var start = 0; start < urls.length; start += 4) {
        feeds.addAll(await Future.wait(urls.skip(start).take(4).map((uri) => read(uri, intermediate))));
      }

      return feeds;
    }

    if (targets != null) {
      return readAll(targets!);
    }

    // Only follow facets advertised by the search results, so selecting a
    // filter cannot silently drop a server-side query.
    var feeds = searchUri == null ? [base] : [await read(searchUri!, true)];
    var remaining = selected.length;

    for (final facet in selected.values) {
      feeds = await readAll(_links(feeds, facet), intermediate: --remaining > 0);
    }

    // A selected filter may lead to results that no longer offer the old sort.
    if (sort != null && feeds.every((feed) => feed.sortLinks.any((link) => opdsSortLabel(link) == sort))) {
      final sorted = feeds.map((feed) => _sortLink(feed, sort!)).toList();

      if (sorted.asMap().entries.any((entry) => !feeds[entry.key].isCurrentFacet(entry.value))) {
        feeds = await readAll(sorted.map((link) => link.uri).toSet().toList());
      }
    }

    return feeds;
  }

  // A combined view can only follow choices advertised by every source.
  // Match labels because each branch supplies its own destination URL.
  static Set<OpdsFacetKey> _commonChoices(List<OpdsFeed> feeds) {
    final choices = feeds.map(
      (feed) => {
        for (final group in feed.facets)
          for (final link in group.links) opdsFacetKey(group, link),
      },
    );
    return choices.reduce((common, current) => common.intersection(current));
  }

  List<OpdsGroup> _sharedFacets(List<OpdsFeed> feeds) {
    final common = _commonChoices(feeds);
    if (pageChoices case final initial?) {
      common.retainAll(initial);
    }

    final groups = <OpdsGroup>[];
    for (final group in feeds.first.facets) {
      final links = group.links.where((link) => common.contains(opdsFacetKey(group, link))).toList();
      if (links.isNotEmpty) {
        groups.add(OpdsGroup(title: group.title, links: links));
      }
    }
    return groups;
  }

  OpdsFeed combine(List<OpdsFeed> feeds) {
    if (feeds.length == 1 && previous.isEmpty) {
      return feeds.single;
    }

    final first = feeds.first;
    final entries = _CombinedEntries();
    final next = feeds.map((feed) => feed.nextLink).nonNulls.firstOrNull;

    return OpdsFeed(
      uri: first.uri,
      title: base.title,
      facets: _sharedFacets(feeds),
      links: [
        ?first.searchLink,
        if (previous.isNotEmpty) OpdsLink(uri: previous.last.first, rels: ['previous']),
        ?next,
      ],
      navigation: entries.navigation(feeds.expand((feed) => feed.navigation)),
      publications: entries.publications(feeds.expand((feed) => feed.publications)),
      groups: entries.groups(feeds.expand((feed) => feed.groups)),
    );
  }
}

/// Top-level entries take precedence over duplicates inside collections.
class _CombinedEntries {
  final _books = <String>{};
  final _sections = <Uri>{};

  List<OpdsLink> navigation(Iterable<OpdsLink> links) => links.where((link) => _sections.add(link.uri)).toList();

  List<OpdsPublication> publications(Iterable<OpdsPublication> books) =>
      books.where((book) => _books.add(book.id)).toList();

  List<OpdsGroup> groups(Iterable<OpdsGroup> groups) {
    final result = <OpdsGroup>[];

    for (final group in groups) {
      final books = publications(group.publications);
      final sections = navigation(group.navigation);

      final hasEntries = books.isNotEmpty || sections.isNotEmpty;

      if (!hasEntries && group.links.isEmpty) {
        continue;
      }

      result.add(OpdsGroup(title: group.title, links: group.links, publications: books, navigation: sections));
    }

    return result;
  }
}
