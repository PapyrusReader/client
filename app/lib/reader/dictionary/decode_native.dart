import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:papyrus/reader/dictionary/offline_dictionary.dart';
import 'package:papyrus/reader/dictionary/storage_io.dart';
import 'package:papyrus/reader/dictionary/wiktionary.dart';
import 'package:papyrus/reader/dictionary/wordnet.dart';

// Only a path and catalog metadata cross into the isolate, even during installation.
Future<OfflineDictionary> openDictionary(String filename, String digest, String? language) async {
  final file = await dictionaryFile(filename);
  return compute(_read, (file.path, digest, language), debugLabel: 'dictionary-open');
}

Future<OfflineDictionary> _read((String, String, String?) archive) async {
  final (path, digest, language) = archive;
  final bytes = File(path).readAsBytesSync();

  if (sha256.convert(bytes).toString() != digest) {
    throw const FormatException('Invalid dictionary download.');
  }

  if (language != null) {
    return Wiktionary.open(bytes, language);
  }

  return WordNet(bytes);
}

Future<OfflineDictionary> installDictionary(
  String filename,
  String digest,
  String? language,
  int size,
  Stream<List<int>> chunks,
) async {
  final file = await dictionaryFile(filename);
  final temporary = File('${file.path}.part');

  try {
    final sink = temporary.openWrite();

    try {
      await sink.addStream(chunks);
    } finally {
      await sink.close();
    }

    final dictionary = await compute(_read, (temporary.path, digest, language), debugLabel: 'dictionary-install');
    await temporary.rename(file.path);
    return dictionary;
  } finally {
    if (await temporary.exists()) {
      await temporary.delete();
    }
  }
}
