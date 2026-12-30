import '../support/disposable_sync_accounts.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/auth/auth_repository.dart';
import 'package:papyrus/auth/papyrus_api_config.dart';
import 'package:papyrus/auth/token_store.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/annotation.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/bookmark.dart';
import 'package:papyrus/models/note.dart';
import 'package:papyrus/models/shelf.dart';
import 'package:papyrus/models/tag.dart';
import 'package:papyrus/powersync/papyrus_powersync_connector.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:uuid/uuid.dart';

class _MemoryRefreshStorage implements RefreshTokenStorage {
  String? token;

  @override
  Future<String?> read() async => token;

  @override
  Future<void> write(String refreshToken) async => token = refreshToken;

  @override
  Future<void> delete() async => token = null;
}

class _DiagnosticClient extends http.BaseClient {
  final http.Client _client = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _client.send(request);

    if (response.statusCode < 400 || !request.url.path.endsWith('/powersync-upload')) {
      return response;
    }

    final body = await response.stream.toBytes();
    stderr.writeln('Sync upload failed (${response.statusCode}): ${utf8.decode(body)}');
    return http.StreamedResponse(Stream.value(body), response.statusCode, headers: response.headers, request: request);
  }

  @override
  void close() => _client.close();
}

Future<void> _eventually(Future<bool> Function() condition, String description) async {
  final deadline = DateTime.now().add(const Duration(seconds: 90));

  while (DateTime.now().isBefore(deadline)) {
    if (await condition()) {
      return;
    }

    await Future<void>.delayed(const Duration(milliseconds: 100));
  }

  fail('Timed out: $description');
}

Future<({String bookId, String shelfId, String tagId, String noteId, String annotationId, String bookmarkId})>
_seedLibrary(PapyrusPowerSyncService first, DataStore observer) async {
  final bookId = const Uuid().v4();
  final shelfId = const Uuid().v4();
  final tagId = const Uuid().v4();
  final noteId = const Uuid().v4();
  final annotationId = const Uuid().v4();
  final bookmarkId = const Uuid().v4();
  final now = DateTime.now().toUtc();

  // Warm both indexes before receiving any membership changes.
  expect(observer.getShelfIdsForBook(bookId), isEmpty);
  expect(observer.getBookCountForTag(tagId), 0);

  await first.upsert(
    Book(
      id: bookId,
      title: 'Live book',
      author: 'Author',
      addedAt: now,
      publicationDate: DateTime.utc(2020),
      isPhysical: true,
      physicalLocation: 'Room A',
    ),
  );

  await first.shelves.upsert(Shelf(id: shelfId, name: 'Shelf', createdAt: now, updatedAt: now));
  await first.tags.upsert(Tag(id: tagId, name: 'Topic', colorHex: '#123456', createdAt: now));
  await first.notes.upsert(Note(id: noteId, bookId: bookId, title: 'Note', content: 'Original', createdAt: now));

  await first.bookmarks.upsert(
    Bookmark(
      id: bookmarkId,
      bookId: bookId,
      position: 0.15,
      pageNumber: 15,
      chapterTitle: 'Chapter',
      note: 'Original bookmark',
      createdAt: now,
    ),
  );

  await first.annotations.upsert(
    Annotation(
      id: annotationId,
      bookId: bookId,
      selectedText: 'Quote',
      location: const BookLocation(pageNumber: 3),
      note: 'Attached',
      createdAt: now,
    ),
  );

  await first.memberships.updateMemberships(bookIds: {bookId}, shelfIds: [shelfId], tagIds: [tagId]);

  return (
    bookId: bookId,
    shelfId: shelfId,
    tagId: tagId,
    noteId: noteId,
    annotationId: annotationId,
    bookmarkId: bookmarkId,
  );
}

