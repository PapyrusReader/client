import 'dart:convert';
import 'dart:typed_data';

class OpdsException implements Exception {
  const OpdsException(this.message);
  final String message;

  @override
  String toString() => message;
}

bool isOpdsUri(Uri uri) => const {'http', 'https'}.contains(uri.scheme) && uri.host.isNotEmpty && uri.userInfo.isEmpty;

Uri validateOpdsUri(Uri uri) {
  if (!isOpdsUri(uri)) {
    throw const OpdsException('Enter an HTTP or HTTPS URL without embedded credentials.');
  }

  return uri;
}

class OpdsResponse {
  const OpdsResponse({required this.uri, required this.bytes, required this.headers});
  final Uri uri;
  final Uint8List bytes;
  final Map<String, String> headers;
  String get text => utf8.decode(bytes);
}

/// A saved catalog contains no authentication secrets.
class OpdsCatalog {
  OpdsCatalog({required this.id, required this.name, required Uri uri}) : uri = uri.replace(userInfo: '');

  final String id;
  final String name;
  final Uri uri;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'uri': uri.toString()};

  factory OpdsCatalog.fromJson(Map<String, dynamic> json) =>
      OpdsCatalog(id: json['id'] as String, name: json['name'] as String, uri: Uri.parse(json['uri'] as String));
}

class OpdsCredentials {
  const OpdsCredentials({required this.username, required this.password});

  final String username;
  final String password;
}

class OpdsLink {
  OpdsLink({
    required this.uri,
    this.title,
    this.description,
    this.imageUri,
    this.type,
    List<String> rels = const [],
    this.templated = false,
    this.indirect = false,
    this.activeFacet = false,
    this.length,
  }) : rels = List.unmodifiable(rels);

  final Uri uri;
  final String? title;
  final String? description;
  final Uri? imageUri;
  final String? type;
  final List<String> rels;
  final bool templated;
  final bool indirect;
  final bool activeFacet;
  final int? length;

  bool get isSample => hasRel('preview') || hasRel('http://opds-spec.org/acquisition/sample');

  bool get isThumbnail =>
      hasRel('http://opds-spec.org/image/thumbnail') || hasRel('http://opds-spec.org/thumbnail') || hasRel('thumbnail');
  bool get isCover => hasRel('http://opds-spec.org/image') || hasRel('http://opds-spec.org/cover') || hasRel('cover');

  String? get format => supportedExtension?.toUpperCase();

  bool get isEpub3 =>
      format == 'EPUB' &&
      (RegExp(r'\bepub\s*3\b', caseSensitive: false).hasMatch(title ?? '') || uri.path.endsWith('.epub3.images'));

  bool get withoutImages =>
      uri.path.endsWith('.noimages') ||
      RegExp(r'\b(no images|without images|text only)\b', caseSensitive: false).hasMatch(title ?? '');

  /// Uri escapes braces; leave other escaped bytes intact when expanding.
  String get template => uri
      .toString()
      .replaceAll(RegExp('%7b', caseSensitive: false), '{')
      .replaceAll(RegExp('%7d', caseSensitive: false), '}');

  bool hasRel(String rel) => rels.contains(rel);

  bool get isPublicationDocument {
    final media = type?.toLowerCase() ?? '';
    if (!hasRel('alternate') && !hasRel('self')) {
      return false;
    }

    return media.startsWith('application/opds-publication+json') ||
        (media.startsWith('application/atom+xml') && RegExp(r'type\s*=\s*"?entry').hasMatch(media));
  }

  bool get isEditionFeed {
    final media = type?.toLowerCase() ?? '';
    return hasRel('alternate') &&
        media.split(';').first.trim() == 'application/atom+xml' &&
        RegExp(r';\s*kind\s*=\s*"?acquisition"?\s*(?:;|$)').hasMatch(media);
  }

  bool get isAcquisition => rels.any(
    (rel) =>
        rel == 'http://opds-spec.org/acquisition' ||
        rel.startsWith('http://opds-spec.org/acquisition/') ||
        {'acquisition', 'download', 'preview', 'buy', 'borrow', 'subscribe'}.contains(rel),
  );

  /// Formats that can go straight to the existing local book importer.
  String? get supportedExtension {
    const directRelations = {
      'http://opds-spec.org/acquisition',
      'http://opds-spec.org/acquisition/open-access',
      'http://opds-spec.org/acquisition/sample',
      'acquisition',
      'download',
      'preview',
    };

    if (indirect || templated || !rels.any(directRelations.contains) || !isOpdsUri(uri)) {
      return null;
    }

    const extensions = {
      'application/epub+zip': 'epub',
      'application/pdf': 'pdf',
      'application/x-mobipocket-ebook': 'mobi',
      'application/vnd.amazon.mobi8-ebook': 'azw3',
      'application/x-cbz': 'cbz',
      'application/vnd.comicbook+zip': 'cbz',
      'application/x-cbr': 'cbr',
      'application/vnd.comicbook-rar': 'cbr',
      'text/plain': 'txt',
    };

    final mime = type?.split(';').first.trim().toLowerCase();

    if (extensions.containsKey(mime)) {
      return extensions[mime];
    }

    if (!const {null, '', 'application/octet-stream'}.contains(mime)) {
      return null;
    }

    final extension = uri.path.split('.').last.toLowerCase();
    return extensions.values.contains(extension) ? extension : null;
  }
}

