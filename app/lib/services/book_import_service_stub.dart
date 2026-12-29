import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart' show getCrc32;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:papyrus/media/book_file_hash.dart';
import 'package:papyrus/media/cover_storage_bucket.dart';
import 'package:papyrus/media/local_cover_image_provider.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/services/book_import_result.dart';
import 'package:papyrus/services/file_metadata_service.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

export 'package:papyrus/services/book_import_result.dart';

/// Native (non-web) implementation of [BookImportService].
///
/// Uses [FileMetadataService] for metadata extraction and stores files
/// in the application documents directory.
class BookImportService {
  static final RegExp _safeFilePart = RegExp(r'^[a-zA-Z0-9_.-]+$');

  static final Map<String, Future<void>> _fileOperations = {};

  /// Imports a book file: extracts metadata and stores the file locally.
  ///
  /// Supports all formats handled by [FileMetadataService]:
  /// EPUB, PDF, MOBI, AZW3, CBZ, CBR, TXT.
  Future<BookImportResult> importBook(Uint8List bytes, String filename) =>
      importBookWithId(bytes, filename, const Uuid().v4());

  /// Reuses a journaled identity when recovering an interrupted folder import.
  Future<BookImportResult> importBookWithId(Uint8List bytes, String filename, String bookId) async {
    final ext = _bookExtension(bookId, p.extension(filename));

    // Extract metadata
    final (metadata, fileHash) = await compute(_extractImportMetadata, (bytes, filename));

    await _withFileLock('book|$bookId', () => _writeBookFile(bookId, ext, bytes));

    return BookImportResult(
      bookId: bookId,
      title: metadata.title ?? p.basenameWithoutExtension(filename),
      subtitle: metadata.subtitle,
      author: metadata.primaryAuthor,
      coAuthors: metadata.coAuthors,
      publisher: metadata.publisher,
      description: metadata.description,
      language: metadata.language,
      isbn: metadata.isbn,
      isbn13: metadata.isbn13,
      pageCount: metadata.pageCount,
      coverImage: metadata.coverImageBytes,
      coverMimeType: metadata.coverImageMimeType,
      fileSize: bytes.length,
      fileHash: fileHash,
      fileExtension: ext,
    );
  }

  /// Deletes the stored file for [bookId].
  Future<void> deleteBookFile(String bookId) => deleteBookFiles({bookId});

  Future<void> deleteBookFiles(Set<String> bookIds, {bool Function()? isCurrent}) async {
    final booksDir = await _getBooksDirectory();
    final files = <File>[];

    await for (final entity in booksDir.list(followLinks: false)) {
      if (entity is! File) {
        continue;
      }

      final name = p.basename(entity.path);
      final stem = p.basenameWithoutExtension(name);

      final isTemporary = name.endsWith('.tmp') && bookIds.contains(p.basenameWithoutExtension(stem));

      if (bookIds.contains(stem) || isTemporary) {
        files.add(entity);
      }
    }

    for (final file in files) {
      if (isCurrent != null && !isCurrent()) {
        return;
      }

      try {
        await file.delete();
      } on PathNotFoundException {
        // An interrupted cleanup can resume after some files were already removed.
      }
    }
  }

  /// Retrieves the raw file bytes for a stored book.
  ///
  /// Returns null if the file does not exist.
  Future<Uint8List?> getBookFile(String bookId) async {
    final booksDir = await _getBooksDirectory();
    await for (final entity in booksDir.list()) {
      if (entity is File && p.basenameWithoutExtension(entity.path) == bookId) {
        return entity.readAsBytes();
      }
    }

    return null;
  }

  // Imports keep the .azw alias for MOBI. Downloads without a known format use .bin.
  static final _bookExtensions = [for (final format in BookFormat.values) format.name, 'azw', 'bin'];

