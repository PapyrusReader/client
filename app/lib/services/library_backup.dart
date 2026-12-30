import 'dart:convert';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:papyrus/models/book.dart';
import 'package:papyrus/powersync/library_backup_data.dart';
import 'package:papyrus/powersync/library_database.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/powersync/restore_journal.dart';
import 'package:papyrus/services/book_import_service_stub.dart'
    if (dart.library.js_interop) 'package:papyrus/services/book_import_service.dart';

export 'package:papyrus/powersync/library_backup_data.dart' show BackupFailure;

const _manifest = 'papyrus.json';
const _version = 1;

String _bookPath(Book book) => 'books/${book.id}.${book.fileFormat?.name ?? 'bin'}';
// A physical copy can also have an imported ebook attached.
bool _hasAttachment(Book book) => !book.isPhysical || book.fileFormat != null || book.fileHash != null;

String _coverPath(Book book) => 'covers/${book.id}';

// Bound each transfer even when a single book occupies most of the archive.
Future<int> _checksum(BookImportService storage, Uint8List bytes) async {
  const chunkSize = 2 * 1024 * 1024;
  var crc = 0;

  for (var start = 0; start < bytes.length; start += chunkSize) {
    final end = min(start + chunkSize, bytes.length);
    crc = await storage.backupCrc32(Uint8List.sublistView(bytes, start, end), crc);
  }

  return crc;
}

// ZipEncoder otherwise scans even uncompressed entries synchronously.
class _BackupEncoder extends ZipEncoder {
  @override
  int getFileCrc32(ArchiveFile file) => file.crc32!;
}

Future<bool> _validBook(BookImportService storage, Book book, Uint8List bytes) async {
  if (bytes.isEmpty) {
    return false;
  }

  final size = book.fileSize;

  if (size != null && size != bytes.length) {
    return false;
  }

  final hash = book.fileHash;

  if (hash == null || hash.isEmpty) {
    return true;
  }

  return await storage.backupHash(bytes) == hash;
}

class LibraryBackup {
  LibraryBackup(this._database, this._files, {this.onProgress});

  final PapyrusPowerSyncService _database;
  final BookImportService _files;

  /// Fraction of books processed, including their covers.
  final void Function(double fraction)? onProgress;

  Future<Uint8List> export() => _database.withLocalLibrary((library) async {
    final data = await LibraryBackupData.read(library);
    final output = OutputMemoryStream();
    final encoder = _BackupEncoder()..startEncode(output);
    final covers = <String>[];

    Future<void> add(String path, Uint8List bytes) async {
      final entry = ArchiveFile.bytes(path, bytes)..compression = CompressionType.none;
      entry.crc32 = await _checksum(_files, bytes);
      encoder.add(entry);
    }

    for (final (index, book) in data.books.indexed) {
      if (_hasAttachment(book)) {
        final bytes = await _files.getBookFile(book.id);

        if (bytes == null || !await _validBook(_files, book, bytes)) {
          throw BackupFailure('Couldn’t back up “${book.title}”. Check that the book opens and try again.');
        }

        await add(_bookPath(book), bytes);
      }

      final cover = await _files.getGuestCoverFile(book.id);

      if (cover != null) {
        covers.add(book.id);
        await add(_coverPath(book), cover);
      }

      onProgress?.call((index + 1) / data.books.length);
    }

    final manifest = {'version': _version, 'tables': data.tables, 'covers': covers};
    await add(_manifest, utf8.encode(jsonEncode(manifest)));
    encoder.endEncode();
    return output.getBytes();
  });

  Future<void> restore(VerifiedBackup backup) => _database.withLocalLibrary((library) async {
    final journal = RestoreJournal();
    final changes = _RestoreFiles(_files, backup);
    await journal.prepare(library, changes.prepare);

    try {
      await backup._data.restore(library, journal, () => changes.write(onProgress));
    } catch (_) {
      await recover(library, _files);
      rethrow;
    }

    try {
      await recover(library, _files);
    } catch (_) {
      throw const BackupFailure('Library restored, but some old files could not be removed from this device.');
    }
  });

  static Future<void> recover(LibraryDatabase library, BookImportService files) =>
      RestoreJournal.recover(library, (id, extension, bytes) async {
        if (extension != null) {
          await files.storeBookFile(id, extension, bytes!);
        } else if (bytes == null) {
          await files.deleteGuestCoverFile(id);
        } else {
          await files.storeGuestCoverFile(id, bytes);
        }
      }, files.deleteBookFiles);
}

class _RestoreFiles {
  _RestoreFiles(this.files, this.backup);

  final BookImportService files;
  final VerifiedBackup backup;
  final _writeBooks = <String>{};
  final _writeCovers = <String>{};

  Future<void> prepare(Map<String, Book> previous, RestoreJournalWriter journal) async {
    for (final book in backup._data.books) {
      final old = previous.remove(book.id);
      await _prepareBook(book, old, journal);
      await _prepareCover(book, old, journal);
    }

    for (final book in previous.values) {
      if (_hasAttachment(book)) {
        await journal.record(book.id, book.fileFormat?.name ?? 'bin', null, obsolete: true);
      }

      await journal.record(book.id, null, null, obsolete: true);
    }
  }

