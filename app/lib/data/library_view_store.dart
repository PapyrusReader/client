import 'dart:convert';

import 'package:papyrus/data/library_view_lock_stub.dart'
    if (dart.library.js_interop) 'package:papyrus/data/library_view_lock_web.dart';
import 'package:papyrus/models/library_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef LibraryViewSession = ({LibraryView? current, String? activeName, Map<String, LibraryView> saved});

class LibraryViewStore {
  LibraryViewStore(this._prefs);

  final SharedPreferences _prefs;
  final _pending = <String, String?>{};
  Future<void> _writes = Future.value();

  String _key(String scope) => 'papyrus.books.views.v1.${Uri.encodeComponent(scope)}';

  String _nameKey(String base, String name) => '$base/named/${Uri.encodeComponent(name.toLowerCase())}';

  Map<String, dynamic>? _decodeJson(Object? raw) {
    try {
      return raw is String ? jsonDecode(raw) as Map<String, dynamic>? : null;
    } catch (_) {
      return null;
    }
  }

  LibraryView? _decodeView(Object? value) {
    try {
      return LibraryView.fromJson(value as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  LibraryViewSession read(String scope) => _read(scope, _pending);

  LibraryViewSession _read(String scope, Map<String, String?> pending) {
    Map<String, dynamic>? readJson(String key) =>
        _decodeJson(pending.containsKey(key) ? pending[key] : _prefs.get(key));
    final base = _key(scope);
    final legacy = readJson(base);
    final session = readJson('$base/current') ?? legacy;
    final current = _decodeView(session?['current']);
    final saved = <String, LibraryView>{};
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
    return (current: current, activeName: activeName, saved: saved);
  }

  Future<void> write(
    String scope, {
    required LibraryView current,
    required String? activeName,
    MapEntry<String, LibraryView>? saved,
    MapEntry<String, LibraryView>? previous,
  }) {
    final base = _key(scope);
    final changes = <String, String?>{};

    // Keep each named view in its own preference. Other browser tabs may have
    // created or updated views since this Books page was opened.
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

    changes['$base/current'] = jsonEncode({'current': current.toJson(), 'activeName': activeName});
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

    final write = _writes.then((_) async {
      try {
        if (namedChange) {
          await withLibraryViewLock(base, persist);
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

    _writes = write.catchError((Object _) {});
    return write;
  }

  Future<void> clear(String scope) async {
    await _writes;
    final base = _key(scope);
    await withLibraryViewLock(base, () async {
      await _prefs.reload();
      for (final key in _prefs.getKeys().where((key) => key == base || key.startsWith('$base/'))) {
        if (!await _prefs.remove(key)) {
          throw StateError('Could not clear library views.');
        }
      }
    });
  }
}
