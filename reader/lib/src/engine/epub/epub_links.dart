bool isExternalEpubLink(Uri uri) {
  final web =
      uri.isScheme('https') && uri.host.isNotEmpty && uri.userInfo.isEmpty;
  final email =
      uri.isScheme('mailto') && !uri.hasAuthority && uri.path.isNotEmpty;
  return web || email;
}

/// Manifest paths and links share the same package-relative URI space.
final class EpubLinks {
  EpubLinks(List<String> paths) {
    for (final href in paths) {
      final uri = Uri.tryParse(href);
      final path = uri == null ? null : _canonicalPath(uri);
      if (path != null) {
        _indices.putIfAbsent(path, () => _paths.length);
      }

      _paths.add(path);
    }
  }

  final _paths = <Uri?>[];
  final _indices = <Uri, int>{};

  bool _relative(Uri uri) =>
      !uri.hasScheme && !uri.hasAuthority && !uri.hasAbsolutePath;

  // Normalize percent-encoded punctuation while keeping %2F inside a segment.
  Uri? _canonicalPath(Uri uri) {
    if (!_relative(uri) || uri.path.isEmpty) {
      return null;
    }

    try {
      return Uri(pathSegments: uri.pathSegments);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  int? _destination(int current, Uri link) {
    if (!_relative(link)) {
      return null;
    }

    if (link.path.isEmpty) {
      return link.fragment.isEmpty ? null : current;
    }

    final base = _paths.elementAtOrNull(current);

    if (base == null) {
      return null;
    }

    final path = _canonicalPath(base.resolveUri(link));
    return path == base ? current : _indices[path];
  }

  ({int spine, String? anchor})? resolve(int current, Uri link) {
    final spine = _destination(current, link);

    if (spine == null) {
      return null;
    }

    try {
      final anchor = link.fragment.isEmpty
          ? null
          : Uri.decodeComponent(link.fragment);
      return (spine: spine, anchor: anchor);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }
}
