/// Resolve a CSS resource against the stylesheet or inline style's chapter.
String? epubAssetPath(String base, String source) {
  final uri = Uri.tryParse(source);

  if (uri == null || uri.path.isEmpty) {
    return null;
  }

  if (uri.hasScheme || uri.hasAuthority) {
    return null;
  }

  try {
    final path = Uri.parse(base).resolveUri(uri).path;
    final decoded = Uri.decodeComponent(path);

    if (decoded.startsWith('/') || decoded.split('/').contains('..')) {
      return null;
    }

    return path;
  } on FormatException {
    return null;
  }
}
