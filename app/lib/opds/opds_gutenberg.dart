import 'opds_models.dart';

/// Gutenberg's Atom catalog lists works as subsections and splits the files
/// of each work between entries with and without illustrations.
abstract final class Gutenberg {
  static bool _host(Uri uri) => const {'www.gutenberg.org', 'gutenberg.org'}.contains(uri.host);

  static String? _number(Uri uri) =>
      _host(uri) ? RegExp(r'^/ebooks/(\d+)\.opds/?$').firstMatch(uri.path)?.group(1) : null;

  // Gutenberg labels its social profiles as OPDS subsections in Latest.
  static bool isSocialLink(Uri feed, OpdsLink link) =>
      _host(feed) &&
      link.hasRel('subsection') &&
      const {'www.facebook.com', 'facebook.com', 'bsky.app', 'mastodon.social'}.contains(link.uri.host);

  /// The XML feed's OpenSearch descriptor returns 404. Use its working
  /// Atom search template until the catalog advertises a different endpoint.
  static OpdsLink searchLink(Uri feed, OpdsLink link) {
    if (!_host(feed) || !link.hasRel('search')) {
      return link;
    }

    if (!_host(link.uri) || link.uri.path != '/catalog/osd-books.xml') {
      return link;
    }

    return OpdsLink(
      uri: Uri.parse('https://www.gutenberg.org/ebooks/search.opds/?query={searchTerms}'),
      type: 'application/atom+xml',
      rels: const ['search'],
      templated: true,
    );
  }

  static String? mediaType(Uri uri, String? type) {
    if (type != 'application/x-mobipocket-ebook' || !_host(uri)) {
      return type;
    }

    return uri.path.endsWith('.kf8.images') ? 'application/vnd.amazon.mobi8-ebook' : type;
  }

  static OpdsPublication preview(Uri feed, OpdsPublication entry) {
    if (!_host(feed) || entry.acquisitions.isNotEmpty) {
      return entry;
    }

    final section = entry.links.where((link) => link.hasRel('subsection') && _number(link.uri) != null).firstOrNull;

    if (section == null) {
      return entry;
    }

    final number = _number(section.uri);
    final image = section.uri.resolve('/cache/epub/$number/pg$number.cover.medium.jpg');
    final byline = entry.description;
    final hasByline = byline != null && !RegExp(r'^[\d,]+ downloads?$', caseSensitive: false).hasMatch(byline);

    return OpdsPublication(
      id: entry.id,
      title: entry.title,
      authors: entry.authors.isEmpty && hasByline ? [byline] : entry.authors,
      images: [
        OpdsLink(uri: image, rels: const ['thumbnail']),
      ],
      editionFeed: section,
    );
  }

  static String? workNumber(OpdsPublication work) {
    final feed = work.editionFeed;
    return feed == null ? null : _number(feed.uri);
  }

  static final _edition = RegExp(r'^urn:gutenberg:(\d+):');

  static String? editionNumber(String id) => _edition.firstMatch(id)?.group(1);

  static bool matchesEdition(OpdsPublication work, String id) {
    final number = workNumber(work);
    return number != null && editionNumber(id) == number;
  }

  static OpdsPublication? resolve(OpdsPublication work, List<OpdsPublication> entries) {
    final editions = entries.where((entry) => matchesEdition(work, entry.id)).toList();

    if (editions.isEmpty) {
      return null;
    }

    final primary =
        editions.where((book) => book.acquisitions.any((link) => link.isEpub3)).firstOrNull ?? editions.first;
    final seen = <Uri>{};

    return OpdsPublication(
      id: work.id,
      title: work.title,
      authors: work.authors.isEmpty ? primary.authors : work.authors,
      description: primary.description,
      publisher: primary.publisher,
      language: primary.language,
      isbn: primary.isbn,
      published: primary.published,
      rights: primary.rights,
      numberOfPages: primary.numberOfPages,
      subjects: primary.subjects,
      images: primary.images.isEmpty ? work.images : primary.images,
      links: [
        for (final entry in editions)
          for (final link in entry.links)
            if (seen.add(link.uri)) link,
      ],
      editions: editions,
      editionFeed: work.editionFeed,
    );
  }
}
