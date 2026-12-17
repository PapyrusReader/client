import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

// Keep downloads separate from the versioned application shell cache.
Future<web.Cache> _cache() => web.window.caches.open('papyrus-dictionaries').toDart;
JSString _key(String filename) => '/dictionaries/$filename'.toJS;

Future<bool> installed(String filename) async => await (await _cache()).match(_key(filename)).toDart != null;

Future<Uint8List> read(String filename) async {
  final response = await (await _cache()).match(_key(filename)).toDart;

  if (response == null) {
    throw StateError('Dictionary no longer installed.');
  }

  return (await response.arrayBuffer().toDart).toDart.asUint8List();
}

Future<void> save(String filename, Uint8List bytes) async {
  await (await _cache()).put(_key(filename), web.Response(bytes.toJS)).toDart;
}

Future<void> remove(String filename) async {
  await (await _cache()).delete(_key(filename)).toDart;
}