void main() {
  test(
    'live devices converge after offline restart and isolate another account',
    () async {
      final directory = await Directory.systemTemp.createTemp('papyrus-live-library-');
      final client = _DiagnosticClient();
      final config = PapyrusApiConfig(serverBaseUri: Uri.parse('http://localhost:8080'));

      AuthRepository auth() => AuthRepository(
        apiClient: AuthApiClient(config: config, httpClient: client),
        tokenStore: TokenStore(_MemoryRefreshStorage()),
      );

      final firstAuth = auth();
      final secondAuth = auth();
      final otherAuth = auth();
      requireDisposableSyncAccounts();
      const email = syncOwnerEmail;
      const password = syncPassword;

      final owner = await firstAuth.login(
        email: email,
        password: password,
        clientType: 'desktop',
      );

      await secondAuth.login(email: email, password: password, clientType: 'desktop');

      final other = await otherAuth.login(
        email: syncOtherEmail,
        password: password,
        clientType: 'desktop',
      );

      PapyrusPowerSyncService device(String name, AuthRepository repository, {bool connect = true}) {
        late PapyrusPowerSyncService result;

        result = PapyrusPowerSyncService(
          connectAuthenticated: connect,
          connectorFactory: () => PapyrusPowerSyncConnector(
            authRepository: repository,
            config: config,
            onUploadComplete: () => result.refreshBookMetadataSyncState(),
          ),
          pathResolver: (_, _, _) async => '${directory.path}/$name.db',
        );

        return result;
      }

      final first = device('one', firstAuth);
      var second = device('two', secondAuth);
      final outsider = device('other', otherAuth);
      final library = DataStore(bookRepository: second);

      try {
        await first.activateAuthenticated(owner.user.userId);
        await second.activateAuthenticated(owner.user.userId);
        await outsider.activateAuthenticated(other.user.userId);

        final (:bookId, :shelfId, :tagId, :noteId, :annotationId, :bookmarkId) = await _seedLibrary(first, library);

        await _eventually(
          () async => await second.bookTags.getById('$bookId:$tagId') != null,
          'all domain rows reach device two',
        );

        await _eventually(
          () async => library.getShelfIdsForBook(bookId).contains(shelfId) && library.getBookCountForTag(tagId) == 1,
          'the watched library shows new memberships',
        );

        expect(library.getShelf(shelfId)?.coverPreviews.single.bookId, bookId);
        expect((await second.shelves.getById(shelfId))?.name, 'Shelf');
        expect((await second.tags.getById(tagId))?.name, 'Topic');
        expect((await second.annotations.getById(annotationId))?.note, 'Attached');
        expect((await second.getById(bookId))?.publicationDate, DateTime.utc(2020));
        expect(await second.bookShelves.getById('$bookId:$shelfId'), isNotNull);

        await _eventually(
          () async => await second.bookmarks.getById(bookmarkId) != null,
          'bookmark reaches device two',
        );

        expect((await second.bookmarks.getById(bookmarkId))?.pageNumber, 15);
        await second.setOnline(false);
        final baselineNote = (await second.notes.getById(noteId))!;
        final baselineBook = (await second.getById(bookId))!;
        final baselineBookmark = (await second.bookmarks.getById(bookmarkId))!;
        await second.bookmarks.upsert(baselineBookmark.copyWith(note: null), previous: baselineBookmark);
        await second.notes.upsert(baselineNote.copyWith(content: 'Offline edit'), previous: baselineNote);

        await second.scopedBooks.update(
          baselineBook.copyWith(physicalLocation: 'Room B', isFavorite: true),
          previous: baselineBook,
        );

        await library.disposeBookRepository();
        await second.close();
        second = device('two', secondAuth, connect: false);
        await second.activateAuthenticated(owner.user.userId);
        await library.attachBookRepository(second);
        await _eventually(() async => library.getBookCountForShelf(shelfId) == 1, 'offline shelf after restart');
        expect(library.getShelfIdsForBook(bookId), [shelfId]);
        expect((await second.notes.getById(noteId))?.content, 'Offline edit');
        expect((await second.bookmarks.getById(bookmarkId))?.note, isNull);
        expect((await second.getById(bookId))?.isFavorite, isTrue);
        final currentNote = (await first.notes.getById(noteId))!;
        final currentBook = (await first.getById(bookId))!;
        await first.notes.upsert(currentNote.copyWith(title: 'Remote title'), previous: currentNote);
        await first.scopedBooks.update(currentBook.copyWith(lentTo: 'Reader'), previous: currentBook);
        final onlineBookmark = (await first.bookmarks.getById(bookmarkId))!;
        await first.bookmarks.upsert(onlineBookmark.copyWith(colorHex: '#2196F3'), previous: onlineBookmark);
        await _eventually(() async => !first.syncState.hasPendingWrites, 'online writes upload');
        await second.setOnline(true);

        await _eventually(
          () async => (await first.notes.getById(noteId))?.content == 'Offline edit',
          'offline writes upload after restart',
        );

        await _eventually(
          () async => (await second.notes.getById(noteId))?.title == 'Remote title',
          'different fields merge',
        );

        expect((await first.getById(bookId))?.physicalLocation, 'Room B');
        await _eventually(() async => (await second.getById(bookId))?.lentTo == 'Reader', 'promoted book fields merge');

        await _eventually(
          () async => (await first.getById(bookId))?.isFavorite == true,
          'favorite syncs after restart',
        );

        await _eventually(
          () async =>
              (await first.bookmarks.getById(bookmarkId))?.note == null &&
              (await second.bookmarks.getById(bookmarkId))?.colorHex == '#2196F3',
          'bookmark fields merge after restart',
        );

        await second.setOnline(false);
        final offlineNote = (await second.notes.getById(noteId))!;
        await second.notes.upsert(offlineNote.copyWith(content: 'Last accepted'), previous: offlineNote);
        final onlineNote = (await first.notes.getById(noteId))!;
        await first.notes.upsert(onlineNote.copyWith(content: 'First accepted'), previous: onlineNote);
        final beforeClear = (await first.getById(bookId))!;
        await first.scopedBooks.update(beforeClear.copyWith(clearLentTo: true), previous: beforeClear);
        await _eventually(() async => !first.syncState.hasPendingWrites, 'first competing edit uploads');
        await second.setOnline(true);

        await _eventually(
          () async => (await first.notes.getById(noteId))?.content == 'Last accepted',
          'same-field conflicts follow server acceptance order',
        );

        await _eventually(() async => (await second.getById(bookId))?.lentTo == null, 'explicit null clears remotely');
        final topic = (await first.tags.getById(tagId))!;
        await first.tags.upsert(topic.copyWith(name: 'Renamed topic'), previous: topic);
        final annotation = (await first.annotations.getById(annotationId))!;
        await first.annotations.upsert(annotation.copyWith(note: 'Edited attachment'), previous: annotation);
        await first.memberships.updateMemberships(bookIds: {bookId}, shelfIds: [], previousShelfIds: {shelfId});

        await _eventually(
          () async =>
              await second.bookShelves.getById('$bookId:$shelfId') == null &&
              (await second.tags.getById(tagId))?.name == 'Renamed topic' &&
              (await second.annotations.getById(annotationId))?.note == 'Edited attachment',
          'membership removal and topic/annotation edits propagate',
        );

        await _eventually(
          () async => library.getShelf(shelfId)?.bookCount == 0 && library.getShelfIdsForBook(bookId).isEmpty,
          'the watched library removes the book from its shelf',
        );

        expect(library.getShelf(shelfId)?.coverPreviews, isEmpty);
        expect(library.getBooksWithTag(tagId).single.id, bookId);
        await _eventually(() async => outsider.syncState.lastSyncedAt != null, 'other account checkpoint');
        expect(await outsider.getById(bookId), isNull);
        expect(await outsider.notes.getById(noteId), isNull);
        expect(await outsider.shelves.getById(shelfId), isNull);
        expect(await outsider.tags.getById(tagId), isNull);
        expect(await outsider.annotations.getById(annotationId), isNull);
        expect(await outsider.bookmarks.getById(bookmarkId), isNull);
        expect(await outsider.bookShelves.getById('$bookId:$shelfId'), isNull);
        expect(await outsider.bookTags.getById('$bookId:$tagId'), isNull);
        await second.setOnline(false);
        final stale = (await second.notes.getById(noteId))!;
        await second.notes.upsert(stale.copyWith(content: 'Stale after deletion'), previous: stale);
        final staleBookmark = (await second.bookmarks.getById(bookmarkId))!;
        await second.bookmarks.upsert(staleBookmark.copyWith(note: 'Stale bookmark'), previous: staleBookmark);
        await first.delete(bookId);
        await _eventually(() async => !first.syncState.hasPendingWrites, 'book deletion uploads');
        await second.setOnline(true);

        await _eventually(
          () async => await second.getById(bookId) == null && await second.notes.getById(noteId) == null,
          'deletion wins against offline edit',
        );

        expect(await second.annotations.getById(annotationId), isNull);

        await _eventually(
          () async => await second.bookmarks.getById(bookmarkId) == null,
          'bookmark deletion defeats stale edits',
        );

        expect(await second.bookShelves.getById('$bookId:$shelfId'), isNull);
        expect(await second.bookTags.getById('$bookId:$tagId'), isNull);
        await _eventually(() async => !second.syncState.hasPendingWrites, 'stale write queue drains');

        await _eventually(
          () async => library.getBook(bookId) == null && library.getBooksWithTag(tagId).isEmpty,
          'the watched library drops deleted books and topic memberships',
        );

        await first.shelves.delete(shelfId);
        await first.tags.delete(tagId);
        await _eventually(() async => !first.syncState.hasPendingWrites, 'cleanup uploads');
      } finally {
        await library.disposeBookRepository();
        library.dispose();
        await first.close();
        await second.close();
        await outsider.close();

        await firstAuth.deleteAccount();
        await otherAuth.deleteAccount();
        client.close();
        await directory.delete(recursive: true);
      }
    },
    skip: Platform.environment['PAPYRUS_LIVE_SYNC'] != '1',
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
