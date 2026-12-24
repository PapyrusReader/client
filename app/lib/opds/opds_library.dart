import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/opds/opds_gutenberg.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Captured before import, so its result cannot be attributed to another account.
class OpdsImportIdentity {
  const OpdsImportIdentity(this.scope, this.generation, this.parts, this.sample);
  final String scope;
  final int generation;
  final List<String> parts;
  final bool sample;

  String get key => jsonEncode(parts);
}

typedef _ImportHistory = Map<String, Map<String, dynamic>>;

/// Local provenance, separate from catalog metadata and the library's book model.
class OpdsLibrary extends ChangeNotifier {
  OpdsLibrary(this._prefs, {required DataStore dataStore}) : _dataStore = dataStore {
    _dataStore.addListener(_changed);
  }

  final SharedPreferences _prefs;
  final DataStore _dataStore;
  _ImportHistory _imports = {};
  final Map<String, _ImportHistory> _scopedImports = {};
  _PublicationIndex? _publications;
  String? _scope;
  int _generation = 0;
  bool _disposed = false;
  Future<void> _pending = Future.value();

  String _key(String scope) => 'papyrus.opds.imports.v1.${Uri.encodeComponent(scope)}';

  void setScope(String? scope) {
    if (_scope == scope) {
      return;
    }

    _scope = scope;
    _generation++;
    _imports = scope == null ? {} : _scopedImports.putIfAbsent(scope, () => _read(scope));
    _changed();
  }

  _ImportHistory _read(String scope) {
    final imports = <String, Map<String, dynamic>>{};

    try {
      final raw = _prefs.getString(_key(scope));

      if (raw == null) {
        return imports;
      }

      final decoded = jsonDecode(raw) as Map<String, dynamic>;

      for (final entry in decoded.entries) {
        _restoreImport(imports, entry);
      }
    } catch (_) {
      // Broken optional provenance must not prevent opening the library.
    }

    return imports;
  }

  void _restoreImport(_ImportHistory imports, MapEntry<String, dynamic> entry) {
    try {
      final parts = jsonDecode(entry.key);

      if (parts is! List || parts.length != 4 || parts.any((part) => part is! String)) {
        return;
      }

      final value = Map<String, dynamic>.from(entry.value as Map);

      if (value['book'] is String && value['sample'] is bool) {
        imports[entry.key] = value;
      }
    } catch (_) {
      // Ignore a damaged record without losing unrelated import identities.
    }
  }

  OpdsImportIdentity? capture(OpdsCatalog catalog, OpdsPublication publication, OpdsLink link) {
    final scope = _scope;

    if (scope == null || publication.id.isEmpty) {
      return null;
    }

    return OpdsImportIdentity(scope, _generation, [
      catalog.id,
      catalog.uri.toString(),
      publication.sourceId(link),
      '${link.uri}',
    ], link.isSample);
  }

  bool _isCurrent(int generation) => !_disposed && generation == _generation;

  bool get _ready => !_disposed && _dataStore.isLoaded && _scope != null;

  String? _availableBookId(Map<String, dynamic>? record) {
    final id = record?['book'] as String?;
    return id != null && _dataStore.getBook(id) != null ? id : null;
  }

  String? bookId(OpdsCatalog catalog, OpdsPublication publication, {OpdsLink? link}) {
    if (!_ready || publication.id.isEmpty) {
      return null;
    }

    if (link != null) {
      final identity = capture(catalog, publication, link);
      return _availableBookId(_imports[identity?.key]);
    }

    final index = _publications ??= _PublicationIndex(_imports, _availableBookId);
    return index.lookup(catalog, publication);
  }

  /// The watched library snapshot can lag behind a committed deletion.
  Future<bool> verifyBook(String id) async {
    if (!_ready || _dataStore.getBook(id) == null) {
      return false;
    }

    final generation = _generation;
    final repository = _dataStore.requireBookRepository();
    final book = await repository.getById(id);

    if (!_isCurrent(generation) || !_ready) {
      return false;
    }

    if (!_dataStore.isBookRepositoryCurrent(repository)) {
      return false;
    }

    if (book == null) {
      final scope = _scope!;
      _imports.removeWhere((_, value) => value['book'] == id);
      _changed();
      await _persist(scope, _imports);
      return false;
    }

    return _dataStore.getBook(id) != null;
  }

  Future<void> record(OpdsImportIdentity identity, String bookId) async {
    if (!_isCurrent(identity.generation) || identity.scope != _scope) {
      return;
    }

    _imports[identity.key] = {'book': bookId, 'sample': identity.sample};
    _changed();
    await _persist(identity.scope, _imports);
  }

  /// Credentials or the source URL changed: identifiers may now mean other books.
  Future<void> forgetCatalog(String catalogId, {required String scope}) async {
    final imports = _scopedImports.putIfAbsent(scope, () => _read(scope));
    imports.removeWhere((key, _) => (jsonDecode(key) as List).first == catalogId);

    if (_scope == scope) {
      _generation++;
    }

    _changed();
    await _persist(scope, imports);
  }

  Future<void> _persist(String scope, _ImportHistory imports) {
    final json = jsonEncode(imports);
    // Serialize snapshots, including when an older scope's write is still pending.

    _pending = _pending.then((_) async {
      try {
        await _prefs.setString(_key(scope), json);
      } catch (_) {
        // The imported book remains valid even if optional local metadata cannot save.
      }
    });

    return _pending;
  }

  Future<void> clearScope(String scope) async {
    if (_scope == scope) {
      _generation++;
      _imports = {};
      _publications = null;
    }

    _scopedImports.remove(scope);
    await _pending;

    if (!await _prefs.remove(_key(scope))) {
      throw const OpdsException('Could not remove catalog import history.');
    }

    _changed();
  }

  void _changed() {
    _publications = null;

    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _dataStore.removeListener(_changed);
    super.dispose();
  }
}

typedef _PublicationKey = (String catalog, String root, String id);
typedef _ImportedBook = ({int order, String id});

/// Built once per library snapshot. A work and its editions share a badge,
/// while downloads still use the exact format and link identity.
class _PublicationIndex {
  final _publications = <_PublicationKey, _ImportedBook>{};
  final _works = <_PublicationKey, _ImportedBook>{};

  _PublicationIndex(
    _ImportHistory imports,
    String? Function(Map<String, dynamic>) availableBookId,
  ) {
    for (final (order, entry) in imports.entries.indexed) {
      final id = availableBookId(entry.value);

      if (id == null || entry.value['sample'] == true) {
        continue;
      }

      final parts = (jsonDecode(entry.key) as List).cast<String>();
      _add((parts[0], parts[1], parts[2]), (order: order, id: id));
    }
  }

  void _add(_PublicationKey key, _ImportedBook book) {
    _publications[key] ??= book;
    final (catalog, root, source) = key;
    final number = Gutenberg.editionNumber(source);

    if (number != null) {
      _works[(catalog, root, number)] ??= book;
    }
  }

  String? lookup(OpdsCatalog catalog, OpdsPublication publication) {
    final root = catalog.uri.toString();
    final exact = _publications[(catalog.id, root, publication.id)];
    final number = Gutenberg.workNumber(publication);
    final edition = number == null ? null : _works[(catalog.id, root, number)];

    if (edition == null) {
      return exact?.id;
    }

    return exact == null || edition.order < exact.order ? edition.id : exact.id;
  }
}
