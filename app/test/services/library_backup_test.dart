import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/bookmark.dart';
import 'package:papyrus/models/note.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/models/shelf.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/powersync/restore_journal.dart';
import 'package:papyrus/services/book_import_service_stub.dart';
import 'package:papyrus/services/library_backup.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../powersync/powersync_service_test.dart' show OfflineConnector;

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String> getApplicationDocumentsPath() async => root;

  @override
  Future<String> getApplicationSupportPath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 12, 1);
  final text = utf8.encode('The first page of my book.');
  final cover = Uint8List.fromList([7, 8, 9]);
  final files = BookImportService();
  late Directory root;

  Future<PapyrusPowerSyncService> open(String name) async {
    final path = '${root.path}/$name';
    await Directory(path).create();
    PathProviderPlatform.instance = _Paths(path);

    final service = PapyrusPowerSyncService(
      connectorFactory: OfflineConnector.new,
      recoverLocalFiles: (library) => LibraryBackup.recover(library, files),
      connectAuthenticated: false,
      pathResolver: (mode, profile, user) async => '$path/$mode.db',
    );

    await service.activateGuest();
    return service;
  }

  setUp(() async {
    final previous = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('papyrus-backup-');

    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      await root.delete(recursive: true);
    });
  });

  Future<Uint8List> export({void Function(double)? onProgress}) async {
    final db = await open('source');

    try {
      final book = Book(
        id: 'one',
        title: 'Book',
        author: 'Writer',
        addedAt: now,
        currentPosition: 0.6,
        currentCfi: 'chapter:3',
        fileFormat: BookFormat.txt,
        fileHash: sha256.convert(text).toString(),
      );

      await db.upsert(book);
      await db.upsert(Book(id: 'two', title: 'Paper', author: 'Writer', addedAt: now, isPhysical: true));
      await files.storeBookFile(book.id, 'txt', text);
      await files.storeGuestCoverFile(book.id, cover);
      await db.shelves.upsert(Shelf(id: 'shelf', name: 'Books', createdAt: now, updatedAt: now));
      await db.memberships.updateMemberships(bookIds: {book.id}, shelfIds: ['shelf']);
      await db.notes.upsert(Note(id: 'n', bookId: book.id, title: 'Note', content: 'Keep', createdAt: now));
      await db.bookmarks.upsert(Bookmark(id: 'm', bookId: book.id, position: 0.2, createdAt: now));

      await db.trackingRepository.commitTracking(
        activities: [
          ReadingActivity(
            id: 'a',
            bookId: book.id,
            bookTitle: book.title,
            startTime: now,
            endTime: now.add(const Duration(minutes: 8)),
            createdAt: now,
          ),
        ],
        goals: [
          ReadingGoal(
            id: 'g',
            type: GoalType.minutes,
            targetValue: 30,
            period: GoalPeriod.daily,
            createdAt: now,
            startDate: now,
            endDate: now.add(const Duration(days: 1)),
          ),
        ],
      );

      return await LibraryBackup(db, files, onProgress: onProgress).export();
    } finally {
      await db.close();
    }
  }

  Future<void> expectBookFiles(String id, Uint8List? bookBytes, Uint8List? coverBytes) async {
    expect(await files.getBookFile(id), bookBytes, reason: 'Book file for $id');
    expect(await files.getGuestCoverFile(id), coverBytes, reason: 'Cover for $id');
  }

  Future<void> expectRestoredLibrary() async {
    final reopened = await open('target');
    addTearDown(reopened.close);
    final snapshot = await reopened.watchLibrary().firstWhere((value) => value.isLoaded);
    final book = (await reopened.getById('one'))!;
    expect(snapshot.books.map((book) => book.id), unorderedEquals(['one', 'two']));
    expect(book.currentCfi, 'chapter:3');
    expect(book.currentPosition, 0.6);
    expect(snapshot.shelves.single.id, 'shelf');
    expect(snapshot.bookShelves.single.shelfId, snapshot.shelves.single.id);
    expect(snapshot.notes.single.id, 'n');
    expect(snapshot.notes.single.content, 'Keep');
    expect(snapshot.bookmarks.single.position, 0.2);
    expect(snapshot.activities.single.id, 'a');
    expect(snapshot.goals.single.targetValue, 30);
    await expectBookFiles('one', text, cover);
  }

  test('a fresh library reopens with its files, positions, relationships and full ledger', () async {
    final progress = <double>[];
    final backup = await VerifiedBackup.open(await export(onProgress: progress.add), files);
    expect(progress, [0.5, 1.0]);
    progress.clear();
    final db = await open('target');
    await LibraryBackup(db, files, onProgress: progress.add).restore(backup);
    expect(progress, [0.5, 1.0]);
    await db.close();
    await expectRestoredLibrary();
  });

  test('a book marked physical retains its attached file through repeated restores', () async {
    final db = await open('mixed');
    addTearDown(db.close);
    await db.upsert(
      Book(id: 'mixed', title: 'Both', author: 'Writer', addedAt: now, isPhysical: true, fileFormat: BookFormat.txt),
    );
    await files.storeBookFile('mixed', 'txt', text);
    final service = LibraryBackup(db, files);
    final backup = await VerifiedBackup.open(await service.export(), files);
    await files.deleteBookFile('mixed');
    await service.restore(backup);
    await service.restore(backup);
    expect((await db.getById('mixed'))!.isPhysical, isTrue);
    expect(await files.getBookFile('mixed'), text);
  });

  test('damaged ZIP and missing source files fail instead of producing partial libraries', () async {
    final bytes = await export();
    final offset = latin1.decode(bytes).indexOf(utf8.decode(text));
    expect(offset, isNonNegative);
    bytes[offset] ^= 1;
    await expectLater(VerifiedBackup.open(bytes, files), throwsA(isA<BackupFailure>()));
    final db = await open('source');
    addTearDown(db.close);
    await files.deleteBookFile('one');
    await expectLater(LibraryBackup(db, files).export(), throwsA(isA<BackupFailure>()));
  });

  test('restore replaces matching records and files and removes everything absent from the backup', () async {
    final backup = await VerifiedBackup.open(await export(), files);
    final db = await open('target');
    final service = LibraryBackup(db, files);
    await db.shelves.upsert(Shelf(id: 'other', name: 'Other', createdAt: now, updatedAt: now));

    for (final id in ['one', 'two', 'extra']) {
      await db.upsert(Book(id: id, title: 'Old', author: 'Writer', addedAt: now, fileFormat: BookFormat.pdf));
      await files.storeBookFile(id, 'pdf', cover);
      await files.storeGuestCoverFile(id, text);
    }

    await db.notes.upsert(Note(id: 'old', bookId: 'one', title: 'Old', content: 'Old', createdAt: now));
    await files.storeBookFile('unrelated', 'txt', text);
    await service.restore(backup);
    await service.restore(backup);
    await db.close();
    await expectRestoredLibrary();
    expect(await files.getBookFile('unrelated'), text);
    await expectBookFiles('two', null, null);
    await expectBookFiles('extra', null, null);
  });

  test('a failed restore rolls back overwritten files, covers and records', () async {
    final backup = await VerifiedBackup.open(await export(), files);
    final db = await open('target');
    addTearDown(db.close);
    await db.upsert(Book(id: 'one', title: 'Old', author: 'Writer', addedAt: now, fileFormat: BookFormat.pdf));
    await files.storeBookFile('one', 'pdf', cover);
    await files.storeGuestCoverFile('one', text);
    await db.shelves.upsert(Shelf(id: 'other', name: 'Other', createdAt: now, updatedAt: now));
    final service = LibraryBackup(db, files, onProgress: (_) => throw StateError('Interrupted'));
    await expectLater(service.restore(backup), throwsStateError);
    expect(await db.shelves.getById('other'), isNotNull);
    expect(await db.shelves.getById('shelf'), isNull);
    expect((await db.getById('one'))!.title, 'Old');
    await expectBookFiles('one', cover, text);
  });

  test('reopening after interruption undoes uncommitted replacements or finishes committed cleanup', () async {
    for (final committed in [false, true]) {
      final name = 'interrupted-$committed';
      final db = await open(name);
      await files.storeBookFile('obsolete', 'txt', text);

      await db.withLocalLibrary((library) async {
        final journal = RestoreJournal();
        await journal.prepare(library, (_, writer) async {
          await writer.record('one', 'txt', text);
          await writer.record('one', null, cover);
          await writer.record('new', 'txt', null);
          await writer.record('obsolete', 'txt', null, obsolete: true);
        });

        await files.storeBookFile('one', 'txt', cover);
        await files.storeGuestCoverFile('one', text);
        await files.storeBookFile('new', 'txt', text);

        if (committed) {
          await library.write(journal.commit);
        }
      });

      await db.close();
      final reopened = await open(name);
      await expectBookFiles('one', committed ? cover : text, committed ? text : cover);
      expect(await files.getBookFile('new'), committed ? text : isNull);
      expect(await files.getBookFile('obsolete'), committed ? isNull : text);
      await reopened.close();
    }
  });

  test('clear retries failed recovery so the next open cannot resurrect deleted files', () async {
    final db = await open('interrupted-clear');
    await db.upsert(Book(id: 'one', title: 'Book', author: 'Writer', addedAt: now));
    await db.withLocalLibrary((library) async {
      await RestoreJournal().prepare(library, (_, writer) => writer.record('one', 'txt', text));
      await files.storeBookFile('one', 'txt', cover);
      await expectLater(
        RestoreJournal.recover(
          library,
          (_, _, _) async => throw StateError('Storage unavailable'),
          files.deleteBookFiles,
        ),
        throwsStateError,
      );
    });

    await db.clearGuestLibrary(
      deleteFiles: (books) async {
        expect(await files.getBookFile('one'), text);
        await files.deleteBookFile(books.single.id);
      },
    );

    await db.close();
    final reopened = await open('interrupted-clear');
    addTearDown(reopened.close);
    expect(await files.getBookFile('one'), isNull);
    expect(await reopened.getById('one'), isNull);
  });

  test('restore protects files outside the local library and refuses account databases', () async {
    final backup = await VerifiedBackup.open(await export(), files);
    final db = await open('target');
    addTearDown(db.close);
    final service = LibraryBackup(db, files);
    await files.storeBookFile('two', 'txt', cover);
    await expectLater(service.restore(backup), throwsA(isA<BackupFailure>()));
    expect(await files.getBookFile('two'), cover);
    await expectBookFiles('one', null, null);
    expect(await db.getById('one'), isNull);
    await db.activateAuthenticated('account');
    await expectLater(service.restore(backup), throwsStateError);
    await expectLater(service.export(), throwsStateError);
  });
}
