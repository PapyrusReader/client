import 'dart:convert';

import 'package:papyrus/data/library_view_lock_stub.dart'
    if (dart.library.js_interop) 'package:papyrus/data/library_view_lock_web.dart';
import 'package:papyrus/models/collection_grid_size.dart';
import 'package:papyrus/models/library_view.dart';
import 'package:papyrus/models/shelves_view.dart';
import 'package:papyrus/providers/enums/library_view_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef LibraryLayout = ({LibraryViewMode mode, double coverWidth});
typedef LibraryViewSession<T extends CollectionView> = ({
  T? current,
  String? activeName,
  LibraryLayout? layoutBeforeView,
  Map<String, T> saved,
});

class LibraryViewStore extends CollectionViewStore<LibraryView> {
  LibraryViewStore(SharedPreferences prefs) : super._(_ViewStorage(prefs), '', LibraryView.fromJson);

  LibraryViewStore._shelf(_ViewStorage storage, String shelfId)
    : super._(storage, '/shelf/${Uri.encodeComponent(shelfId)}', LibraryView.fromShelfJson);

  late final shelves = CollectionViewStore<ShelvesView>._(_storage, '/shelves', ShelvesView.fromJson);

  LibraryViewStore forShelf(String shelfId) => LibraryViewStore._shelf(_storage, shelfId);
}

// Keep one write queue per library so a page reopened during a save sees pending edits.
class _ViewStorage {
  _ViewStorage(this.prefs);

  final SharedPreferences prefs;
  final pending = <String, String?>{};
  Future<void> writes = Future.value();

  String key(String scope) => 'papyrus.books.views.v1.${Uri.encodeComponent(scope)}';
}

class CollectionViewStore<T extends CollectionView> {
  CollectionViewStore._(this._storage, this._path, this._fromJson);

  final _ViewStorage _storage;
  final String _path;
  final T Function(Map<String, dynamic>) _fromJson;

  SharedPreferences get _prefs => _storage.prefs;
  Map<String, String?> get _pending => _storage.pending;

  String _key(String scope) => '${_storage.key(scope)}$_path';

  String _nameKey(String base, String name) => '$base/named/${Uri.encodeComponent(name.toLowerCase())}';

  Map<String, dynamic>? _decodeJson(Object? raw) {
    try {
      return raw is String ? jsonDecode(raw) as Map<String, dynamic>? : null;
    } catch (_) {
      return null;
    }
  }

  T? _decodeView(Object? value) {
    try {
      return _fromJson(value as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  LibraryLayout? _decodeLayout(Object? value) {
    if (value case {'mode': String name, 'coverWidth': num width}) {
      final mode = LibraryViewMode.values.asNameMap()[name];

      if (mode != null) {
        return (mode: mode, coverWidth: CollectionGridSize.normalize(width.toDouble()));
      }
    }

    return null;
  }

  LibraryViewSession<T> read(String scope) => _read(scope, _pending);

  LibraryViewSession<T> _read(String scope, Map<String, String?> pending) {
    Map<String, dynamic>? readJson(String key) =>
        _decodeJson(pending.containsKey(key) ? pending[key] : _prefs.get(key));
    final base = _key(scope);
    final legacy = readJson(base);
    final session = readJson('$base/current') ?? legacy;
    final current = _decodeView(session?['current']);
    final saved = <String, T>{};
    final legacyViews = legacy?['saved'];

    if (legacyViews is Map<String, dynamic>) {
      for (final entry in legacyViews.entries) {
        final key = _nameKey(base, entry.key);

        if (pending.containsKey(key) || _prefs.containsKey(key)) {
          continue;
        }

        final view = _decodeView(entry.value);
        if (view != null) {
          saved[entry.key] = view;
        }
      }
    }

    for (final key in {..._prefs.getKeys(), ...pending.keys}) {
      if (key.startsWith('$base/named/')) {
        final record = readJson(key);
        final name = record?['name'];
        final view = _decodeView(record?['view']);

        if (name is String && view != null) {
          saved[name] = view;
        }
      }
    }

    final active = session?['activeName'];
    final activeName = active is String && current != null && saved[active] == current ? active : null;

    return (
      current: current,
      activeName: activeName,
      layoutBeforeView: activeName == null ? null : _decodeLayout(session?['layoutBeforeView']),
      saved: saved,
    );
  }

  Future<void> write(
    String scope, {
    required T current,
    required String? activeName,
    LibraryLayout? layoutBeforeView,
    MapEntry<String, T>? saved,
    MapEntry<String, T>? previous,
  }) {
    final base = _key(scope);
    final changes = <String, String?>{};

    // Keep each named view in its own preference. Other browser tabs may have
    // created or updated views since this collection was opened.
    if (saved != null) {
      changes[_nameKey(base, saved.key)] = jsonEncode({'name': saved.key, 'view': saved.value.toJson()});
    }

    final removed = previous?.key;
    if (removed != null && removed.toLowerCase() != saved?.key.toLowerCase()) {
      final legacyViews = _decodeJson(_prefs.get(base))?['saved'];
      final hasLegacy =
          legacyViews is Map<String, dynamic> &&
          legacyViews.keys.any((name) => name.toLowerCase() == removed.toLowerCase());
      // A tombstone hides a deleted view from the older combined preference.
      changes[_nameKey(base, removed)] = hasLegacy ? 'null' : null;
    }

    changes['$base/current'] = jsonEncode({
      'current': current.toJson(),
      'activeName': activeName,
      if (layoutBeforeView != null)
        'layoutBeforeView': {'mode': layoutBeforeView.mode.name, 'coverWidth': layoutBeforeView.coverWidth},
    });

    _pending.addAll(changes);
    final namedChange = saved != null || previous != null;

    Future<void> persist() async {
      if (namedChange) {
        await _prefs.reload();
        final existing = _read(scope, const {}).saved;
        if (previous != null && existing[previous.key] != previous.value) {
          throw StateError('This view has changed in another window.');
        }

        if (saved != null &&
            existing.keys.any((name) => name != previous?.key && name.toLowerCase() == saved.key.toLowerCase())) {
          throw StateError('A view with this name already exists.');
        }
      }

      for (final entry in changes.entries) {
        final value = entry.value;
        final success = value == null ? await _prefs.remove(entry.key) : await _prefs.setString(entry.key, value);
        if (!success) {
          throw StateError('Could not save library views.');
        }
      }
    }

    final write = _storage.writes.then((_) async {
      try {
        if (namedChange) {
          await withLibraryViewLock(_storage.key(scope), persist);
        } else {
          await persist();
        }
      } catch (_) {
        await _prefs.reload();
        rethrow;
      } finally {
        for (final entry in changes.entries) {
          if (identical(_pending[entry.key], entry.value)) {
            _pending.remove(entry.key);
          }
        }
      }
    });

    _storage.writes = write.catchError((Object _) {});
    return write;
  }

  Future<void> clear(String scope) async {
    await _storage.writes;
    final base = _key(scope);
    await withLibraryViewLock(_storage.key(scope), () async {
      await _prefs.reload();
      for (final key in _prefs.getKeys().where((key) => key == base || key.startsWith('$base/'))) {
        if (!await _prefs.remove(key)) {
          throw StateError('Could not clear library views.');
        }
      }
    });
  }
}