  Future<bool> _sameFile(Uint8List? original, Uint8List bytes, {String? verifiedHash}) async {
    if (original == null || original.length != bytes.length) {
      return false;
    }

    if (bytes.length <= 32 * 1024) {
      return listEquals(original, bytes);
    }

    final expected = verifiedHash == null || verifiedHash.isEmpty ? await files.backupHash(bytes) : verifiedHash;
    return await files.backupHash(original) == expected;
  }

  Future<void> _prepareBook(Book book, Book? old, RestoreJournalWriter journal) async {
    final id = book.id;
    final owned = old != null && _hasAttachment(old);

    // Account files share the book directory. Only replace files owned by this library.
    if (!owned && await files.hasBookFile(id)) {
      throw const BackupFailure('A file in this backup belongs to another library on this device.');
    }

    final extension = old?.fileFormat?.name ?? 'bin';

    if (!backup._files.containsKey(_bookPath(book))) {
      if (owned) {
        await journal.record(id, extension, null, obsolete: true);
      }

      return;
    }

    final bytes = backup._files[_bookPath(book)]!;
    final original = owned ? await files.getBookFile(id) : null;

    if (old?.fileFormat == book.fileFormat && await _sameFile(original, bytes, verifiedHash: book.fileHash)) {
      return;
    }

    await journal.record(id, extension, original);
    _writeBooks.add(id);
  }

  Future<void> _prepareCover(Book book, Book? old, RestoreJournalWriter journal) async {
    final cover = backup._files[_coverPath(book)];

    if (cover == null) {
      if (old != null) {
        await journal.record(book.id, null, null, obsolete: true);
      }

      return;
    }

    final original = await files.getGuestCoverFile(book.id);

    if (!await _sameFile(original, cover)) {
      await journal.record(book.id, null, original);
      _writeCovers.add(book.id);
    }
  }

  Future<void> write(void Function(double)? onProgress) async {
    final books = backup._data.books;

    for (final (index, book) in books.indexed) {
      if (_writeBooks.contains(book.id)) {
        await files.storeBookFile(book.id, book.fileFormat?.name ?? 'bin', backup._files[_bookPath(book)]!);
      }

      if (_writeCovers.contains(book.id)) {
        await files.deleteGuestCoverFile(book.id);
        await files.storeGuestCoverFile(book.id, backup._files[_coverPath(book)]!);
      }

      onProgress?.call((index + 1) / books.length);
    }
  }
}

class VerifiedBackup {
  VerifiedBackup._(this._data, this._files);

  final LibraryBackupData _data;
  final Map<String, Uint8List> _files;
  int get bookCount => _data.books.length;

  static Future<VerifiedBackup> open(Uint8List bytes, BookImportService storage) async {
    try {
      final files = await _readFiles(bytes, storage);
      final manifest = jsonDecode(utf8.decode(files.remove(_manifest)!)) as Map<String, dynamic>;

      if (manifest['version'] != _version) {
        throw const BackupFailure('This backup version isn’t supported by this version of Papyrus.');
      }

      final data = LibraryBackupData.decode(manifest['tables'] as Map<String, dynamic>);
      final covers = (manifest['covers'] as List).cast<String>().toSet();
      final backup = VerifiedBackup._(data, files);
      await backup._verify(storage, covers);
      return backup;
    } on BackupFailure {
      rethrow;
    } catch (_) {
      throw const BackupFailure('This file is incomplete or damaged. Choose a valid Papyrus backup.');
    }
  }

  // Read only stored entries. Never extract paths or decompress untrusted data.
  static Future<Map<String, Uint8List>> _readFiles(Uint8List bytes, BookImportService storage) async {
    final directory = ZipDirectory()..read(InputMemoryStream(bytes));
    final files = <String, Uint8List>{};
    var remaining = bytes.length;

    for (final header in directory.fileHeaders) {
      final file = header.file!;
      remaining -= header.uncompressedSize;

      if (header.compressionMethod != ZipFile.zipCompressionStore || file.isCompressed || file.flags & 1 != 0) {
        throw const FormatException();
      }

      if (remaining < 0 || header.filename != file.filename || files.containsKey(file.filename)) {
        throw const FormatException();
      }

      final content = file.getStream().toUint8List();

      if (content.length != header.uncompressedSize || await _checksum(storage, content) != header.crc32) {
        throw const FormatException();
      }

      files[file.filename] = content;
    }

    return files;
  }

  Future<void> _verify(BookImportService storage, Set<String> covers) async {
    final safeId = RegExp(r'^[a-zA-Z0-9_-]+$');
    var expected = 0;

    for (final book in _data.books) {
      if (!safeId.hasMatch(book.id) || book.fileMediaId != null || book.coverMediaId != null) {
        throw const FormatException();
      }

      if (_hasAttachment(book)) {
        expected++;

        if (!await _validBook(storage, book, _files[_bookPath(book)]!)) {
          throw const FormatException();
        }
      }

      if (covers.remove(book.id)) {
        expected++;

        if (!_files.containsKey(_coverPath(book))) {
          throw const FormatException();
        }
      }
    }

    if (covers.isNotEmpty || _files.length != expected) {
      throw const FormatException();
    }
  }
}
