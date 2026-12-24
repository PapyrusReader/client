import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_library.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/services/book_import_result.dart';
import 'package:papyrus/services/book_import_session.dart';
import 'package:papyrus/widgets/add_book/book_import_controller.dart';

enum OpdsDownloadStatus { downloading, importing, committing, complete, failed, cancelled }

class OpdsDownloadJob {
  OpdsDownloadJob({required this.key, required this.catalog, required this.publication, required this.link}) {
    _reportProgress(0, null);
  }

  final String key;
  final OpdsCatalog catalog;
  final OpdsPublication publication;
  final OpdsLink link;
  final _cancellation = OpdsCancellation();
  final _downloadPercent = ValueNotifier<int?>(null);
  OpdsDownloadStatus status = OpdsDownloadStatus.downloading;
  String? error;
  bool networkFailure = false;
  String? bookId;

  bool get isActive => switch (status) {
    OpdsDownloadStatus.downloading || OpdsDownloadStatus.importing || OpdsDownloadStatus.committing => true,
    OpdsDownloadStatus.complete || OpdsDownloadStatus.failed || OpdsDownloadStatus.cancelled => false,
  };

  ValueListenable<int?> get downloadPercent => _downloadPercent;

  void _reportProgress(int received, int? total) {
    final size = total ?? link.length ?? 0;
    _downloadPercent.value = size > 0 && received <= size ? received * 100 ~/ size : null;
  }
}

class OpdsDownloads extends ChangeNotifier {
  OpdsDownloads({required this.captureImport, OpdsHttpClient? httpClient, this.library})
    : httpClient = httpClient ?? OpdsHttpClient() {
    library?.addListener(_notify);
  }

  final OpdsLibrary? library;
  final BookImportSession Function() captureImport;
  final OpdsHttpClient httpClient;
  final Map<String, OpdsDownloadJob> _jobs = {};
  final Map<String, Future<void>> _operations = {};
  bool _disposed = false;
  List<OpdsDownloadJob> get jobs => List.unmodifiable(_jobs.values);

  String? libraryBookId(OpdsCatalog catalog, OpdsPublication publication, {OpdsLink? link}) =>
      library?.bookId(catalog, publication, link: link);

  static bool supports(OpdsLink link) =>
      (kIsWeb ? bookImportWebExtensions : bookImportNativeExtensions).contains(link.supportedExtension);

  static List<OpdsLink> options(OpdsPublication publication) {
    final seen = <(String, Uri, String?, bool)>{};
    final buckets = List.generate(6, (_) => <OpdsLink>[]);
    for (final link in publication.acquisitions.where(supports)) {
      // Some feeds advertise the same file under both acquisition and open-access.
      if (!seen.add((publication.sourceId(link), link.uri, link.supportedExtension, link.isSample))) {
        continue;
      }

      final priority = switch (link) {
        _ when link.isSample => 5,
        _ when link.format != 'EPUB' => 4,
        _ => (link.isEpub3 ? 0 : 2) + (link.withoutImages ? 1 : 0),
      };

      buckets[priority].add(link);
    }

    return buckets.expand((bucket) => bucket).toList();
  }

  OpdsDownloadJob? jobFor(OpdsCatalog catalog, OpdsPublication publication, OpdsLink link) =>
      _jobs[jobKey(catalog, publication, link)];

  String? importedId(OpdsDownloadJob job) =>
      library == null ? job.bookId : libraryBookId(job.catalog, job.publication, link: job.link);

  static String jobKey(OpdsCatalog catalog, OpdsPublication publication, OpdsLink link) =>
      '${catalog.id}\n${publication.sourceId(link)}\n${link.uri}';

  Future<void> start(OpdsCatalog catalog, OpdsPublication publication, OpdsLink link, {OpdsCredentials? credentials}) {
    final key = jobKey(catalog, publication, link);

    if (_operations.containsKey(key)) {
      return _operations[key]!;
    }

    if (_disposed) {
      return Future.value();
    }

    final job = OpdsDownloadJob(key: key, catalog: catalog, publication: publication, link: link);
    _jobs[key] = job;
    final existing = libraryBookId(catalog, publication, link: link);

    if (existing != null) {
      job.bookId = existing;
      job.status = OpdsDownloadStatus.complete;
      _notify();
      return Future.value();
    }

    final operation = _run(job, credentials);
    _operations[key] = operation;

    operation.whenComplete(() {
      if (identical(_operations[key], operation)) {
        _operations.remove(key);
      }
    });

    return operation;
  }

