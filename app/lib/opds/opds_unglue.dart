import 'opds_models.dart';

/// Unglue.it documents title search at https://unglue.it/api/help but
/// omits the search link from its Atom feeds.
abstract final class Unglue {
  static const _catalog = 'https://unglue.it/api/opds/';
  static const _titles = '${_catalog}s.';

  static OpdsLink? searchLink(Uri feed) {
    if (!feed.toString().startsWith(_catalog)) {
      return null;
    }

    return OpdsLink(
      uri: Uri.parse('$_titles{searchTerms}/'),
      type: 'application/atom+xml',
      rels: const ['search'],
      templated: true,
    );
  }

  static bool isTitleSearch(Uri uri) => uri.toString().startsWith(_titles);
}
