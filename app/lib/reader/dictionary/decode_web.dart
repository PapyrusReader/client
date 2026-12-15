import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:papyrus/media/book_file_hash_web.dart';
import 'package:papyrus/reader/dictionary/offline_dictionary.dart';
import 'package:papyrus/reader/dictionary/storage_web.dart' as storage;
import 'package:papyrus/reader/dictionary/wiktionary.dart';
import 'package:papyrus/reader/dictionary/wordnet.dart';
import 'package:web/web.dart' as web;

Future<OfflineDictionary> openDictionary(String filename, String digest, String? language) async =>
    _decode(await storage.read(filename), digest, language, transfer: true);

Future<OfflineDictionary> installDictionary(
  String filename,
  String digest,
  String? language,
  int size,
  Stream<List<int>> chunks,
) async {
  final bytes = Uint8List(size);
  var offset = 0;

  await for (final chunk in chunks) {
    bytes.setRange(offset, offset + chunk.length, chunk);
    offset += chunk.length;
  }

  final dictionary = await _decode(bytes, digest, language);
  await storage.save(filename, bytes);
  return dictionary;
}

// Flutter compute runs on the browser's UI thread. Use the book worker's
// ZIP reader and transfer the expanded data files without copying them.
Future<OfflineDictionary> _decode(Uint8List bytes, String digest, String? language, {bool transfer = false}) async {
  if (await hashBookFile(bytes) != digest) {
    throw const FormatException('Invalid dictionary download.');
  }

  if (language != null) {
    return Wiktionary.open(bytes, language);
  }

  final worker = web.Worker('book_worker.js?v=3'.toJS);
  final result = Completer<JSObject>();

  try {
    worker.onmessage = ((web.MessageEvent event) {
      final message = event.data as JSObject;

      if ((message['type'] as JSString).toDart == 'success') {
        result.complete(message['files'] as JSObject);
      } else {
        result.completeError(const FormatException('Could not unpack dictionary.'));
      }
    }).toJS;

    worker.onerror = ((web.Event _) {
      if (!result.isCompleted) {
        result.completeError(StateError('Dictionary worker failed.'));
      }
    }).toJS;

    // A cached read can transfer ownership. A fresh download still needs
    // its original bytes to populate the offline cache after verification.
    final request = JSObject();
    final data = bytes.toJS;
    request['type'] = 'unpackDictionary'.toJS;
    request['fileData'] = data;

    if (transfer) {
      worker.postMessage(request, [data['buffer'] as JSArrayBuffer].toJS);
    } else {
      worker.postMessage(request);
    }

    final files = await result.future.timeout(const Duration(seconds: 30));

    return WordNet.fromFiles(
      readText: (file) => (files[file] as JSString).toDart,
      readBytes: (file) => (files[file] as JSUint8Array).toDart,
    );
  } finally {
    worker.terminate();
  }
}