  /// Probe a bounded set of paths instead of listing the library for each visible book.
  Future<bool> hasBookFile(String bookId) async {
    if (!_safeFilePart.hasMatch(bookId)) {
      return false;
    }

    final appDir = await getApplicationDocumentsDirectory();
    final basePath = p.join(appDir.path, 'books', bookId);

    for (final extension in _bookExtensions) {
      if (await File('$basePath.$extension').exists()) {
        return true;
      }
    }

    return false;
  }

  Stream<File> _localBookFiles(Set<String> bookIds) async* {
    if (bookIds.isEmpty) {
      return;
    }

    final booksDir = await _getBooksDirectory();
    final extensions = {for (final format in BookFormat.values) '.${format.name}'};
    await for (final entry in booksDir.list(followLinks: false)) {
      if (entry is File &&
          extensions.contains(p.extension(entry.path)) &&
          bookIds.contains(p.basenameWithoutExtension(entry.path))) {
        yield entry;
      }
    }
  }

  /// Counts the current library's book files in one pass without reading their contents.
  Future<int> localBookFileBytes(Set<String> bookIds) async {
    var bytes = 0;

    await for (final entry in _localBookFiles(bookIds)) {
      final stat = await entry.stat();

      if (stat.type == FileSystemEntityType.file) {
        bytes += stat.size;
      }
    }

    return bytes;
  }

  /// Only remove confirmed downloads. Other libraries share the books directory.
  Future<void> clearCachedBookFiles(Set<String> bookIds) async {
    final files = await _localBookFiles(bookIds).toList();
    for (final file in files) {
      try {
        await file.delete();
      } on PathNotFoundException {
        // The file was already removed after listing.
      }
    }
  }

  Future<int> backupCrc32(Uint8List bytes, int previous) async {
    if (bytes.length <= 32 * 1024) {
      return getCrc32(bytes, previous);
    }

    // Sending a view to an isolate can copy the entire ZIP backing the view.
    final chunk = bytes.length == bytes.buffer.lengthInBytes ? bytes : Uint8List.fromList(bytes);
    return compute(_checksum, (chunk, previous), debugLabel: 'backup-crc32');
  }

  static int _checksum((Uint8List, int) chunk) => getCrc32(chunk.$1, chunk.$2);

  Future<String> backupHash(Uint8List bytes) =>
      hashBookFile(bytes.length == bytes.buffer.lengthInBytes ? bytes : Uint8List.fromList(bytes));

  /// Stores raw book bytes under the app-local book cache for [bookId].
  ///
  /// Used when a signed-in device lazily downloads a book file from the
  /// selected server.
  Future<void> storeBookFile(String bookId, String extension, Uint8List bytes) async {
    final normalized = _bookExtension(bookId, extension);

    await _withFileLock('book|$bookId', () async {
      final directory = await _writeBookFile(bookId, normalized, bytes);

      for (final previous in _bookExtensions) {
        if (previous == normalized) {
          continue;
        }

        final file = File(p.join(directory.path, '$bookId.$previous'));

        if (await file.exists()) {
          await file.delete();
        }
      }
    });
  }

  String _bookExtension(String bookId, String extension) {
    final normalized = extension.toLowerCase().replaceFirst(RegExp(r'^\.'), '');

    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(bookId) || !_bookExtensions.contains(normalized)) {
      throw ArgumentError('Invalid book ID or file extension');
    }

