import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:papyrus/media/cover_storage_bucket.dart';
import 'package:papyrus/media/local_cover_image_provider.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/services/book_import_result.dart';
import 'package:uuid/uuid.dart';
import 'package:path/path.dart' as p;
import 'package:papyrus/services/pdf_metadata.dart';
import 'package:web/web.dart' as web;

export 'package:papyrus/services/book_import_result.dart';

/// Service that communicates with the book_worker.js Web Worker for
/// EPUB processing, PDF import and OPFS file storage.
///
/// Only available on web — methods throw [UnsupportedError] on other platforms.
class BookImportService {
  web.Worker? _worker;

  /// Timeout for worker operations before they are considered failed.
  static const _timeout = Duration(seconds: 30);

  // Multiple requests for the same book can finish out of order.
  final Map<String, Completer<JSObject>> _pending = {};

  web.Worker _createWorker() {
    final worker = web.Worker('book_worker.js?v=10'.toJS);

    // Keep web.Event at the JS boundary. dart2wasm can drop callbacks typed
    // with a more specific event subclass.
    worker.addEventListener(
      'error',
      ((web.Event _) {
        if (identical(worker, _worker)) {
          worker.terminate();
          _worker = null;
          _failPending(Exception('Worker error'));
        }
      }).toJS,
    );
    worker.addEventListener('message', _handleMessage.toJS);
    return worker;
  }

  void _handleMessage(web.Event event) {
    final data = (event as web.MessageEvent).data;

    if (data == null) {
      _failPending(Exception('Worker returned null data'));
      return;
    }

    final response = data as JSObject;
    final type = _jsToNullableString(response['type']);

    if (type != 'success' && type != 'error') {
      return;
    }

    final requestId = _jsToNullableString(response['requestId']);

    if (requestId == null) {
      if (type == 'error') {
        _failPending(_workerError(response));
      }

      return;
    }

    // Late or duplicate replies must not settle another request.
    final request = _pending.remove(requestId);

    if (type == 'error') {
      request?.completeError(_workerError(response));
    } else {
      request?.complete(response);
    }
  }

  Exception _workerError(JSObject response) => Exception(_jsToNullableString(response['message']) ?? 'Unknown error');

  void _failPending(Object error) {
    for (final request in _pending.values) {
      request.completeError(error);
    }

    _pending.clear();
  }

  /// Processes a book file and stores it in OPFS via the web worker.
  ///
  /// Supports all library book formats.
  /// Throws [UnsupportedError] when called on non-web platforms.
  /// Throws [ArgumentError] for unsupported file formats.
  Future<BookImportResult> importBook(Uint8List bytes, String filename) =>
      importBookWithId(bytes, filename, const Uuid().v4());

  /// Reuses a journaled identity when recovering an interrupted folder import.
  Future<BookImportResult> importBookWithId(Uint8List bytes, String filename, String bookId) async {
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(bookId)) {
      throw ArgumentError.value(bookId, 'bookId', 'Invalid import identity');
    }

    if (!kIsWeb) {
      throw UnsupportedError('BookImportService is only supported on web.');
    }

    final ext = filename.toLowerCase().split('.').last;

    if (!const ['epub', 'pdf', 'mobi', 'azw3', 'txt', 'cbr', 'cbz'].contains(ext)) {
      throw ArgumentError('Unsupported format: $ext.');
    }

