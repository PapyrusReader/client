import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

abstract interface class OpdsSecretStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureOpdsSecretStorage implements OpdsSecretStorage {
  const SecureOpdsSecretStorage();
  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// A default that has never been edited has no stored credentials.
class BuiltInCatalog extends OpdsCatalog {
  BuiltInCatalog._(String id, String name, String url) : super(id: 'builtin-$id', name: name, uri: Uri.parse(url));

  static final defaults = List<BuiltInCatalog>.unmodifiable([
    BuiltInCatalog._('gutenberg', 'Project Gutenberg', 'https://www.gutenberg.org/ebooks.opds/'),
    BuiltInCatalog._('ebooksgratuits', 'Ebooks libres et gratuits', 'https://www.ebooksgratuits.com/opds/'),
    BuiltInCatalog._('unglue', 'Unglue.it', 'https://unglue.it/api/opds/'),
    BuiltInCatalog._('emend', 'Modern Classics', 'https://emend.press/opds.atom'),
    BuiltInCatalog._('margin', 'Margin Free Classics', 'https://marginpaper.com/opds.xml'),
    BuiltInCatalog._(
      'wikisource-en',
      'English Wikisource',
      'https://ws-export.wmcloud.org/opds/en/Ready_for_export.xml',
    ),
    BuiltInCatalog._('ebook-au', 'Australian Books', 'https://e-book.au/opds.xml'),
    BuiltInCatalog._('common-weal-press', 'Common Weal Press', 'https://commonwealpress.org/opds.xml'),
    BuiltInCatalog._('anarchist-library', 'The Anarchist Library', 'https://theanarchistlibrary.org/opds'),
  ]);

  bool _matches(Uri other) {
    String key(Uri uri) =>
        uri.removeFragment().toString().replaceFirst('https://www.', 'https://').replaceFirst(RegExp(r'/$'), '');

    final saved = key(other);
    return key(uri) == saved || (id == 'builtin-emend' && saved == 'https://emend.press/opds.xml');
  }
}

class _CatalogList {
  _CatalogList(this.saved, this.removed);
  final List<OpdsCatalog> saved;
  final Set<String> removed;
  static final _defaults = {for (final source in BuiltInCatalog.defaults) source.id: source};

  List<OpdsCatalog> available() {
    final byId = {for (final catalog in saved) catalog.id: catalog};

    return [
      for (final catalog in saved)
        if (!_defaults.containsKey(catalog.id)) catalog,
      for (final source in _defaults.values)
        if (byId.containsKey(source.id))
          byId[source.id]!
        else if (!removed.contains(source.id) && !saved.any((catalog) => source._matches(catalog.uri)))
          source,
    ]..sort((left, right) {
      final order = left.name.toLowerCase().compareTo(right.name.toLowerCase());
      return order != 0 ? order : left.id.compareTo(right.id);
    });
  }

  OpdsCatalog? upsert(OpdsCatalog catalog) {
    final index = saved.indexWhere((item) => item.id == catalog.id);
    if (index < 0) {
      saved.add(catalog);
      return null;
    }

    final previous = saved[index];
    if (previous.uri != catalog.uri) {
      _hideMatchingDefaults(previous.uri);
    }
    saved[index] = catalog;
    return previous;
  }

  void remove(String id) {
    final index = saved.indexWhere((item) => item.id == id);
    if (index >= 0) {
      _hideMatchingDefaults(saved.removeAt(index).uri);
    }
    if (_defaults.containsKey(id)) {
      removed.add(id);
    }
  }

  // An existing saved URL can stand in for a default. Keep it hidden when
  // that saved catalog is removed or pointed elsewhere.
  void _hideMatchingDefaults(Uri uri) {
    for (final source in _defaults.values) {
      if (source._matches(uri)) {
        removed.add(source.id);
      }
    }
  }

  String encode() {
    final items = saved.map((item) => item.toJson()).toList();
    return jsonEncode(removed.isEmpty ? items : {'catalogs': items, 'removed': removed.toList()});
  }
}

class OpdsCatalogStore {
  OpdsCatalogStore(this._prefs, {OpdsSecretStorage? secrets}) : _secrets = secrets ?? const SecureOpdsSecretStorage();
  final SharedPreferences _prefs;
  final OpdsSecretStorage _secrets;
  Future<void> _pending = Future.value();
  String _key(String scope) => 'papyrus.opds.catalogs.${Uri.encodeComponent(scope)}';
  String _secretKey(String scope, String id) => '${_key(scope)}.${Uri.encodeComponent(id)}.credentials';
  String _viewKey(String scope, String id) => '${_key(scope)}/view/${Uri.encodeComponent(id)}';

  LibraryViewMode? viewMode(String scope, String id) => switch (_prefs.get(_viewKey(scope, id))) {
    'grid' => LibraryViewMode.grid,
    'list' => LibraryViewMode.list,
    _ => null,
  };

