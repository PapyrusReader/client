import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:papyrus/reader/dictionary/decode_native.dart'
    if (dart.library.js_interop) 'package:papyrus/reader/dictionary/decode_web.dart';
import 'package:papyrus/reader/dictionary/dictionary_licenses.dart';
import 'package:papyrus/reader/dictionary/offline_dictionary.dart';
import 'package:papyrus/reader/dictionary/storage_io.dart'
    if (dart.library.js_interop) 'package:papyrus/reader/dictionary/storage_web.dart'
    as storage;
import 'package:papyrus/utils/book_language.dart';

/// Public dictionary data is shared on this device. No queries or reading history are stored.
class ReaderDictionary {
  ReaderDictionary()
    : _code = null,
      _size = 10775600,
      _digest = 'cbda5ea6eef7f36a97a43d4a75f85e07fccbb4f23657d27b4ccbc93e2646ab59';

  ReaderDictionary._wiktionary(this._code, this._size, this._digest);

  static final available = List<ReaderDictionary>.unmodifiable([
    ReaderDictionary(),
    ReaderDictionary._wiktionary('fr', 80556253, '289a67566610f5d633f16d6adb25f87e51b856ef5c0e503d18a80ebfe6880ecb'),
    ReaderDictionary._wiktionary('pl', 24610065, '24d95e2227d9593edf0ee2638be97444f0309d18378690e02beb6377d808c283'),
  ]);

  static const _revision = '5b99342dc0c3e05f1efb7ea1d6c78004a600096d';
  final String? _code;
  final int _size;
  final String _digest;

  String get _filename => _code == null ? 'wordnet-3.0.zip' : 'wty-$_code-$_code.zip';
  Uri get _url => _code == null
      ? Uri.https('raw.githubusercontent.com', '/nltk/nltk_data/gh-pages/packages/corpora/wordnet.zip')
      : Uri.https(
          'huggingface.co',
          '/datasets/daxida/wty-release/resolve/$_revision/latest/dict/$_code/$_code/mdict/$_filename',
        );

  String get language => switch (_code) {
    'fr' => 'French',
    'pl' => 'Polish',
    _ => 'English',
  };
  String get source => _code == null ? 'WordNet 3.0' : 'Wiktionary';
  String get license => _code == null ? wordNetLicense : wiktionaryLicense(_code);
  String get downloadSize => '${(_size / 1000000).toStringAsFixed(1)} MB';

  static ReaderDictionary? forLanguage(String? language, {List<ReaderDictionary>? dictionaries}) {
    final primary = normalizeBookLanguage(language?.split(RegExp('[-_]')).first);
    final code = switch (primary) {
      'français' => 'fr',
      'polski' => 'pl',
      _ => primary,
    };

    for (final entry in dictionaries ?? available) {
      if (normalizeBookLanguage(entry.language) == code) {
        return entry;
      }
    }

    return null;
  }

  static Future<ReaderDictionary?> firstInstalled(List<ReaderDictionary> dictionaries) async {
    for (final entry in dictionaries) {
      try {
        if (entry.progress.value == null && await entry.checkInstallation()) {
          return entry;
        }
      } catch (_) {
        // A storage error in one dictionary should not hide the others.
      }
    }

    return null;
  }

  Future<OfflineDictionary>? _download;
  Future<OfflineDictionary>? _loaded;
  final progress = ValueNotifier<double?>(null);

  // The Reading screen starts this local check. Opening the list never waits for it.
  Future<bool>? _check;
  bool? _installed;
  bool? get lastKnownInstalled => _installed;

  Future<bool> checkInstallation() => _check ??= _readInstallation().whenComplete(() => _check = null);

  Future<bool> _readInstallation() async {
    final result = await installed();
    _installed = result;
    return result;
  }

  Future<bool> installed() async {
    if (_download != null) {
      await _download;
    }

    if (_loaded != null && _installed == true) {
      return true;
    }

    return storage.installed(_filename);
  }

  Future<void> install() async {
    final download = _download ??= _install().whenComplete(() {
      _download = null;
      progress.value = null;
    });
    _loaded = download;

    try {
      await download;
      _installed = true;
    } catch (_) {
      if (identical(_loaded, download)) {
        release();
      }

      rethrow;
    }
  }

  Future<OfflineDictionary> _install() async {
    progress.value = 0;
    final client = http.Client();

    try {
      final response = await client.send(http.Request('GET', _url)).timeout(const Duration(seconds: 20));

      if (response.statusCode != 200) {
        throw const FormatException('Dictionary unavailable.');
      }

      if (response.contentLength != null && response.contentLength != _size) {
        throw const FormatException('Unexpected dictionary size.');
      }

      return await installDictionary(_filename, _digest, _code, _size, _trackDownload(response.stream));
    } finally {
      client.close();
    }
  }

  Stream<List<int>> _trackDownload(Stream<List<int>> stream) async* {
    var received = 0;
    final refresh = Stopwatch()..start();

    await for (final chunk in stream.timeout(const Duration(seconds: 20))) {
      received += chunk.length;

      if (received > _size) {
        throw const FormatException('Unexpected dictionary size.');
      }

      yield chunk;

      if (refresh.elapsedMilliseconds >= 50) {
        progress.value = received / _size;
        refresh.reset();
      }
    }

    if (received != _size) {
      throw const FormatException('Incomplete dictionary download.');
    }

    progress.value = 1;
  }

  Future<List<Meaning>> lookup(String word) async => (await load()).lookup(word);

  Future<OfflineDictionary> load() => _loaded ??= _open();

  Future<OfflineDictionary> _open() async {
    try {
      return await openDictionary(_filename, _digest, _code);
    } catch (_) {
      _loaded = null;
      rethrow;
    }
  }

  void release() => _loaded = null;

  Future<void> remove() async {
    await storage.remove(_filename);
    _installed = false;
    release();
  }
}
