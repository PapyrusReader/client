import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:papyrus/reader/dictionary/offline_dictionary.dart';

/// WordNet 3.0 uses sorted ASCII indexes and byte offsets into its data files.
/// Keep these compact files intact and decode only matching definitions.
class WordNet implements OfflineDictionary {
  factory WordNet(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    Uint8List read(String file) => archive.findFile('wordnet/$file')!.content;

    return WordNet.fromFiles(readText: (file) => utf8.decode(read(file)), readBytes: read);
  }

  WordNet.fromFiles({required String Function(String) readText, required Uint8List Function(String) readBytes}) {
    for (final part in _parts.keys) {
      _indexes[part] = readText('index.$part');
      _data[part] = readBytes('data.$part');
    }

    // Keep exception lines intact so opening a dictionary does not allocate
    // thousands of lists and sets for words the reader may never look up.
    _exceptions = ['', for (final part in _parts.keys) readText('$part.exc'), ''].join('\n');
  }

  static const _parts = {'noun': 'noun', 'verb': 'verb', 'adj': 'adjective', 'adv': 'adverb'};
  final _indexes = <String, String>{};
  final _data = <String, Uint8List>{};
  late final String _exceptions;

  Iterable<String> _forms(String word) sync* {
    yield word;

    final prefix = '\n$word ';
    var match = _exceptions.indexOf(prefix);
    final forms = <String>{};

    while (match >= 0) {
      final start = match + prefix.length;
      final end = _exceptions.indexOf('\n', start);
      forms.addAll(_exceptions.substring(start, end).trim().split(' '));
      match = _exceptions.indexOf(prefix, end);
    }

    yield* forms;

    for (final (ending, replacement) in const [
      ("'s", ''),
      ('ies', 'y'),
      ('es', ''),
      ('s', ''),
      ('ing', ''),
      ('ing', 'e'),
      ('ed', ''),
      ('ed', 'e'),
      ('er', ''),
      ('est', ''),
    ]) {
      if (word.endsWith(ending) && word.length > ending.length + 1) {
        yield word.substring(0, word.length - ending.length) + replacement;
      }
    }
  }

  @override
  List<Meaning> lookup(String word) {
    for (final form in _forms(word.toLowerCase())) {
      final result = <Meaning>[];
      for (final part in _parts.entries) {
        final line = _indexLine(_indexes[part.key]!, form);
        if (line == null) continue;
        final fields = line.split(' ');
        final count = int.parse(fields[2]);
        final data = _data[part.key]!;

        for (final offset in fields.skip(fields.length - count)) {
          final start = int.parse(offset);
          final end = data.indexOf(10, start);
          final gloss = ascii.decode(Uint8List.sublistView(data, start, end)).split('|').last.trim();
          final example = gloss.indexOf('; "');
          result.add((
            part: part.value,
            definition: example < 0 ? gloss : gloss.substring(0, example),
            example: example < 0 ? null : gloss.substring(example + 2),
          ));
        }
      }
      if (result.isNotEmpty) return result;
    }
    return const [];
  }

  String? _indexLine(String index, String word) {
    var low = 0;
    var high = index.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      final start = index.lastIndexOf('\n', middle - 1) + 1;
      final end = index.indexOf('\n', middle);
      if (end < 0) return null;
      final key = index.substring(start, index.indexOf(' ', start));
      final order = key.compareTo(word);
      if (order == 0) return index.substring(start, end).trimRight();
      if (order < 0) {
        low = end + 1;
      } else {
        high = start;
      }
    }
    return null;
  }
}
