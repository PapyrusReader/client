import 'dart:convert';

import 'opds_feed_controls.dart';
import 'opds_filters.dart';
import 'opds_models.dart';

/// Route extras disappear on web reload. Keep the choices in selection order
/// and resolve them against advertised links, without serializing whole feeds.
extension OpdsFilterRoute on OpdsFilters {
  String? get criteria {
    if (selected.isEmpty && sort == null) {
      return null;
    }

    return jsonEncode({
      'from': (searchUri ?? base.uri).toString(),
      'choices': {for (final entry in selected.entries) entry.key: entry.value.values.toList()},
      'sort': ?sort,
      if (targets?.length == 1 && previous.isEmpty) 'direct': true,
      if (previous.isNotEmpty) 'steps': previous.length,
    });
  }

  static Future<OpdsFilters> restore(
    String encoded,
    Uri target,
    Future<OpdsFeed> Function(Uri) fetch,
  ) async {
    final data = jsonDecode(encoded);
    if (data is! Map || data['from'] is! String || data['choices'] is! Map) {
      throw const OpdsFilterUnavailable();
    }

    final root = validateOpdsUri(Uri.parse(data['from'] as String));
    final steps = data['steps'] ?? 0;
    final sort = data['sort'];
    if (steps is! int || steps < 0 || steps > 64 || (sort != null && sort is! String)) {
      throw const OpdsFilterUnavailable();
    }

    // Bound the work a shared URL can trigger and reuse earlier branches.
    final pages = <Uri, Future<OpdsFeed>>{};
    Future<OpdsFeed> read(Uri uri, bool _) => pages.putIfAbsent(uri, () {
      if (pages.length >= 64) {
        throw const OpdsFilterUnavailable();
      }
      return fetch(uri);
    });

    final base = await read(root, true);
    var filters = OpdsFilters(base);
    var branches = 1;
    for (final entry in (data['choices'] as Map).entries) {
      final values = entry.value;
      if (values is! List || values.isEmpty || !values.every((value) => value is String)) {
        throw const OpdsFilterUnavailable();
      }

      branches *= values.length;
      if (branches > 64) {
        throw const OpdsFilterUnavailable();
      }
      final feed = filters.combine(await filters.load(read));
      final group = feed.filters.where((group) => group.title == entry.key).firstOrNull;
      if (group == null) {
        throw const OpdsFilterUnavailable();
      }
      filters = filters.change(group, values.cast<String>().toSet());
    }

    filters = OpdsFilters(base, selected: filters.selected, sort: sort as String?);
    if (data['direct'] == true) {
      // A single source already has a stable, possibly paginated, feed URL.
      return OpdsFilters(base, selected: filters.selected, sort: filters.sort, targets: [target]);
    }

    for (var index = 0; index < steps; index++) {
      final sources = await filters.load(read);
      final next = filters.combine(sources).nextLink;
      if (next == null) {
        throw const OpdsFilterUnavailable();
      }
      filters = filters.page(sources, next.uri);
    }
    return filters;
  }
}
