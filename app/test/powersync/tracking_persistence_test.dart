import 'dart:convert';
import 'dart:io';
import 'package:papyrus/auth/auth_repository.dart';
import 'package:papyrus/auth/papyrus_api_config.dart';
import 'package:papyrus/powersync/papyrus_powersync_connector.dart';
import 'package:papyrus/powersync/powersync_book_mapper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:papyrus/media/history_thumbnail.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/models/goal_period_record.dart';
import 'package:papyrus/powersync/library_database.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/powersync/papyrus_schema.dart';
import 'package:powersync/powersync.dart';
import 'powersync_service_test.dart' show OfflineConnector;

class CapturingUploadRepository implements AuthRepository {
  final batches = <List<Map<String, dynamic>>>[];
  bool dropResponse = false;

  @override
  Future<void> uploadPowerSyncBatch(List<Map<String, dynamic>> batch) async {
    batches.add(batch);
    if (dropResponse) throw const SocketException('Lost response');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory directory;
  final now = DateTime.utc(2026, 10, 6, 12);
  final book = Book(id: 'book', title: 'Book', author: 'Author', addedAt: now, customMetadata: const {'keep': 'value'});

  final activity = ReadingActivity(
    id: 'reading',
    source: 'reader',
    coverage: const [
      PageCoverage(key: 'book:epub:0:100:1000', start: 0, end: 1, pagesPerUnit: 1),
      PageCoverage(key: 'book:epub:0:300:500:1000', start: 0, end: 1, pagesPerUnit: 1),
    ],
    startPosition: 0.25,
    endPosition: 0.35,
    deviceType: 'android',
    bookId: book.id,
    bookTitle: book.title,
    startTime: now,
    endTime: now.add(const Duration(seconds: 10)),
    createdAt: now.add(const Duration(seconds: 10)),
  );

  final goal = ReadingGoal(
    id: 'goal',
    type: GoalType.minutes,
    targetValue: 30,
    period: GoalPeriod.daily,
    createdAt: now,
    startDate: DateTime.utc(2026, 10, 6),
    endDate: DateTime.utc(2026, 10, 7),
  );

  PapyrusPowerSyncService service() => PapyrusPowerSyncService(
    connectorFactory: OfflineConnector.new,
    connectAuthenticated: false,
    pathResolver: (mode, profile, user) async =>
        '${directory.path}/${mode == LibraryDatabaseMode.guest ? 'guest' : '$profile-$user'}.db',
  );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('papyrus-tracking-');
  });

  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test('reader saves reuse unchanged history and reflect replacements and removals', () async {
    final database = PowerSyncDatabase(path: '${directory.path}/history.db', schema: papyrusAccountSchema);
    await database.initialize();
    addTearDown(database.close);
    final library = LibraryDatabase(database, () async {});
    await library.commitTracking(activities: [activity]);
    final staged = (await library.snapshot()).activities.single;
    await library.enableTracking();
    expect((await library.snapshot()).activities.single, same(staged));

    final corrected = {...activity.toJson(), 'book_title': 'Revised title'};

    await database.execute('UPDATE reading_activities SET payload = ? WHERE id = ?', [
      jsonEncode(corrected),
      activity.id,
    ]);

    expect((await library.snapshot()).activities.single.bookTitle, 'Revised title');
    await database.execute('DELETE FROM reading_activities WHERE id = ?', [activity.id]);
    expect((await library.snapshot()).activities, isEmpty);
  });

  test('lost acknowledgement and server rollback keep compact data and corrections intact', () async {
    final db = PowerSyncDatabase(path: '${directory.path}/rollback.db', schema: papyrusAccountSchema);
    await db.initialize();
    addTearDown(db.close);
    final library = LibraryDatabase(db, () async {}, profileId: 'owner');
    await library.enableTracking(compactActivity: true);
    final compact = ReadingActivity.fromJson({
      ...activity.toJson(),
      'coverage': [
        {
          ...activity.coverage.first.toJson(),
          'credit_offsets_us': [5000000, 0],
        },
      ],
    });
    await library.commitTracking(activities: [compact]);
    final auth = CapturingUploadRepository()..dropResponse = true;
    final connector = PapyrusPowerSyncConnector(
      authRepository: auth,
      config: PapyrusApiConfig(serverBaseUri: Uri.parse('https://example.invalid')),
      supportsCompactActivity: () => library.supportsCompactActivity,
    );
    await expectLater(connector.uploadData(db), throwsA(isA<SocketException>()));
    auth.dropResponse = false;
    await library.enableTracking();
    final undo = ReadingActivity(
      id: 'undo',
      bookId: book.id,
      bookTitle: book.title,
      kind: 'reversal',
      startTime: compact.endTime,
      endTime: compact.endTime,
      createdAt: compact.endTime,
      correctionOf: compact.id,
    );
    await library.commitTracking(activities: [undo]);
    await connector.uploadData(db);
    await library.enableTracking();
    expect(auth.batches, hasLength(1));
    expect(await db.getAll('SELECT * FROM tracking_staging'), hasLength(2));
    await library.enableTracking(compactActivity: true);
    await connector.uploadData(db);
    expect(auth.batches.last.map((entry) => entry['id']), [compact.id, undo.id]);
    expect(auth.batches.last.first['data']['payload'], auth.batches.first.single['data']['payload']);
    expect(await db.getAll('SELECT * FROM ps_crud'), isEmpty);
  });

  test('session metadata survives SQLite and queued upload serialization', () async {
    final db = PowerSyncDatabase(path: '${directory.path}/metadata.db', schema: papyrusAccountSchema);
    await db.initialize();
    addTearDown(db.close);
    final library = LibraryDatabase(db, () async {});
    await library.enableTracking();
    await library.commitTracking(activities: [activity]);
    expect((await library.snapshot()).activities.single.toJson(), activity.toJson());
    final auth = CapturingUploadRepository();

    final connector = PapyrusPowerSyncConnector(
      authRepository: auth,
      config: PapyrusApiConfig(serverBaseUri: Uri.parse('https://example.invalid')),
      trackingSchemaVersion: () => 2,
    );

    await connector.uploadData(db);
    final mutation = auth.batches.single.single;
    final data = mutation['data'] as Map<String, dynamic>;
    final payload = data['payload'];
    final decoded = payload is String ? jsonDecode(payload) : payload;
    expect(decoded, activity.toJson());
    expect(await db.getAll('SELECT * FROM ps_crud'), isEmpty);
  });

  test('reading back preserves earned credit and re-finishing after an undo or reset earns it again', () async {
    final db = service();
    addTearDown(db.close);
    await db.activateGuest();
    await db.upsert(book);
    final repo = db.trackingRepository;
    ReadingActivity entry(String id, int day, {String? reverses}) {
      final at = now.add(Duration(days: day));
      return ReadingActivity(
        id: id,
        bookId: book.id,
        bookTitle: book.title,
        startTime: at,
        endTime: at,
        createdAt: at,
        kind: reverses == null ? 'completion' : 'reversal',
        correctionOf: reverses,
      );
    }

    Future<void> finish(String id, int day) =>
        repo.commitTracking(readerBookId: book.id, readerCompletion: entry(id, day));
    Future<void> resume() => repo.commitTracking(
      readerBookId: book.id,
      readerPatch: {'reading_status': 'inProgress', 'current_position': .5},
    );

    await finish('first', 0);
    await resume();
    await finish('revisit', 1);
    expect((await db.getById(book.id))!.completedAt, now);
    await resume();
    await repo.commitTracking(activities: [entry('undo', 2, reverses: 'first')]);
    await finish('after-undo', 3);
    expect((await db.getById(book.id))!.completedAt, now.add(const Duration(days: 3)));
    await repo.commitTracking(statisticsResetAt: now.add(const Duration(days: 4)));
    await resume();
    await finish('after-reset', 5);
    expect((await db.getById(book.id))!.completedAt, now.add(const Duration(days: 5)));
    final snapshot = await db.watchLibrary().firstWhere((s) => s.activities.any((a) => a.id == 'after-reset'));
    expect(snapshot.activities.map((e) => e.id), unorderedEquals(['first', 'undo', 'after-undo', 'after-reset']));
  });

  test('reconnect refreshes tracking availability after discovery changes', () async {
    var version = 2;
    var failDiscovery = false;

    final db = PapyrusPowerSyncService(
      connectorFactory: OfflineConnector.new,
      connectAuthenticated: false,
      trackingCapability: () async {
        if (failDiscovery) {
          throw StateError('Server unavailable');
        }

        return (version: version, statisticsReset: false, archivedGoalDeletion: false, compactActivity: false);
      },
      pathResolver: (mode, profile, user) async => '${directory.path}/refresh.db',
    );

    addTearDown(db.close);
    await db.activateAuthenticated('one');
    await db.reconnect();
    expect(db.trackingSchemaVersion, 2);
    await db.upsert(book);
    await db.trackingRepository.commitTracking(goals: [goal], activities: [activity]);

    for (final supported in [0, 1, 2]) {
      version = supported;
      await db.reconnect();
      expect(db.trackingSchemaVersion, supported);
      expect(db.supportsTracking, supported == 2);

      final snapshot = await db.watchLibrary().firstWhere(
        (item) => item.activities.isNotEmpty && item.books.isNotEmpty,
      );

      expect(snapshot.activities.single.id, activity.id);
      expect(snapshot.books.single.id, book.id);
    }

    failDiscovery = true;
    await db.reconnect();
    expect(db.trackingSchemaVersion, 0);
    await db.syncStates.firstWhere((state) => state.trackingDiscoveryFailed).timeout(const Duration(seconds: 5));

    failDiscovery = false;
    await db.retryTrackingDiscovery();
    expect(db.supportsTracking, isTrue);
    await db.syncStates.firstWhere((state) => !state.trackingDiscoveryFailed).timeout(const Duration(seconds: 5));

    expect(
      (await db.watchLibrary().firstWhere((item) => item.activities.isNotEmpty)).activities.single.id,
      activity.id,
    );
  });

  test('guest restart retains goals and activity after deleting the book', () async {
    final first = service();
    await first.activateGuest();
    await first.upsert(book);
    await first.trackingRepository.commitTracking(goals: [goal], activities: [activity]);
    await first.upsert(book.copyWith(author: 'Updated', coAuthors: const ['Coauthor']));
    final preview = await historyThumbnail(() async => image.encodePng(image.Image(width: 200, height: 300)));
    await (first.scopedBooks as ScopedBooks).deleteWithThumbnail(book.id, preview!);
    await first.close();
    final second = service();
    await second.activateGuest();
    final snapshot = await second.watchLibrary().firstWhere((item) => item.activities.isNotEmpty);
    expect(snapshot.goals.single.id, goal.id);
    expect(snapshot.activities.single.toJson(), activity.toJson());
    expect(snapshot.activities.single.session.startPosition, 0.25);
    expect(snapshot.activities.single.session.endPosition, 0.35);
    expect(snapshot.activities.single.session.deviceType, 'android');
    expect(snapshot.books, isEmpty);
    final history = snapshot.removedBooks[book.id]!;
    expect(history.allAuthors, 'Updated, Coauthor');
    expect(image.decodeJpg(Uri.parse(history.coverUrl!).data!.contentAsBytes())!.height, 162);
    await second.trackingRepository.commitTracking(statisticsResetAt: activity.endTime);
    final reset = await second.watchLibrary().firstWhere((item) => item.statisticsResetAt == activity.endTime);
    expect(reset.removedBooks, isEmpty);
    await second.close();
  });

  test('offline deletion retains a preview, prefers synced metadata and clears local history on reset', () async {
    final db = PowerSyncDatabase(path: '${directory.path}/byline.db', schema: papyrusAccountSchema);
    await db.initialize();
    addTearDown(db.close);
    final library = LibraryDatabase(db, () async {}, profileId: 'owner');
    await library.books.upsert(book);
    await library.commitTracking(activities: [activity]);
    const preview = 'data:image/jpeg;base64,abc';
    final unread = Book(id: 'unread', title: 'Unread', author: 'Author', addedAt: now);
    await library.books.upsert(unread);
    final deleting = LibraryDatabase(db, () async => throw StateError('Refresh failed'), profileId: 'owner');
    await deleting.books.deleteBooks({book.id: preview, unread.id: null});
    final snapshot = await library.snapshot();
    expect(snapshot.books, isEmpty);
    expect(snapshot.removedBooks.keys, [book.id]);
    final retained = snapshot.removedBooks[book.id]!;
    expect(retained.allAuthors, 'Author');
    expect(retained.coverUrl, preview);
    expect(await db.getAll("SELECT * FROM ps_crud WHERE data LIKE '%removed_books%'"), isEmpty);
    final auth = CapturingUploadRepository();
    await PapyrusPowerSyncConnector(
      authRepository: auth,
      config: PapyrusApiConfig(serverBaseUri: Uri.parse('https://example.invalid')),
    ).uploadData(db);
    final deletions = auth.batches.singleWhere((batch) => batch.any((entry) => entry['op'] == 'DELETE'));
    expect(deletions.map((entry) => entry['id']), unorderedEquals([book.id, unread.id]));
    final deletion = deletions.singleWhere((entry) => entry['id'] == book.id);
    expect(deletion['data'], {'last_read_at': activity.endTime.toIso8601String(), 'cover_image_url': preview});
    await db.execute('INSERT INTO removed_books (id, author) VALUES (?, ?)', [book.id, 'Synced']);
    expect((await library.snapshot()).removedBooks[book.id]!.allAuthors, 'Synced');
    await library.commitTracking(statisticsResetAt: activity.endTime);
    expect((await library.snapshot()).removedBooks, isEmpty);
    expect(await db.getAll('SELECT * FROM local_removed_books'), isEmpty);
  });

  test('old-server tracking stays outside CRUD and promotes atomically on capability upgrade', () async {
    final path = '${directory.path}/account.db';
    final db = PowerSyncDatabase(path: path, schema: papyrusAccountSchema);
    await db.initialize();
    final library = LibraryDatabase(db, () async {});
    await library.commitTracking(goals: [goal], activities: [activity]);
    expect(await db.getAll('SELECT * FROM ps_crud'), isEmpty);
    expect((await library.snapshot()).activities.single.id, activity.id);
    await db.close();
    final reopened = PowerSyncDatabase(path: path, schema: papyrusAccountSchema);
    await reopened.initialize();
    final supported = LibraryDatabase(reopened, () async {});
    expect((await supported.snapshot()).goals.single.id, goal.id);
    await supported.enableTracking();
    expect(await reopened.getAll('SELECT * FROM tracking_staging'), isEmpty);
    expect((await reopened.getAll('SELECT * FROM reading_activities')).length, 1);
    expect((await reopened.getAll('SELECT * FROM ps_crud')).length, 2);
    await supported.commitTracking(activities: [activity]);
    expect((await reopened.getAll('SELECT * FROM ps_crud')).length, 2);
    await reopened.close();
  });

  test('unavailable tracking discovery retains queued tracking while library writes upload', () async {
    final db = PowerSyncDatabase(path: '${directory.path}/downgrade.db', schema: papyrusAccountSchema);
    await db.initialize();
    addTearDown(db.close);
    final library = LibraryDatabase(db, () async {});
    await library.enableTracking();
    await library.commitTracking(goals: [goal], activities: [activity]);
    // Simulate a missing local row without queuing a user deletion.
    await db.execute('DELETE FROM ps_data__reading_activities WHERE id = ?', [activity.id]);
    await library.upsert('books', PowerSyncBookMapper.toRow(book));
    final auth = CapturingUploadRepository();

    final connector = PapyrusPowerSyncConnector(
      authRepository: auth,
      config: PapyrusApiConfig(serverBaseUri: Uri.parse('https://example.invalid')),
      supportsTracking: () => false,
    );

    await connector.uploadData(db);
    expect(auth.batches.expand((batch) => batch).map((entry) => entry['type']), ['books']);
    expect(await db.getAll('SELECT * FROM ps_crud'), isEmpty);
    expect((await db.getAll('SELECT * FROM tracking_staging')).length, 2);
    await library.enableTracking();
    expect(await db.getAll('SELECT * FROM tracking_staging'), isEmpty);
    expect((await db.getAll('SELECT * FROM ps_crud')).length, 2);
    expect((await library.snapshot()).activities.single.id, activity.id);
  });

  test('all tracking stays local across restart until current contract is available', () async {
    final path = '${directory.path}/book-sets.db';
    final db = PowerSyncDatabase(path: path, schema: papyrusAccountSchema);
    await db.initialize();
    final library = LibraryDatabase(db, () async {});
    await library.enableTracking(schemaVersion: 0);
    final selected = goal.copyWith(id: 'selected', scope: GoalScope.book, scopeId: 'a', bookIds: ['a', 'b']);

    final period = GoalPeriodRecord(
      id: 'period',
      goalId: selected.id,
      definition: selected.copyWith(isRecurring: false),
    );

    await library.commitTracking(goals: [selected, goal], activities: [activity], periods: [period]);
    expect((await db.getAll('SELECT * FROM tracking_staging')).length, 4);
    expect((await db.getAll('SELECT * FROM ps_crud')).length, 0);
    await db.close();
    final reopened = PowerSyncDatabase(path: path, schema: papyrusAccountSchema);
    await reopened.initialize();
    final supported = LibraryDatabase(reopened, () async {});
    await supported.enableTracking(schemaVersion: 0);
    expect((await supported.snapshot()).goals.firstWhere((goal) => goal.id == 'selected').selectedBookIds, ['a', 'b']);
    expect((await reopened.getAll('SELECT * FROM tracking_staging')).length, 4);
    expect((await supported.snapshot()).goalPeriods.single.definition.selectedBookIds, ['a', 'b']);
    await supported.enableTracking();
    expect(await reopened.getAll('SELECT * FROM tracking_staging'), isEmpty);
    expect((await reopened.getAll('SELECT * FROM ps_crud')).length, 4);
    await supported.enableTracking();
    expect((await reopened.getAll('SELECT * FROM ps_crud')).length, 4);
    await reopened.close();
  });

  test('unsupported tracking contracts defer all tracking uploads', () async {
    final db = PowerSyncDatabase(path: '${directory.path}/book-set-downgrade.db', schema: papyrusAccountSchema);
    await db.initialize();
    final library = LibraryDatabase(db, () async {});
    await library.enableTracking();
    final selected = goal.copyWith(scope: GoalScope.book, scopeId: 'a', bookIds: ['a', 'b']);
    await library.commitTracking(goals: [selected], activities: [activity]);
    await library.upsert('books', PowerSyncBookMapper.toRow(book));
    final auth = CapturingUploadRepository();

    final connector = PapyrusPowerSyncConnector(
      authRepository: auth,
      config: PapyrusApiConfig(serverBaseUri: Uri.parse('https://example.invalid')),
      trackingSchemaVersion: () => 1,
    );

    await connector.uploadData(db);
    expect(auth.batches.expand((batch) => batch).map((entry) => entry['type']), ['books']);
    expect(await db.getAll('SELECT * FROM ps_crud'), isEmpty);
    expect((await db.getAll('SELECT * FROM tracking_staging')).length, 2);
    await library.enableTracking();
    expect(await db.getAll('SELECT * FROM tracking_staging'), isEmpty);
    expect((await db.getAll('SELECT * FROM ps_crud')).length, 2);
    await db.close();
  });

  _archivedDeletionTests(() => directory, goal, activity, book);

  test('older server stages only reset and replays the latest cutoff after upgrade', () async {
    final db = PowerSyncDatabase(path: '${directory.path}/reset.db', schema: papyrusAccountSchema);
    await db.initialize();
    addTearDown(db.close);
    final library = LibraryDatabase(db, () async {}, profileId: 'owner');
    await library.enableTracking(statisticsReset: true);
    await library.commitTracking(statisticsResetAt: now.subtract(const Duration(hours: 1)));
    await library.enableTracking();
    await library.commitTracking(activities: [activity], statisticsResetAt: now);
    await library.commitTracking(statisticsResetAt: now.subtract(const Duration(days: 1)));
    expect((await library.snapshot()).statisticsResetAt, now);
    final auth = CapturingUploadRepository();
    final connector = PapyrusPowerSyncConnector(
      authRepository: auth,
      config: PapyrusApiConfig.fromEnvironment(),
      supportsStatisticsReset: () => library.supportsStatisticsReset,
    );
    await connector.uploadData(db);
    expect((await library.snapshot()).statisticsResetAt, now);
    expect(auth.batches.expand((b) => b).map((m) => m['type']), ['reading_activities']);
    await library.enableTracking(statisticsReset: true);
    await connector.uploadData(db);
    expect(auth.batches.last.single['id'], 'owner');
    expect(auth.batches.last.single['type'], 'statistics_resets');
    expect(await db.getAll('SELECT * FROM tracking_staging'), isEmpty);
  });

  test('captured repository is invalidated on account switch and guest data is isolated', () async {
    final db = service();
    await db.activateGuest();
    await db.upsert(book);
    final original = db.trackingRepository;
    await original.commitTracking(goals: [goal], activities: [activity], statisticsResetAt: now);
    await db.delete(book.id);
    await db.activateAuthenticated('one');
    expect(original.isCurrent, isFalse);
    await expectLater(original.commitTracking(activities: [activity]), throwsStateError);
    final empty = await db.watchLibrary().firstWhere((item) => item.activities.isEmpty && item.books.isEmpty);
    expect(empty.goals, isEmpty);
    expect(empty.removedBooks, isEmpty);
    expect(empty.statisticsResetAt, isNull);
    await db.activateGuest();
    final restored = await db.watchLibrary().firstWhere((item) => item.activities.isNotEmpty);
    expect(restored.goals.single.id, goal.id);
    expect(restored.removedBooks[book.id]!.allAuthors, 'Author');
    expect(restored.statisticsResetAt, now);
    await db.close();
  });

  test('reader patches preserve unrelated edits and commit activity atomically', () async {
    final db = service();
    await db.activateGuest();
    await db.upsert(book);
    await db.upsert(book.copyWith(title: 'Edited title'));

    await db.trackingRepository.commitTracking(
      activities: [activity],
      readerBookId: book.id,
      readerPatch: {
        'current_position': .4,
        'last_read_at': now.toIso8601String(),
        'reader_locator': {'version': 1},
        'reader_pages': {'number': 3, 'count': 8, 'estimated': false},
      },
    );

    final updated = (await db.getById(book.id))!;
    expect(updated.title, 'Edited title');
    expect(updated.customMetadata?['keep'], 'value');
    expect(updated.customMetadata?['reader_locator'], {'version': 1});
    expect(updated.customMetadata?['reader_pages'], {'number': 3, 'count': 8, 'estimated': false});
    expect(updated.currentPosition, .4);

    await db.trackingRepository.commitTracking(readerBookId: book.id, readerPatch: {'current_position': .5});
    expect((await db.getById(book.id))!.customMetadata?['reader_locator'], {'version': 1});

    final invalid = ReadingActivity(
      id: 'rollback',
      bookId: 'gone',
      bookTitle: 'Gone',
      startTime: now,
      endTime: now,
      createdAt: now,
    );

    await db.trackingRepository.commitTracking(
      activities: [invalid],
      readerBookId: 'gone',
      readerPatch: {'current_position': .2},
    );

    expect(await db.getById('gone'), isNull);

    await expectLater(
      db.trackingRepository.commitTracking(
        activities: [activity],
        book: updated.copyWith(title: 'Must roll back'),
        previousBook: updated,
        readerBookId: book.id,
        readerPatch: {'invalid_column': 'invalid'},
      ),
      throwsA(anything),
    );

    expect((await db.getById(book.id))!.title, 'Edited title');
    final snapshot = await db.watchLibrary().firstWhere((item) => item.activities.length == 2);
    expect(snapshot.activities.map((activity) => activity.id).toSet(), {'reading', 'rollback'});
    await db.close();
  });
}