class OpdsPublication {
  OpdsPublication({
    required this.id,
    required this.title,
    List<String> authors = const [],
    this.description,
    this.publisher,
    this.language,
    this.isbn,
    this.published,
    this.rights,
    this.numberOfPages,
    List<String> subjects = const [],
    List<OpdsLink> links = const [],
    List<OpdsLink> images = const [],
    this.editions = const [],
    this.editionFeed,
  }) : subjects = List.unmodifiable(subjects),
       authors = List.unmodifiable(authors),
       links = List.unmodifiable(links),
       images = List.unmodifiable(images);

  final String id;
  final String title;
  final List<String> authors;
  final String? description;
  final String? publisher;
  final String? language;
  final String? isbn;
  final String? published;
  final String? rights;
  final int? numberOfPages;
  final List<String> subjects;
  final List<OpdsLink> links;
  final List<OpdsLink> images;

  final List<OpdsPublication> editions;
  final OpdsLink? editionFeed;

  String sourceId(OpdsLink link) => editions.where((book) => book.links.contains(link)).firstOrNull?.id ?? id;

  Iterable<OpdsLink> get acquisitions => links.where((link) => link.isAcquisition);
  Iterable<String> get formats =>
      acquisitions.where((link) => !link.isSample).map((link) => link.format).whereType<String>().toSet();
  OpdsLink? get thumbnail => images.where((image) => image.isThumbnail).firstOrNull ?? images.firstOrNull;

  /// Prefer a full cover over a thumbnail regardless of feed link ordering.
  OpdsLink? get coverLink =>
      images.where((image) => image.isCover).firstOrNull ??
      images.where((image) => !image.isThumbnail).firstOrNull ??
      images.firstOrNull;

  // Alternate links may be shared across a whole feed. A self link
  // identifies this publication even when the preview offers a download.
  OpdsLink? get _self => links.where((link) => link.hasRel('self') && link.isPublicationDocument).firstOrNull;

  OpdsLink? get unresolvedDetail =>
      acquisitions.any((link) => !link.isSample && link.supportedExtension != null) ? _self : detailLink;

  OpdsPublication withPreview(OpdsPublication preview) {
    final offered = acquisitions.map((link) => (link.uri, link.format, link.isSample)).toSet();
    return OpdsPublication(
      id: id,
      title: title,
      authors: authors.isEmpty ? preview.authors : authors,
      description: description ?? preview.description,
      publisher: publisher ?? preview.publisher,
      language: language ?? preview.language,
      isbn: isbn ?? preview.isbn,
      published: published ?? preview.published,
      rights: rights ?? preview.rights,
      numberOfPages: numberOfPages ?? preview.numberOfPages,
      subjects: subjects.isEmpty ? preview.subjects : subjects,
      images: images.isEmpty ? preview.images : images,
      links: [
        ...links,
        for (final link in preview.acquisitions)
          if (link.format != null && offered.add((link.uri, link.format, link.isSample))) link,
      ],
      editions: editions,
      editionFeed: editionFeed,
    );
  }

  OpdsLink? get detailLink {
    final standalone = editionFeed ?? _self ?? links.where((link) => link.isPublicationDocument).firstOrNull;
    if (standalone != null || authors.isEmpty) {
      return standalone;
    }

    // Only authored partial records can point to an acquisition feed.
    return links.where((link) => link.isEditionFeed).firstOrNull;
  }
}

class OpdsGroup {
  OpdsGroup({
    required this.title,
    List<OpdsLink> navigation = const [],
    List<OpdsPublication> publications = const [],
    List<OpdsLink> links = const [],
  }) : navigation = List.unmodifiable(navigation),
       publications = List.unmodifiable(publications),
       links = List.unmodifiable(links);

  final String title;
  final List<OpdsLink> navigation;
  final List<OpdsPublication> publications;
  final List<OpdsLink> links;
}

