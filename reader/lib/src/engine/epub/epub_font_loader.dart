import 'dart:typed_data';
import 'dart:ui' as ui;

import 'worker/epub_worker.dart';

/// Paths are scoped to one open book. Only content-addressed family aliases
/// are shared, since Flutter registers dynamic fonts for the engine lifetime.
final class EpubFontLoader {
  EpubFontLoader(this._worker);

  final EpubWorker _worker;
  final _paths = <String, Future<String?>>{};
  bool _closed = false;

  static final _registered = <String, Future<String?>>{};
  static int _remainingBytes = 64 * 1024 * 1024;

  void dispose() {
    _closed = true;
    _paths.clear();
  }

  Future<List<String?>> resolve(
    List<Object?> slots,
    bool Function() cancelled,
  ) async {
    final families = <String?>[];

    for (final sources in slots) {
      String? family;

      for (final path in (sources as List).cast<String>()) {
        if (_closed || cancelled()) {
          return const [];
        }

        if (_paths.length >= 32 && !_paths.containsKey(path)) {
          continue;
        }

        family = await _paths.putIfAbsent(path, () => _load(path));

        if (family != null) {
          break;
        }
      }

      families.add(family);
    }

    return families;
  }

  Future<String?> _load(String path) async {
    try {
      final result = await _worker.request('font', path);

      if (_closed) {
        return null;
      }

      if (result case {
        'bytes': final Uint8List bytes,
        'family': final String family,
      }) {
        final registered = _registered[family];

        if (registered != null) {
          return await registered;
        }

        if (bytes.length > _remainingBytes || _registered.length >= 128) {
          return null;
        }

        _remainingBytes -= bytes.length;
        final registration = ui
            .loadFontFromList(bytes, fontFamily: family)
            .then((_) => family);
        _registered[family] = registration;
        return await registration;
      }
    } catch (_) {
      // A damaged or unsupported font must never block reading the chapter.
    }

    return null;
  }
}
