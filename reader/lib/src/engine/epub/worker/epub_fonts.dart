import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:csslib/visitor.dart' as ast;
import 'package:epub_pro/epub_pro.dart';

import '../../formats/archive_resource.dart';
import 'epub_asset_path.dart';

typedef _Face = ({String name, bool bold, bool italic});

/// Match CSS names only against this chapter's own faces. A book cannot
/// select another book's registered font by guessing its family name.
final class EpubFontFaces {
  final _sources = <_Face, List<String>>{};
  final _slots = <_Face, int?>{};
  final candidates = <List<String>>[];

  void add(ast.FontFaceDirective rule, String base) {
    if (_sources.length >= 64) {
      return;
    }

    final face = _FontFace(base);
    rule.visit(face);

    if (face.name.isEmpty || face.paths.isEmpty) {
      return;
    }

    final key = (name: face.name, bold: face.bold, italic: face.italic);
    _sources[key] = face.paths;
  }

  int? slot(Map<String, Object?> style) {
    if (style['code'] == true) {
      return null;
    }

    final family = style['family'] as String?;

    if (family == null || _sources.isEmpty) {
      return null;
    }

    final key = (
      name: family,
      bold: style['bold'] == true,
      italic: style['italic'] == true,
    );
    return _slots.putIfAbsent(key, () => _match(key));
  }

  Iterable<_Face> _variants(_Face key) sync* {
    for (final family in key.name.split(',').take(8)) {
      final name = _familyName(family);

      for (final italic in {key.italic, false}) {
        for (final bold in {key.bold, false}) {
          yield (name: name, bold: bold, italic: italic);
        }
      }
    }
  }

  int? _match(_Face key) {
    final paths = <String>{
      for (final face in _variants(key)) ...?_sources[face],
    };

    if (paths.isEmpty || candidates.length >= 64) {
      return null;
    }

    candidates.add(paths.take(8).toList());
    return candidates.length - 1;
  }
}

String _familyName(String name) =>
    name.trim().replaceAll(RegExp('^["\']|["\']\$'), '').toLowerCase();

final class _FontFace extends ast.Visitor {
  _FontFace(this.base);

  final String base;
  final paths = <String>[];
  String name = '';
  bool bold = false;
  bool italic = false;

  @override
  void visitDeclaration(ast.Declaration node) {
    final text = node.span.text;
    final value = text.substring(text.indexOf(':') + 1).trim().toLowerCase();

    switch (node.property.toLowerCase()) {
      case 'font-family':
        name = _familyName(value);
      case 'font-weight':
        bold = value == 'bold' || (int.tryParse(value) ?? 0) >= 600;
      case 'font-style':
        italic = const {'italic', 'oblique'}.contains(value);
      case 'src':
        super.visitDeclaration(node);
    }
  }

  @override
  void visitUriTerm(ast.UriTerm node) {
    if (paths.length >= 8) {
      return;
    }

    final path = epubAssetPath(base, node.value as String);

    if (path != null) {
      paths.add(path);
    }
  }
}

/// Optional font data travels on the binary worker channel only when requested.
Map<String, Object?> readEpubFont(EpubBookRef book, String path) {
  const maxBytes = 8 * 1024 * 1024;
  final files = book.content!.allFiles;
  final file = files[path] ?? files[Uri.decodeComponent(path)];

  if (file == null) {
    return const {};
  }

  final entry = file.getContentFileEntry();
  final bytes = readArchiveResource(entry.rawContent, maxBytes);

  if (!_supportedFont(bytes, maxBytes)) {
    return const {};
  }

  // A stored ZIP entry can be a view into the book. Transferring that buffer
  // to the web host would detach the archive from its worker.
  final owned = bytes.buffer.lengthInBytes == bytes.length
      ? bytes
      : Uint8List.fromList(bytes);

  return {'bytes': owned, 'family': 'PapyrusEpub-${sha256.convert(owned)}'};
}

bool _supportedFont(Uint8List bytes, int maxBytes) {
  if (bytes.length < 12) {
    return false;
  }

  final data = ByteData.sublistView(bytes);

  switch (data.getUint32(0)) {
    case 0x00010000: // TrueType
    case 0x4f54544f: // OpenType
      return _validTableDirectory(data);
    case 0x774f4646: // WOFF
    case 0x774f4632: // WOFF2
      return _validWebFontSize(data, maxBytes);
    default:
      return false;
  }
}

bool _validTableDirectory(ByteData data) {
  final tables = data.getUint16(4);
  return tables > 0 && 12 + tables * 16 <= data.lengthInBytes;
}

bool _validWebFontSize(ByteData data, int maxBytes) =>
    data.lengthInBytes >= 44 &&
    data.getUint32(8) == data.lengthInBytes &&
    data.getUint32(16) <= maxBytes;
