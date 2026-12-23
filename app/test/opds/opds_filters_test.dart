import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/opds/opds_feed_controls.dart';
import 'package:papyrus/opds/opds_filter_route.dart';
import 'package:papyrus/opds/opds_filters.dart';
import 'package:papyrus/opds/opds_models.dart';

OpdsFeed _feed(String path, Map<String, List<String>> facets, {bool hasNext = false}) {
  final uri = Uri.https('books.test', '/$path/');
  return OpdsFeed(
    uri: uri,
    title: path,
    links: [
      if (hasNext) OpdsLink(uri: uri.resolve('next'), rels: ['next']),
    ],
    facets: [
      for (final entry in facets.entries)
        OpdsGroup(
          title: entry.key,
          links: [for (final value in entry.value) OpdsLink(uri: uri.resolve(value), title: value)],
        ),
    ],
  );
}

void main() {
  final root = _feed('all', {
    'Keyword': ['Classic Literature', 'History'],
    'Format': ['EPUB', 'PDF'],
    'License': ['Public domain', 'CC0'],
  });

  test('a keyword can be revised or removed when its results only support sorting', () {
    final books = _feed('classic', {
      'Order': ['Newest', 'Popularity'],
    });
    final filters = OpdsFilters(root).change(root.filters.first, {'Classic Literature'});
    final keyword = filters.groupsFor(books).single;
    expect(keyword.title, 'Keyword');
    expect(keyword.links.map((link) => link.title), ['Classic Literature', 'History']);
    expect(filters.change(keyword, {}).firstPage, [root.uri]);
    expect(filters.sorted(books.sortLinks.last, [books]).change(keyword, {}).firstPage, [root.uri]);
    expect(filters.clear().groupsFor(root).map((group) => group.title), ['Keyword', 'Format', 'License']);
  });

  test('a shared search reapplies a single choice to the search feed', () async {
    final results = _feed('results', {
      'Format': ['EPUB'],
    });
    final filters = OpdsFilters(root).change(root.filters.elementAt(1), {'EPUB'}).search(results.uri);
    final restored = await OpdsFilterRoute.restore(filters.criteria!, filters.firstPage.first, (uri) async {
      expect(uri, results.uri);
      return results;
    });
    expect(restored.firstPage, [results.uri.resolve('EPUB')]);
    expect(restored.clear().firstPage, [results.uri]);
  });

  test('only shared choices work across formats, even after one runs out of pages', () async {
    final epub = _feed('epub', {
      'License': ['Public domain', 'CC0'],
      'Collection': ['Index'],
      'Order': ['Newest', 'Popularity'],
    }, hasNext: true);
    final pdf = _feed('pdf', {
      'License': ['CC0'],
      'Sort by': ['Newest first'],
    });
    final filters = OpdsFilters(root).change(root.filters.elementAt(1), {'EPUB', 'PDF'});
    final feeds = [epub, pdf];
    final combined = filters.combine(feeds);
    final next = filters.page(feeds, epub.nextLink!.uri);
    for (final page in [
      combined,
      next.combine([epub]),
    ]) {
      expect(page.sortLinks.map(opdsSortLabel), ['Newest first']);
      expect(page.filters.single.title, 'License');
      expect(page.filters.single.links.single.title, 'CC0');
    }

    final licensed = filters.change(combined.filters.single, {'CC0'});
    final results = await licensed.load((uri, intermediate) async {
      if (intermediate) {
        return uri.path.endsWith('/EPUB') ? epub : pdf;
      }
      return OpdsFeed(uri: uri, title: 'CC0');
    });
    expect(results.map((feed) => feed.uri.path), ['/epub/CC0', '/pdf/CC0']);
    expect(licensed.groupsFor(licensed.combine(results)).last.links.single.title, 'CC0');
  });
}