    final message = JSObject();
    message['format'] = ext.toJS;
    message['metadata'] = _importMetadata(ext, filename, bytes);
    message['bookId'] = bookId.toJS;
    final result = await _sendRequest('process', message, bytes: bytes);
    return _parseImportResult(result, bookId, ext);
  }

  JSObject? _importMetadata(String extension, String filename, Uint8List bytes) {
    // The worker extracts EPUB metadata while unpacking the book.
    if (extension == 'epub') {
      return null;
    }

    final metadata = JSObject();
    final title = p.basenameWithoutExtension(filename);

    if (extension != 'pdf') {
      metadata['title'] = title.toJS;
      metadata['author'] = 'Unknown Author'.toJS;
      return metadata;
    }

    try {
      final extracted = extractPdfMetadata(bytes);
      final pageCount = extracted.pageCount;

      if (pageCount == null || pageCount < 1) {
        throw const FormatException('PDF contains no readable pages.');
      }

      metadata['title'] = (extracted.title ?? title).toJS;
      metadata['author'] = extracted.primaryAuthor.toJS;
      metadata['description'] = extracted.description?.toJS;
      metadata['pageCount'] = pageCount.toJS;
      return metadata;
    } catch (_) {
      throw const FormatException('Could not read this PDF. It may be damaged or password-protected.');
    }
  }

  /// Deletes a stored book file from OPFS by [bookId].
  ///
  /// Throws [UnsupportedError] when called on non-web platforms.
  Future<void> deleteBookFile(String bookId) async {
    if (!kIsWeb) {
      throw UnsupportedError('BookImportService is only supported on web.');
    }

    final message = JSObject();
    message['bookId'] = bookId.toJS;
    await _sendRequest('delete', message);
  }

  /// Retrieves the raw file bytes for a stored book from OPFS.
  ///
  /// Returns null if the file does not exist.
  /// Throws [UnsupportedError] when called on non-web platforms.
  Future<Uint8List?> getBookFile(String bookId) async {
    if (!kIsWeb) {
      throw UnsupportedError('BookImportService is only supported on web.');
    }

    final message = JSObject();
    message['bookId'] = bookId.toJS;
    final response = await _sendRequest('getFile', message);
    return _fileBytes(response['fileData']);
  }

  /// Checks whether a stored book exists without transferring its contents
  /// out of OPFS.
  Future<bool> hasBookFile(String bookId) async {
    if (!kIsWeb) {
      throw UnsupportedError('BookImportService is only supported on web.');
    }

    final message = JSObject();
    message['bookId'] = bookId.toJS;
    final response = await _sendRequest('hasFile', message);
    return (response['exists'] as JSBoolean).toDart;
  }

  /// Counts the current library's book files without transferring their contents.
  Future<int> localBookFileBytes(Set<String> bookIds) async {
    if (bookIds.isEmpty) {
      return 0;
    }

    final result = await _bookFilesRequest('localBookFileBytes', bookIds);
    return (result['bytes'] as JSNumber).toDartInt;
  }

  Future<void> deleteBookFiles(Set<String> bookIds, {bool Function()? isCurrent}) async {
    if (bookIds.isEmpty || (isCurrent != null && !isCurrent())) {
      return;
    }

    if (bookIds.length == 1) {
      return deleteBookFile(bookIds.single);
    }

    await clearCachedBookFiles(bookIds);
  }

  Future<void> clearCachedBookFiles(Set<String> bookIds) async {
    if (bookIds.isNotEmpty) {
      await _bookFilesRequest('clearCachedBookFiles', bookIds);
    }
  }

  Future<JSObject> _bookFilesRequest(String type, Set<String> bookIds) {
    final message = JSObject();
    message['bookIds'] = [for (final id in bookIds) id.toJS].toJS;
    return _sendRequest(type, message);
  }

  Future<int> backupCrc32(Uint8List bytes, int previous) async {
    final request = JSObject()..['crc'] = previous.toJS;
    final result = await _sendRequest('backupCrc32', request, bytes: bytes);
    return (result['crc'] as JSNumber).toDartInt;
  }

  Future<String> backupHash(Uint8List bytes) async {
    final result = await _sendRequest('backupHash', JSObject(), bytes: bytes);
    return (result['fileHash'] as JSString).toDart;
  }

  /// Stores raw book bytes in OPFS for [bookId].
  ///
  /// Throws [UnsupportedError] when called on non-web platforms.
  Future<void> storeBookFile(String bookId, String extension, Uint8List bytes) async {
    if (!kIsWeb) {
      throw UnsupportedError('BookImportService is only supported on web.');
    }

    final normalizedExtension = extension.toLowerCase().replaceFirst('.', '');

    if (normalizedExtension.isEmpty) {
      throw ArgumentError('Book file extension cannot be empty.');
    }

    final message = JSObject();
    message['format'] = normalizedExtension.toJS;
    message['bookId'] = bookId.toJS;
    await _sendRequest('storeFile', message, bytes: bytes);
  }

  Future<Uint8List?> getCoverFile(MediaStorageScope scope, String mediaId) async {
    return _getCoverFile(scope, CoverStorageBucket.cached, mediaId);
  }

  Future<void> storeCoverFile(MediaStorageScope scope, String mediaId, Uint8List bytes) async {
    await _storeCoverFile(scope, CoverStorageBucket.cached, mediaId, bytes);
  }

  Future<void> deleteCoverFile(MediaStorageScope scope, String mediaId) async {
    await _deleteCoverFile(scope, CoverStorageBucket.cached, mediaId);
  }

  Future<Uint8List?> getPendingCoverFile(MediaStorageScope scope, String bookId) async {
    return _getCoverFile(scope, CoverStorageBucket.pending, bookId);
  }

  Future<void> storePendingCoverFile(MediaStorageScope scope, String bookId, Uint8List bytes) async {
    await _storeCoverFile(scope, CoverStorageBucket.pending, bookId, bytes);
  }

  Future<void> deletePendingCoverFile(MediaStorageScope scope, String bookId) async {
    await _deleteCoverFile(scope, CoverStorageBucket.pending, bookId);
  }

  Future<Uint8List?> getGuestCoverFile(String bookId) async {
    return _getCoverFile(MediaStorageScope.localGuest, CoverStorageBucket.guestBooks, bookId);
  }

  Future<void> storeGuestCoverFile(String bookId, Uint8List bytes) async {
    await _storeCoverFile(MediaStorageScope.localGuest, CoverStorageBucket.guestBooks, bookId, bytes);
  }

  Future<void> deleteGuestCoverFile(String bookId) async {
    await _deleteCoverFile(MediaStorageScope.localGuest, CoverStorageBucket.guestBooks, bookId);
  }

  Future<void> promotePendingCoverFile(
    MediaStorageScope scope, {
    required String bookId,
    required String mediaId,
  }) async {
    final message = _coverMessage(scope, CoverStorageBucket.pending, bookId);
    message['targetMediaId'] = mediaId.toJS;
    await _sendRequest('promoteCover', message);
  }

  Future<Uint8List?> _getCoverFile(MediaStorageScope scope, CoverStorageBucket bucket, String id) async {
    final obj = await _sendRequest('getCover', _coverMessage(scope, bucket, id));
    return _fileBytes(obj['fileData']);
  }

  static Uint8List? _fileBytes(JSAny? value) => (value as JSArrayBuffer?)?.toDart.asUint8List();

  Future<void> _storeCoverFile(MediaStorageScope scope, CoverStorageBucket bucket, String id, Uint8List bytes) async {
    await _sendRequest('storeCover', _coverMessage(scope, bucket, id), bytes: bytes);
  }

  Future<void> _deleteCoverFile(MediaStorageScope scope, CoverStorageBucket bucket, String id) async {
    await _sendRequest('deleteCover', _coverMessage(scope, bucket, id));
    LocalCoverImageProvider.evictKey(scopeKey: scope.persistenceKey, bucket: bucket, fileId: id);
  }

  Future<void> clearCachedCovers(MediaStorageScope scope) async {
    await _sendRequest('clearCachedCovers', _coverMessage(scope, CoverStorageBucket.cached));
  }

  Future<void> clearCoverFiles(MediaStorageScope scope) async {
    await _sendRequest('clearCovers', _coverMessage(scope, CoverStorageBucket.cached));
  }

  /// Terminates the Web Worker and releases resources.
  void dispose() {
    _worker?.terminate();
    _worker = null;
    _failPending(StateError('BookImportService was disposed'));
  }

  JSObject _coverMessage(MediaStorageScope scope, CoverStorageBucket bucket, [String? mediaId]) {
    final message = JSObject();
    message['scopeKey'] = scope.persistenceKey.toJS;
    message['bucket'] = bucket.pathComponent.toJS;

    if (mediaId != null) {
      message['mediaId'] = mediaId.toJS;
    }

    return message;
  }

  // Only time out individual reads and computations. A timed-out mutation could
  // finish after rollback or after imports resume.
  static const _timeoutLabels = {
    'getCover': 'Get cover',
    'backupHash': 'Backup file hash',
    'backupCrc32': 'Backup checksum',
    'getFile': 'Get file',
    'hasFile': 'File check',
  };

  Future<JSObject> _sendRequest(String type, JSObject message, {Uint8List? bytes}) async {
    final worker = _worker ??= _createWorker();
    final requestId = const Uuid().v4();
    final completer = Completer<JSObject>();
    message['type'] = type.toJS;
    message['requestId'] = requestId.toJS;
    _pending[requestId] = completer;

    try {
      if (bytes == null) {
        worker.postMessage(message);
      } else {
        // Imports, downloads and cover rendering still need the caller's bytes.
        final buffer = Uint8List.fromList(bytes).buffer.toJS;
        message['fileData'] = buffer;
        worker.postMessage(message, [buffer].toJS);
      }

      final timeoutLabel = _timeoutLabels[type];

      if (timeoutLabel == null) {
        return await completer.future;
      }

      return await completer.future.timeout(
        _timeout,
        onTimeout: () => throw TimeoutException('$timeoutLabel timed out after ${_timeout.inSeconds}s', _timeout),
      );
    } finally {
      _pending.remove(requestId);
    }
  }

  BookImportResult _parseImportResult(JSObject data, String bookId, String fileExtension) {
    final metadata = data['metadata'] as JSObject?;
    final fileSize = data['fileSize'] as JSNumber?;
    final fileHash = _jsToNullableString(data['fileHash']);

    if (metadata == null) {
      throw StateError('Worker response is missing required "metadata" field for book $bookId.');
    }

    if (fileSize == null) {
      throw StateError('Worker response missing "fileSize" for book $bookId');
    }

    if (fileHash == null) {
      throw StateError('Worker response is missing required "fileHash" field for book $bookId.');
    }

    final coAuthors = metadata['coAuthors'] as JSArray<JSString?>?;

    return BookImportResult(
      bookId: bookId,
      title: _jsToNullableString(metadata['title']) ?? bookId,
      subtitle: _jsToNullableString(metadata['subtitle']),
      author: _jsToNullableString(metadata['author']) ?? '',
      coAuthors: coAuthors?.toDart.nonNulls.map((name) => name.toDart).toList() ?? [],
      publisher: _jsToNullableString(metadata['publisher']),
      description: _jsToNullableString(metadata['description']),
      language: _jsToNullableString(metadata['language']),
      isbn: _jsToNullableString(metadata['isbn']),
      pageCount: (metadata['pageCount'] as JSNumber?)?.toDartInt,
      coverImage: _fileBytes(data['coverData']),
      coverMimeType: _jsToNullableString(data['coverMimeType']),
      fileSize: fileSize.toDartInt,
      fileHash: fileHash,
      fileExtension: fileExtension,
    );
  }

  static String? _jsToNullableString(JSAny? value) => (value as JSString?)?.toDart;
}
