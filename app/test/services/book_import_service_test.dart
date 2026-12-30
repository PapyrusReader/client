import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/services/book_import_service_stub.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Fake path_provider that returns a temporary directory for testing.
class _FakePathProvider extends Fake with MockPlatformInterfaceMixin implements PathProviderPlatform {
  final Directory tempDir;

  _FakePathProvider(this.tempDir);

  @override
  Future<String?> getApplicationDocumentsPath() async => tempDir.path;
}

void main() {
  final uuidMatcher = matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'));
  late BookImportService service;
  late Directory tempDir;

  Uint8List? loadTestFile(String name) {
    final file = File('test/data/$name');

    if (!file.existsSync()) {
      markTestSkipped('Test book file $name not available');
      return null;
    }

    return file.readAsBytesSync();
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('papyrus_test_');
    PathProviderPlatform.instance = _FakePathProvider(tempDir);
    service = BookImportService();
  });

  tearDown(() async {
    service.dispose();

    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('BookImportService (native)', () {
    group('importBook', () {
      test('imports book1.epub with metadata', () async {
        final bytes = loadTestFile('book1.epub');

        if (bytes == null) {
          return;
        }

        final result = await service.importBook(bytes, 'book1.epub');
        expect(result.bookId, uuidMatcher);
        expect(result.title, isNotEmpty);
        expect(result.fileSize, bytes.length);
        expect(result.fileHash, isNotEmpty);
        expect(result.fileHash.length, 64); // SHA-256 hex string
        expect(result.fileExtension, 'epub');
      });

      test('imports book2.epub with metadata', () async {
        final bytes = loadTestFile('book2.epub');

        if (bytes == null) {
          return;
        }

        final result = await service.importBook(bytes, 'book2.epub');
        expect(result.bookId, uuidMatcher);
        expect(result.title, isNotEmpty);
        expect(result.fileSize, bytes.length);
        expect(result.fileHash, isNotEmpty);
        expect(result.fileExtension, 'epub');
      });

      test('imports book3.epub with metadata', () async {
        final bytes = loadTestFile('book3.epub');

        if (bytes == null) {
          return;
        }

        final result = await service.importBook(bytes, 'book3.epub');
        expect(result.bookId, uuidMatcher);
        expect(result.title, isNotEmpty);
        expect(result.fileSize, bytes.length);
        expect(result.fileHash, isNotEmpty);
        expect(result.fileExtension, 'epub');
      });

      test('generates unique book IDs', () async {
        final bytes = loadTestFile('book1.epub');

        if (bytes == null) {
          return;
        }

        final result1 = await service.importBook(bytes, 'book1.epub');
        final result2 = await service.importBook(bytes, 'book1.epub');
        expect(result1.bookId, isNot(result2.bookId));
      });

      test('same file produces same hash', () async {
        final bytes = loadTestFile('book1.epub');

        if (bytes == null) {
          return;
        }

        final result1 = await service.importBook(bytes, 'book1.epub');
        final result2 = await service.importBook(bytes, 'book1.epub');
        expect(result1.fileHash, result2.fileHash);
      });

      test('different files produce different hashes', () async {
        final bytes1 = loadTestFile('book1.epub');
        final bytes2 = loadTestFile('book2.epub');

        if (bytes1 == null || bytes2 == null) {
          return;
        }

        final result1 = await service.importBook(bytes1, 'book1.epub');
        final result2 = await service.importBook(bytes2, 'book2.epub');
        expect(result1.fileHash, isNot(result2.fileHash));
      });

      test('stores file to disk', () async {
        final bytes = loadTestFile('book1.epub');

        if (bytes == null) {
          return;
        }

        final result = await service.importBook(bytes, 'book1.epub');
        final storedFile = File(p.join(tempDir.path, 'books', '${result.bookId}.epub'));
        expect(storedFile.existsSync(), isTrue);
        expect(storedFile.lengthSync(), bytes.length);
      });

      test('throws ArgumentError for files without extension', () async {
        final bytes = Uint8List(10);
        expect(() => service.importBook(bytes, 'noext'), throwsArgumentError);
      });

      test('handles corrupted epub gracefully', () async {
        final bytes = Uint8List.fromList([0, 1, 2, 3, 4, 5]);
        final result = await service.importBook(bytes, 'bad.epub');

        // Should still return a result (FileMetadataService never throws)
        expect(result.bookId, uuidMatcher);
        expect(result.fileSize, 6);
        expect(result.fileHash, isNotEmpty);
        expect(result.fileExtension, 'epub');
      });

      test('imports txt file with author-title pattern', () async {
        final bytes = Uint8List.fromList('Hello, this is a test book with some content.'.codeUnits);
        final result = await service.importBook(bytes, 'Jane Austen - Pride and Prejudice.txt');
        expect(result.title, 'Pride and Prejudice');
        expect(result.author, 'Jane Austen');
        expect(result.fileExtension, 'txt');
      });
    });

    group('getBookFile', () {
      test('retrieves stored file bytes', () async {
        final bytes = loadTestFile('book1.epub');

        if (bytes == null) {
          return;
        }

        final result = await service.importBook(bytes, 'book1.epub');
        final retrieved = await service.getBookFile(result.bookId);
        expect(retrieved, isNotNull);
        expect(retrieved!.length, bytes.length);
      });

      test('returns null for non-existent book', () async {
        final result = await service.getBookFile('non-existent-id');
        expect(result, isNull);
      });
    });

    group('hasBookFile', () {
      test('checks file presence without loading file bytes', () async {
        expect(await service.hasBookFile('cached-book'), isFalse);
        await service.storeBookFile('cached-book', 'epub', Uint8List.fromList([1, 2, 3]));
        expect(await service.hasBookFile('cached-book'), isTrue);
        await service.storeBookFile('kindle-book', 'azw', Uint8List(1));
        expect(await service.hasBookFile('kindle-book'), isTrue);
        await service.storeBookFile('unknown-format', 'bin', Uint8List(1));
        expect(await service.hasBookFile('unknown-format'), isTrue);
        await File(p.join(tempDir.path, 'books', 'partial.pdf.tmp')).create();
        expect(await service.hasBookFile('partial'), isFalse);
        expect(await service.hasBookFile('../books/cached-book'), isFalse);
      });
    });

    test('local usage counts only stored books from the selected library', () async {
      final ids = {'cached', 'other-format', 'remote'};
      expect(await service.localBookFileBytes(ids), 0);
      await service.storeBookFile('cached', 'epub', Uint8List(123));
      await service.storeBookFile('other-format', 'pdf', Uint8List(77));
      await service.storeBookFile('another-profile', 'epub', Uint8List(800));
      await File(p.join(tempDir.path, 'books', 'remote.pdf.tmp')).writeAsBytes(Uint8List(400));
      expect(await service.localBookFileBytes(ids), 200);
      await service.clearCachedBookFiles({'cached', 'remote'});
      expect(await service.localBookFileBytes(ids), 77);
      expect(await service.getBookFile('cached'), isNull);
      expect(await service.localBookFileBytes({'another-profile'}), 800);
      expect(await File(p.join(tempDir.path, 'books', 'remote.pdf.tmp')).exists(), isTrue);
    });

    group('storeBookFile', () {
      test('rejects unsafe download names before replacing a stored book', () async {
        final bytes = Uint8List.fromList([7]);
        await service.storeBookFile('book', '.EPUB', bytes);
        await expectLater(service.storeBookFile('book', 'ep.ub', bytes), throwsArgumentError);
        await expectLater(service.storeBookFile('book', 'other', bytes), throwsArgumentError);
        await expectLater(service.storeBookFile('bad/id', 'txt', bytes), throwsArgumentError);
        expect(await service.getBookFile('book'), bytes);
      });

      test('stores downloaded book bytes with the provided extension', () async {
        final bytes = Uint8List.fromList('downloaded epub bytes'.codeUnits);
        await service.storeBookFile('downloaded-book', 'epub', bytes);
        final retrieved = await service.getBookFile('downloaded-book');
        final storedFile = File(p.join(tempDir.path, 'books', 'downloaded-book.epub'));
        expect(storedFile.existsSync(), isTrue);
        expect(retrieved, bytes);
      });

      test('concurrent replacements retain the last requested format', () async {
        await Future.wait([
          service.storeBookFile('book', 'epub', Uint8List.fromList([1])),
          service.storeBookFile('book', 'pdf', Uint8List.fromList([2])),
        ]);

        expect(await service.getBookFile('book'), [2]);
        expect(Directory(p.join(tempDir.path, 'books')).listSync(), hasLength(1));
      });

      test('normalizes extension and replaces existing cached file', () async {
        await service.storeBookFile('downloaded-book', '.epub', Uint8List.fromList([1, 2, 3]));
        await service.storeBookFile('downloaded-book', 'epub', Uint8List.fromList([4, 5]));
        final retrieved = await service.getBookFile('downloaded-book');
        expect(retrieved, Uint8List.fromList([4, 5]));
      });
    });

    group('deleteBookFile', () {
      test('batch deletion removes only selected files and their temporary copies', () async {
        final directory = await Directory(p.join(tempDir.path, 'books')).create();

        for (final name in ['a.epub', 'a.epub.tmp', 'b.pdf', 'ab.pdf', 'other.txt']) {
          await File(p.join(directory.path, name)).create();
        }

        await service.deleteBookFiles({'other'}, isCurrent: () => false);
        await service.deleteBookFiles({'a', 'b'});
        expect(directory.listSync().map((file) => p.basename(file.path)), unorderedEquals(['ab.pdf', 'other.txt']));
      });

      test('removes stored file', () async {
        final bytes = loadTestFile('book1.epub');

        if (bytes == null) {
          return;
        }

        final result = await service.importBook(bytes, 'book1.epub');

        // Verify file exists
        final retrieved = await service.getBookFile(result.bookId);
        expect(retrieved, isNotNull);

        // Delete
        await service.deleteBookFile(result.bookId);

        // Verify file is gone
        final afterDelete = await service.getBookFile(result.bookId);
        expect(afterDelete, isNull);
      });

      test('no-ops for non-existent book', () async {
        // Should not throw
        await service.deleteBookFile('non-existent-id');
      });
    });

    group('round-trip', () {
      test('import → get → delete → get returns null', () async {
        final bytes = loadTestFile('book1.epub');

        if (bytes == null) {
          return;
        }

        final result = await service.importBook(bytes, 'book1.epub');

        // Get
        final retrieved = await service.getBookFile(result.bookId);
        expect(retrieved, isNotNull);
        expect(retrieved!.length, bytes.length);

        // Delete
        await service.deleteBookFile(result.bookId);

        // Get again
        final afterDelete = await service.getBookFile(result.bookId);
        expect(afterDelete, isNull);
      });
    });
  });
}