  Future<bool> setViewMode(String scope, String id, LibraryViewMode? mode) async {
    final key = _viewKey(scope, id);

    try {
      return mode == null ? await _prefs.remove(key) : await _prefs.setString(key, mode.name);
    } catch (_) {
      // The layout is optional. Its storage must not block browsing or catalog removal.
      return false;
    }
  }

  List<OpdsCatalog> load(String scope) => _read(scope).saved;

  List<OpdsCatalog> available(String scope) => _read(scope).available();

  _CatalogList _read(String scope) {
    final raw = _prefs.getString(_key(scope));
    if (raw == null) {
      return _CatalogList([], {});
    }

    try {
      final data = jsonDecode(raw);
      final items = data is List ? data : data['catalogs'] as List;
      final removed = data is List ? <String>{} : (data['removed'] as List).cast<String>().toSet();
      return _CatalogList(
        items.map((item) => OpdsCatalog.fromJson(Map<String, dynamic>.from(item as Map))).toList(),
        removed,
      );
    } catch (_) {
      throw const OpdsException('Saved catalogs could not be read.');
    }
  }

  Future<OpdsCredentials?> credentials(String scope, String id, {String? expectedOrigin}) async {
    final raw = await _secrets.read(_secretKey(scope, id));

    if (raw == null) {
      return null;
    }

    final data = jsonDecode(raw) as Map<String, dynamic>;
    final catalogs = load(scope);
    final index = catalogs.indexWhere((entry) => entry.id == id);

    if (index < 0 ||
        data['origin'] != catalogs[index].uri.origin ||
        (expectedOrigin != null && data['origin'] != expectedOrigin)) {
      return null;
    }

    return OpdsCredentials(username: data['username'] as String, password: data['password'] as String);
  }

  Future<void> _serialize(Future<void> Function() operation) {
    final result = _pending.then((_) => operation());
    _pending = result.then((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> clearScope(String scope) => _serialize(() async {
    for (final catalog in load(scope)) {
      await _secrets.delete(_secretKey(scope, catalog.id));
    }

    final prefix = '${_key(scope)}/view/';

    for (final key in _prefs.getKeys().where((key) => key.startsWith(prefix))) {
      if (!await _prefs.remove(key)) {
        throw const OpdsException('Could not remove saved catalog layouts.');
      }
    }

    if (!await _prefs.remove(_key(scope))) {
      throw const OpdsException('Could not remove saved catalogs.');
    }
  });

  /// Omitted credentials preserve the existing secret unless the origin changes.
  Future<void> save(String scope, OpdsCatalog catalog, {OpdsCredentials? credentials, bool clearCredentials = false}) =>
      _serialize(() async {
        validateOpdsUri(catalog.uri);

        if (catalog.name.trim().isEmpty || catalog.id.isEmpty) {
          throw const OpdsException('Enter a catalog name.');
        }

        final catalogKey = _key(scope);
        final oldCatalogs = _prefs.getString(catalogKey);
        final list = _read(scope);
        final previous = list.upsert(catalog);
        final originChanged = previous != null && previous.uri.origin != catalog.uri.origin;
        final key = _secretKey(scope, catalog.id);
        final oldSecret = await _secrets.read(key);

        try {
          if (credentials != null) {
            await _secrets.write(
              key,
              jsonEncode({
                'origin': catalog.uri.origin,
                'username': credentials.username,
                'password': credentials.password,
              }),
            );
          } else if (clearCredentials || originChanged) {
            await _secrets.delete(key);
          }

          if (!await _prefs.setString(catalogKey, list.encode())) {
            throw const OpdsException('Could not save this catalog.');
          }
        } catch (_) {
          await _restore(catalogKey, oldCatalogs, key, oldSecret);
          rethrow;
        }
      });

  Future<void> remove(String scope, String id) => _serialize(() async {
    final catalogKey = _key(scope);
    final oldCatalogs = _prefs.getString(catalogKey);
    final list = _read(scope)..remove(id);
    final key = _secretKey(scope, id);
    final oldSecret = await _secrets.read(key);

    try {
      await _secrets.delete(key);

      if (!await _prefs.setString(catalogKey, list.encode())) {
        throw const OpdsException('Could not delete this catalog.');
      }
    } catch (_) {
      await _restore(catalogKey, oldCatalogs, key, oldSecret);
      rethrow;
    }

    await setViewMode(scope, id, null);
  });

  Future<void> _restore(String catalogKey, String? oldCatalogs, String secretKey, String? oldSecret) async {
    try {
      // SharedPreferences changes its cache before the backend completes. These
      // calls restore the cache even if the compensating backend write fails.
      if (oldCatalogs == null) {
        await _prefs.remove(catalogKey);
      } else {
        await _prefs.setString(catalogKey, oldCatalogs);
      }
    } catch (_) {
      // Still attempt secret restoration and preserve the original failure.
    }

    try {
      if (oldSecret == null) {
        await _secrets.delete(secretKey);
      } else {
        await _secrets.write(secretKey, oldSecret);
      }
    } catch (_) {
      // Compensation is best effort; origin binding rejects any stale secret.
    }
  }
}