class OpdsFeed {
  OpdsFeed({
    required this.uri,
    required this.title,
    int? currentPage,
    int? startIndex,
    this.totalItems,
    int? itemsPerPage,
    List<OpdsLink> links = const [],
    List<OpdsLink> navigation = const [],
    List<OpdsPublication> publications = const [],
    List<OpdsGroup> groups = const [],
    List<OpdsGroup> facets = const [],
  }) : currentPage = currentPage ?? _pageFor(startIndex, itemsPerPage),
       pageCount = _pageFor(totalItems, itemsPerPage),
       links = List.unmodifiable(links),
       navigation = List.unmodifiable(navigation),
       publications = List.unmodifiable(publications),
       groups = List.unmodifiable(groups),
       facets = List.unmodifiable(facets);

  final Uri uri;
  final String title;
  final int? currentPage;
  final int? totalItems;
  final int? pageCount;
  final List<OpdsLink> links;
  final List<OpdsLink> navigation;
  final List<OpdsPublication> publications;
  final List<OpdsGroup> groups;
  final List<OpdsGroup> facets;

  static int? _pageFor(int? item, int? size) {
    if (item == null || item <= 0 || size == null || size <= 0) {
      return null;
    }
    return (item - 1) ~/ size + 1;
  }

  late final bool hasBooks = publications.isNotEmpty || groups.any((group) => group.publications.isNotEmpty);

  late final bool hasCovers =
      publications.any((book) => book.images.isNotEmpty) ||
      groups.any((group) => group.publications.any((book) => book.images.isNotEmpty));

  OpdsLink? _link(String rel) {
    for (final link in links) {
      if (link.hasRel(rel)) {
        return link;
      }
    }

    return null;
  }

  OpdsLink? get searchLink {
    for (final link in links.where((link) => link.hasRel('search'))) {
      final mime = link.type?.split(';').first.trim().toLowerCase();

      if (mime == 'application/opensearchdescription+xml') {
        return link;
      }

      if ((mime == null || mime.isEmpty || mime == 'application/opds+json' || mime == 'application/atom+xml') &&
          RegExp(r'\{[^}]*\b(query|searchTerms)\b').hasMatch(link.template)) {
        return link;
      }
    }

    return null;
  }

  OpdsLink? get nextLink => _link('next');
  OpdsLink? get previousLink => _link('previous') ?? _link('prev');
}

/// Convert catalog markup to readable text, retaining paragraph and line breaks.
String opdsPlainText(String input) {
  var text = input.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final hasMarkup = RegExp(r'</?[a-zA-Z][\w:.-]*(?:\s[^>]*|/?)>').hasMatch(text);

  text = text
      .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
      .replaceAll(
        RegExp(r'<(?:[\w.-]+:)?(script|style)\b[^>]*>[\s\S]*?</(?:[\w.-]+:)?\1\s*>', caseSensitive: false),
        '',
      );

  if (hasMarkup) {
    // Indentation and wrapped source lines are not visual paragraph breaks.
    text = text.replaceAll(RegExp(r'\s+'), ' ');

    text = text.replaceAllMapped(RegExp(r'<(/?)(?:[\w.-]+:)?([a-zA-Z][\w.-]*)\b[^>]*>', caseSensitive: false), (match) {
      final closing = match[1] == '/';
      final tag = match[2]!.toLowerCase();

      if (tag == 'br') {
        return '\n';
      }

      if ({
        'p',
        'div',
        'section',
        'article',
        'header',
        'footer',
        'aside',
        'blockquote',
        'h1',
        'h2',
        'h3',
        'h4',
        'h5',
        'h6',
        'pre',
        'ul',
        'ol',
        'dl',
        'table',
        'hr',
      }.contains(tag)) {
        return '\n\n';
      }

      if ({'li', 'dt', 'dd', 'tr'}.contains(tag)) {
        return closing ? '\n' : '';
      }

      if (tag == 'td' || tag == 'th') {
        return closing ? ' ' : '';
      }

      return '';
    });
  }

  text = text.replaceAllMapped(RegExp(r'&(#x[\da-fA-F]+|#\d+|amp|lt|gt|quot|apos|nbsp);'), (match) {
    const named = {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'nbsp': ' '};
    final entity = match[1]!;

    if (named.containsKey(entity)) {
      return named[entity]!;
    }

    final code = entity.startsWith('#x')
        ? int.tryParse(entity.substring(2), radix: 16)
        : int.tryParse(entity.substring(1));

    return code != null && code >= 0 && code <= 0x10ffff ? String.fromCharCode(code) : match[0]!;
  });

  return text
      .replaceAll(RegExp(r'[^\S\n]+'), ' ')
      .replaceAll(RegExp(r' *\n *'), '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

String? opdsIsbn(String? identifier) {
  if (identifier == null) {
    return null;
  }

  final normalized = identifier
      .replaceFirst(RegExp(r'^(?:urn:)?isbn:', caseSensitive: false), '')
      .replaceAll(RegExp(r'[\s-]'), '');

  return RegExp(r'^(?:\d{13}|\d{9}[\dXx])$').hasMatch(normalized) ? normalized.toUpperCase() : null;
}
