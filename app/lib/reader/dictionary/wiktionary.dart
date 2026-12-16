import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:html/parser.dart' as html;
import 'package:papyrus/reader/dictionary/inflate_native.dart'
    if (dart.library.js_interop) 'package:papyrus/reader/dictionary/inflate_web.dart';
import 'package:papyrus/reader/dictionary/offline_dictionary.dart';

/// The pinned WTY downloads contain a UTF-8 MDX 2.0 dictionary with one
/// compressed key block and independently compressed, null-terminated records.
/// Keep the original key bytes instead of millions of Dart strings.
class Wiktionary implements OfflineDictionary {
  Wiktionary._(this._keys, int count) : _slots = Uint32List(1 << (count * 3 ~/ 2).bitLength);

  final Uint8List _keys;
  final Uint32List _slots;
  final _blocks = <({int start, Uint8List bytes})>[];

  static Future<Wiktionary> open(Uint8List bytes, String language) async {
    final archive = ZipDecoder().decodeBytes(bytes);
    final mdx = archive.findFile('wty-$language-$language.mdx')!.content;
    final data = ByteData.sublistView(mdx);

    // All sizes and offsets in these two snapshots fit in the low word
    // of an MDX big-endian 64-bit field, including on the web.
    int number(int offset) {
      if (data.getUint32(offset) != 0) {
        throw const FormatException('Unsupported MDX size.');
      }

      return data.getUint32(offset + 4);
    }

    Uint8List block(int offset, int size) {
      if (data.getUint32(offset, Endian.little) != 2) {
        throw const FormatException('Expected zlib block.');
      }

      return Uint8List.sublistView(mdx, offset + 8, offset + size);
    }

    final header = data.getUint32(0) + 8;

    if (number(header) != 1) {
      throw const FormatException('Expected one key block.');
    }

    final count = number(header + 8);
    final keyStart = header + 44 + number(header + 24);
    final keySize = number(header + 32);
    final keys = await inflateBlock(block(keyStart, keySize), index: true);
    final dictionary = Wiktionary._(keys, count);
    await dictionary._index();

    final records = keyStart + keySize;
    final blocks = number(records);
    var position = records + 32 + number(records + 16);
    var start = 0;

    for (var i = 0; i < blocks; i++) {
      final info = records + 32 + 16 * i;
      final size = number(info);
      dictionary._blocks.add((start: start, bytes: block(position, size)));
      position += size;
      start += number(info + 8);
    }

    return dictionary;
  }

  // Open addressing keeps the French hash table below 17 MB. A slot points
  // to a UTF-8 key, preceded by its eight-byte record offset. Zero means empty.
  Future<void> _index() async {
    final mask = _slots.length - 1;
    var start = 8;
    final timer = Stopwatch()..start();

    while (start < _keys.length) {
      var end = start;
      var slot = 0;

      while (_keys[end] != 0) {
        slot = (slot * 31 + _keys[end++]) & mask;
      }

      while (_slots[slot] != 0) {
        slot = (slot + 1) & mask;
      }

      _slots[slot] = start;
      start = end + 9;

      if (kIsWeb && (start & 255) == 0 && timer.elapsedMilliseconds >= 5) {
        await Future<void>.delayed(Duration.zero);
        timer.reset();
      }
    }
  }

  Iterable<int> _offsets(String word) sync* {
    final mask = _slots.length - 1;
    final key = utf8.encode(word);
    var slot = 0;

    for (final byte in key) {
      slot = (slot * 31 + byte) & mask;
    }

    while (_slots[slot] != 0) {
      final start = _slots[slot];
      var i = 0;

      while (i < key.length && _keys[start + i] == key[i]) {
        i++;
      }

      if (i == key.length && _keys[start + i] == 0) {
        yield ByteData.sublistView(_keys).getUint32(start - 4);
      }

      slot = (slot + 1) & mask;
    }
  }

  @override
  Future<List<Meaning>> lookup(String word) async {
    final meanings = <Meaning>[];
    final links = <String>{};
    var currentBlock = -1;
    late Uint8List records;

    Future<void> read(String key, {required bool followLinks}) async {
      for (final offset in _offsets(key)) {
        final index = _blocks.lastIndexWhere((block) => block.start <= offset);

        if (index != currentBlock) {
          records = await inflateBlock(_blocks[index].bytes);
          currentBlock = index;
        }

        final start = offset - _blocks[index].start;
        final end = records.indexOf(0, start);
        final record = utf8.decode(Uint8List.sublistView(records, start, end < 0 ? records.length : end));

        if (record.startsWith('@@@LINK=')) {
          if (followLinks) {
            links.add(record.substring(8).trim());
          }
        } else {
          meanings.addAll(parseWiktionaryEntry(record));
        }
      }
    }

    final lower = word.toLowerCase();
    await read(lower, followLinks: true);

    if (meanings.isEmpty && links.isEmpty && lower != word) {
      await read(word, followLinks: true);
    }

    // Prefer the headword's own senses. Inflected forms point directly to
    // lemmas, so a link can never recurse through another form or a cycle.
    if (meanings.isEmpty) {
      for (final lemma in links) {
        await read(lemma, followLinks: false);

        if (meanings.isNotEmpty) {
          break;
        }
      }
    }

    return meanings;
  }
}

List<Meaning> parseWiktionaryEntry(String record) {
  final entry = html.parseFragment(record);
  final part = entry.querySelector('[data-category="partOfSpeech"]')?.attributes['data-details'] ?? '';
  final meanings = <Meaning>[];
  // A numbered sense can contain a list of narrower meanings. Detach
  // those lists before reading the parent so examples stay with their sense.
  for (final extra in entry.querySelectorAll('[data-sc-content="related-words"], [data-sc-content="tags"]')) {
    extra.remove();
  }

  for (final sense in entry.querySelectorAll('[data-sc-content="glosses"] li')) {
    for (final nested in sense.children.where((child) => child.localName == 'ul' || child.localName == 'ol').toList()) {
      nested.remove();
    }

    final example = sense.querySelector('[data-sc-content="example-sentence-a"]')?.text.trim();

    for (final extra in sense.querySelectorAll('details')) {
      extra.remove();
    }

    final definition = sense.text.trim();

    if (definition.isNotEmpty) {
      meanings.add((part: part, definition: definition, example: example));
    }
  }

  return meanings;
}