    return normalized;
  }

  Future<Directory> _writeBookFile(String bookId, String extension, Uint8List bytes) async {
    final directory = await _getBooksDirectory();
    final destination = p.join(directory.path, '$bookId.$extension');
    final temporary = File(p.join(directory.path, '$bookId.${const Uuid().v4()}.tmp'));

    try {
      await temporary.writeAsBytes(bytes, flush: true);
      await temporary.rename(destination);
      return directory;
    } finally {
      if (await temporary.exists()) {
        await temporary.delete();
      }
    }
  }

  /// Returns a persistently cached private cover for [scope], when present.
  Future<Uint8List?> getCoverFile(MediaStorageScope scope, String mediaId) async {
    return _withCoverLock(
      scope,
      CoverStorageBucket.cached,
      mediaId,
      () => _readCoverFile(scope, CoverStorageBucket.cached, mediaId),
    );
  }

  /// Atomically stores private cover bytes in the selected account scope.
  Future<void> storeCoverFile(MediaStorageScope scope, String mediaId, Uint8List bytes) async {
    await _withCoverLock(
      scope,
      CoverStorageBucket.cached,
      mediaId,
      () => _writeCoverFile(scope, CoverStorageBucket.cached, mediaId, bytes),
    );
  }

  /// Deletes one cached private cover without affecting other scopes.
  Future<void> deleteCoverFile(MediaStorageScope scope, String mediaId) async {
    await _withCoverLock(
      scope,
      CoverStorageBucket.cached,
      mediaId,
      () => _removeCoverFile(scope, CoverStorageBucket.cached, mediaId),
    );
  }

  Future<Uint8List?> getPendingCoverFile(MediaStorageScope scope, String bookId) async {
    return _withCoverLock(
      scope,
      CoverStorageBucket.pending,
      bookId,
      () => _readCoverFile(scope, CoverStorageBucket.pending, bookId),
    );
  }

  Future<void> storePendingCoverFile(MediaStorageScope scope, String bookId, Uint8List bytes) async {
    await _withCoverLock(
      scope,
      CoverStorageBucket.pending,
      bookId,
      () => _writeCoverFile(scope, CoverStorageBucket.pending, bookId, bytes),
    );
  }

  Future<void> deletePendingCoverFile(MediaStorageScope scope, String bookId) async {
    await _withCoverLock(
      scope,
      CoverStorageBucket.pending,
      bookId,
      () => _removeCoverFile(scope, CoverStorageBucket.pending, bookId),
    );
  }

  Future<Uint8List?> getGuestCoverFile(String bookId) async {
    return _withCoverLock(
      MediaStorageScope.localGuest,
      CoverStorageBucket.guestBooks,
      bookId,
      () => _readCoverFile(MediaStorageScope.localGuest, CoverStorageBucket.guestBooks, bookId),
    );
  }

  Future<void> storeGuestCoverFile(String bookId, Uint8List bytes) async {
    await _withCoverLock(
      MediaStorageScope.localGuest,
      CoverStorageBucket.guestBooks,
      bookId,
      () => _writeCoverFile(MediaStorageScope.localGuest, CoverStorageBucket.guestBooks, bookId, bytes),
    );
  }

  Future<void> deleteGuestCoverFile(String bookId) async {
    await _withCoverLock(
      MediaStorageScope.localGuest,
      CoverStorageBucket.guestBooks,
      bookId,
      () => _removeCoverFile(MediaStorageScope.localGuest, CoverStorageBucket.guestBooks, bookId),
    );
  }

  Future<void> promotePendingCoverFile(
    MediaStorageScope scope, {
    required String bookId,
    required String mediaId,
  }) async {
    await _withCoverLock(scope, CoverStorageBucket.pending, bookId, () async {
      final bytes = await _readCoverFile(scope, CoverStorageBucket.pending, bookId);

      if (bytes == null) {
        return;
      }

      await _withCoverLock(
        scope,
        CoverStorageBucket.cached,
        mediaId,
        () => _writeCoverFile(scope, CoverStorageBucket.cached, mediaId, bytes),
      );

      final pendingFile = await _coverFile(scope, CoverStorageBucket.pending, bookId);

      if (await pendingFile.exists()) {
        await pendingFile.delete();
      }
    });
  }

  /// Leave pending cover uploads intact, including those still being enqueued.
  Future<void> clearCachedCovers(MediaStorageScope scope) async {
    final directory = await _coverBucketDirectory(scope, CoverStorageBucket.cached, create: false);
    if (directory != null && await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  /// Deletes every cover bucket when the library itself is removed.
  Future<void> clearCoverFiles(MediaStorageScope scope) async {
    final directory = await _coverDirectory(scope, create: false);

    if (directory != null && await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }

  /// No-op on native — no worker to terminate.
  void dispose() {}

  /// Returns (and creates if needed) the books storage directory.
  Future<Directory> _getBooksDirectory() async {
    final appDir = await getApplicationDocumentsDirectory();
    final booksDir = Directory(p.join(appDir.path, 'books'));

    if (!booksDir.existsSync()) {
      await booksDir.create(recursive: true);
    }

    return booksDir;
  }

  Future<T> _withCoverLock<T>(
    MediaStorageScope scope,
    CoverStorageBucket bucket,
    String id,
    Future<T> Function() operation,
  ) {
    final key = '${scope.persistenceKey}|${bucket.pathComponent}|$id';
    return _withFileLock(key, operation);
  }

  Future<T> _withFileLock<T>(String key, Future<T> Function() operation) {
    final previous = _fileOperations[key] ?? Future<void>.value();
    final completer = Completer<T>();
    late final Future<void> current;

    current = previous.then((_) async {
      try {
        completer.complete(await operation());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });

    _fileOperations[key] = current;

    unawaited(
      current.whenComplete(() {
        if (identical(_fileOperations[key], current)) {
          _fileOperations.remove(key);
        }
      }),
    );

    return completer.future;
  }

  Future<Uint8List?> _readCoverFile(MediaStorageScope scope, CoverStorageBucket bucket, String id) async {
    final file = await _coverFile(scope, bucket, id, create: false);

    if (!await file.exists()) {
      return null;
    }

    return file.readAsBytes();
  }

  Future<void> _writeCoverFile(MediaStorageScope scope, CoverStorageBucket bucket, String id, Uint8List bytes) async {
    final file = await _coverFile(scope, bucket, id);
    final operationId = const Uuid().v4();
    final tempFile = File('${file.path}.$operationId.tmp');

    try {
      await tempFile.writeAsBytes(bytes, flush: true);
      await tempFile.rename(file.path);
    } finally {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
    }
  }

  Future<void> _removeCoverFile(MediaStorageScope scope, CoverStorageBucket bucket, String id) async {
    final file = await _coverFile(scope, bucket, id);

    if (await file.exists()) {
      await file.delete();
    }

    LocalCoverImageProvider.evictKey(scopeKey: scope.persistenceKey, bucket: bucket, fileId: id);
  }

  Future<File> _coverFile(MediaStorageScope scope, CoverStorageBucket bucket, String id, {bool create = true}) async {
    _validateFilePart(scope.persistenceKey, 'scope');
    _validateFilePart(bucket.pathComponent, 'bucket');
    _validateFilePart(id, 'id');
    final directory = await _coverBucketDirectory(scope, bucket, create: create);
    return File(p.join(directory!.path, '$id.bin'));
  }

  void _validateFilePart(String value, String name) {
    if (!_safeFilePart.hasMatch(value)) {
      throw ArgumentError.value(value, name, '$name contains unsafe characters');
    }
  }

  Future<Directory?> _coverBucketDirectory(
    MediaStorageScope scope,
    CoverStorageBucket bucket, {
    required bool create,
  }) async {
    final scopeDirectory = await _coverDirectory(scope, create: create);

    if (scopeDirectory == null) {
      return null;
    }

    final directory = Directory(p.join(scopeDirectory.path, bucket.pathComponent));

    if (create && !await directory.exists()) {
      await directory.create(recursive: true);
    }

    return directory;
  }

  Future<Directory?> _coverDirectory(MediaStorageScope scope, {required bool create}) async {
    _validateFilePart(scope.persistenceKey, 'scope');
    final appDir = await getApplicationSupportDirectory();
    final directory = Directory(p.join(appDir.path, 'media-covers', scope.persistenceKey));

    if (create && !await directory.exists()) {
      await directory.create(recursive: true);
    }

    return directory;
  }
}

Future<(FileMetadataResult, String)> _extractImportMetadata((Uint8List, String) input) async {
  final metadata = await FileMetadataService().extractMetadata(input.$1, input.$2);
  return (metadata, sha256.convert(input.$1).toString());
}