  Future<void> _run(OpdsDownloadJob job, OpdsCredentials? credentials) async {
    final identity = library?.capture(job.catalog, job.publication, job.link);
    BookImportSession? session;
    BookImportResult? imported;
    var committed = false;

    void check() {
      job._cancellation.check();

      if (_disposed || !identical(_jobs[job.key], job) || (session != null && !session.isCurrent())) {
        throw const OpdsCancelled();
      }
    }

    try {
      if (!supports(job.link)) {
        throw const OpdsException('This format or acquisition method is not supported on this device.');
      }

      session = captureImport();
      check();
      _notify();

      final response = await httpClient.get(
        job.catalog,
        job.link.uri,
        credentials: credentials,
        cancellation: job._cancellation,
        onProgress: job._reportProgress,
        maxBytes: 256 * 1024 * 1024,
      );

      check();
      _validateBookResponse(response);
      final extension = job.link.supportedExtension!;
      final filename = 'book.$extension';
      job.status = OpdsDownloadStatus.importing;
      _notify();
      imported = await session.process(response.bytes, filename);
      check();
      Uint8List? cover;
      String? coverMime;

      if (imported.coverImage == null && job.publication.images.isNotEmpty) {
        try {
          final response = await httpClient.get(
            job.catalog,
            job.publication.coverLink!.uri,
            credentials: credentials,
            cancellation: job._cancellation,
          );

          coverMime = response.headers['content-type']?.split(';').first.trim().toLowerCase();

          if (['image/jpeg', 'image/png', 'image/webp', 'image/gif'].contains(coverMime)) {
            cover = response.bytes;
          }
        } on OpdsCancelled {
          rethrow;
        } catch (_) {
          /* Missing artwork must not block a book import. */
        }
      }

      check();
      final result = mergeOpdsMetadata(imported, job.publication, cover: cover, coverMime: coverMime);
      job.status = OpdsDownloadStatus.committing;
      _notify();
      final book = await session.commit(result, filename);
      committed = true;
      job.bookId = book.id;
      job.status = OpdsDownloadStatus.complete;

      if (identity != null && identical(_jobs[job.key], job) && session.isCurrent()) {
        await library!.record(identity, book.id);
      }
    } on OpdsCancelled {
      job.status = OpdsDownloadStatus.cancelled;
    } catch (error) {
      job.status = OpdsDownloadStatus.failed;
      job.networkFailure = error is OpdsConnectionException;
      job.error = error is OpdsException ? error.message : 'Could not import this book. Please retry.';
    } finally {
      if (!committed && imported != null && session != null) {
        try {
          await session.deleteFile(imported.bookId);
        } catch (_) {
          job.error = 'Could not remove the temporary book file. Retry cleanup before downloading again.';
          job.status = OpdsDownloadStatus.failed;
        }
      }

      _notify();
    }
  }

  static void _validateBookResponse(OpdsResponse response) {
    final contentType = response.headers['content-type']?.split(';').first.trim().toLowerCase();

    final prefix = utf8
        .decode(response.bytes.take(1024).toList(), allowMalformed: true)
        .replaceFirst('\uFEFF', '')
        .trimLeft();

    final isHtml = RegExp(
      r'^(?:<\?xml[^>]*>\s*)?(?:<!doctype\s+html\b|<html\b|<head\b|<body\b)',
      caseSensitive: false,
    ).hasMatch(prefix);

    const pageTypes = {'text/html', 'application/xhtml+xml', 'application/json'};

    if (isHtml || pageTypes.contains(contentType)) {
      throw const OpdsException('The catalog returned a page instead of a book file. Check access and retry.');
    }
  }

  void dismiss(String key) {
    final job = _jobs[key];

    if (job == null || job.isActive) {
      return;
    }

    _jobs.remove(key);
    _notify();
  }

  void reset() {
    for (final job in _jobs.values) {
      job._cancellation.cancel();
    }

    _jobs.clear();
    _operations.clear();
    _notify();
  }

  Future<void> cancelAndWait() async {
    final operations = _operations.values.toList();
    reset();
    await Future.wait(operations);
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    library?.removeListener(_notify);
    reset();
    super.dispose();
  }
}

BookImportResult mergeOpdsMetadata(
  BookImportResult result,
  OpdsPublication publication, {
  Uint8List? cover,
  String? coverMime,
}) {
  bool missing(String? value) =>
      value == null || value.trim().isEmpty || ['unknown', 'unknown author'].contains(value.trim().toLowerCase());

  final missingAuthor = missing(result.author);

  return BookImportResult(
    bookId: result.bookId,
    title: missing(result.title) || result.title == 'book' ? publication.title : result.title,
    subtitle: result.subtitle,
    author: missingAuthor && publication.authors.isNotEmpty ? publication.authors.first : result.author,
    coAuthors: missingAuthor && publication.authors.isNotEmpty
        ? publication.authors.skip(1).toList()
        : result.coAuthors,
    publisher: missing(result.publisher) ? publication.publisher : result.publisher,
    description: missing(result.description) ? publication.description : result.description,
    language: missing(result.language) ? publication.language : result.language,
    isbn: missing(result.isbn) ? publication.isbn : result.isbn,
    isbn13: result.isbn13,
    pageCount: result.pageCount,
    coverImage: result.coverImage ?? cover,
    coverMimeType: result.coverImage == null ? coverMime : result.coverMimeType,
    fileSize: result.fileSize,
    fileHash: result.fileHash,
    fileExtension: result.fileExtension,
  );
}