void _archivedDeletionTests(Directory Function() directory, ReadingGoal goal, ReadingActivity activity, Book book) {
  PapyrusPowerSyncConnector uploadConnector(LibraryDatabase library, CapturingUploadRepository auth) =>
      PapyrusPowerSyncConnector(
        authRepository: auth,
        config: PapyrusApiConfig.fromEnvironment(),
        trackingSchemaVersion: () => library.trackingSchemaVersion,
        supportsArchivedGoalDeletion: () => library.supportsArchivedGoalDeletion,
      );

  for (final (queued, version) in [(false, 2), (true, 0), (true, 2)]) {
    test('archived period deletion survives discovery v$version, already queued $queued', () async {
      final path = '${directory().path}/archive.db';
      final db = PowerSyncDatabase(path: path, schema: papyrusAccountSchema);
      await db.initialize();

      final library = LibraryDatabase(db, () async {});
      await library.enableTracking(archivedGoalDeletion: queued);
      final period = GoalPeriodRecord(
        id: 'archived',
        goalId: goal.id,
        definition: goal.copyWith(isArchived: true, isActive: false, isRecurring: false),
      );

      await library.commitTracking(periods: [period], activities: [activity]);
      final auth = CapturingUploadRepository();
      final connector = uploadConnector(library, auth);
      await connector.uploadData(db);
      auth.batches.clear();
      await library.commitTracking(deleteArchivedPeriodId: period.id);
      await library.enableTracking(schemaVersion: version);
      await library.books.upsert(book);
      await connector.uploadData(db);
      expect(auth.batches.single.single['type'], 'books');
      auth.batches.clear();
      expect((await library.snapshot()).goalPeriods, isEmpty);
      await db.close();

      final reopened = PowerSyncDatabase(path: path, schema: papyrusAccountSchema);
      await reopened.initialize();
      addTearDown(reopened.close);
      final restored = LibraryDatabase(reopened, () async {});
      await restored.enableTracking(archivedGoalDeletion: true);
      await uploadConnector(restored, auth).uploadData(reopened);
      final deletion = auth.batches.single.single;
      expect((deletion['type'], deletion['op'], deletion['id']), ('goal_periods', 'DELETE', period.id));
      expect((await restored.snapshot()).activities.single.id, activity.id);
      expect(await reopened.getAll('SELECT * FROM tracking_staging'), isEmpty);
      expect(await reopened.getAll('SELECT * FROM ps_crud'), isEmpty);
    });
  }

  for (final queued in [false, true]) {
    test('archive precedes goal deletion after reconnect, already queued $queued', () async {
      final db = PowerSyncDatabase(path: '${directory().path}/goal.db', schema: papyrusAccountSchema);
      await db.initialize();
      addTearDown(db.close);
      final library = LibraryDatabase(db, () async {});
      final auth = CapturingUploadRepository();
      final connector = uploadConnector(library, auth);
      await library.enableTracking(archivedGoalDeletion: true);
      await library.commitTracking(goals: [goal]);
      await connector.uploadData(db);
      auth.batches.clear();

      final archived = goal.copyWith(
        isArchived: true,
        isActive: false,
        rules: [
          GoalRule(
            at: goal.createdAt.add(const Duration(hours: 1)),
            target: goal.targetValue,
            active: false,
            archived: true,
          ),
        ],
      );
      if (!queued) await library.enableTracking(schemaVersion: 0);
      await library.commitTracking(goals: [archived]);
      await library.commitTracking(deleteGoalId: goal.id);
      await library.enableTracking();
      await connector.uploadData(db);
      expect(auth.batches.expand((batch) => batch).where((op) => op['op'] == 'DELETE'), isEmpty);
      expect((await library.snapshot()).goals, isEmpty);
      auth.batches.clear();

      await library.enableTracking(archivedGoalDeletion: true);
      await connector.uploadData(db);
      final batch = auth.batches.single;
      expect(batch.map((entry) => entry['op']), [queued ? 'PUT' : 'PATCH', 'DELETE']);
      expect(batch.first['data']['payload']['is_archived'], isTrue);
      expect(batch.last['id'], goal.id);
      expect((await library.snapshot()).goals, isEmpty);
      expect(await db.getAll('SELECT * FROM tracking_staging'), isEmpty);
    });
  }
}
