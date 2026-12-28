import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/services/book_delete_cleanup_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('deleteBooksWithMediaCleanup removes media after deleting the book', () async {
    final prefs = await SharedPreferences.getInstance();
    final repository = InMemoryBookRepository();
    final dataStore = DataStore(bookRepository: repository);
    final queue = MediaUploadQueue(prefs);
    await queue.activateScope(MediaStorageScope(profileKey: 'official', userId: 'user-1'));

    final book = Book(
      id: 'book-1',
      title: 'Book',
      author: 'Author',
      coverMediaId: 'cover-1',
      addedAt: DateTime.utc(2026),
    );

    final deletedLocalFiles = <String>[];
    final deletedCovers = <String>[];
    await repository.upsert(book);
    await pumpEventQueue();
    await queue.enqueueBookFile(book: book, filename: 'book.epub', contentType: 'application/epub+zip');

    await deleteBooksWithMediaCleanup(
      dataStore: dataStore,
      mediaUploadQueue: queue,
      bookIds: {book.id},
      deleteBookFiles: (ids, _) async {
        final bookId = ids.single;
        expect(dataStore.getBook(bookId), isNull);
        deletedLocalFiles.add(bookId);
      },
      deletePendingCover: (bookId) async => deletedCovers.add('pending:$bookId'),
      deleteGuestCover: (bookId) async => deletedCovers.add('guest:$bookId'),
      deleteCoverFile: (mediaId) async => deletedCovers.add('cached:$mediaId'),
    );

    expect(queue.pendingTasks, isEmpty);
    expect(deletedLocalFiles, [book.id]);
    expect(deletedCovers, ['pending:${book.id}', 'guest:${book.id}', 'cached:cover-1']);
    expect(dataStore.getBook(book.id), isNull);
    expect(await repository.getById(book.id), isNull);
  });

  test('a library switch during deletion protects the next account’s queue and files', () async {
    final prefs = await SharedPreferences.getInstance();
    final queue = MediaUploadQueue(prefs);
    final store = DataStore();
    final book = Book(id: 'shared-id', title: 'Book', author: 'Author', addedAt: DateTime.utc(2026));
    await store.addBookAndWait(book);
    await queue.activateScope(MediaStorageScope(profileKey: 'official', userId: 'first'));

    store.beforeBookDelete = (_) async {
      await queue.activateScope(MediaStorageScope(profileKey: 'official', userId: 'second'));
      await queue.enqueueBookFile(book: book, filename: 'second.epub', contentType: 'application/epub+zip');
    };

    final cleanup = <String>[];

    await deleteBooksWithMediaCleanup(
      dataStore: store,
      mediaUploadQueue: queue,
      bookIds: {book.id},
      deleteBookFiles: (ids, _) async => cleanup.addAll(ids),
      deletePendingCover: (id) async => cleanup.add(id),
    );

    expect(queue.pendingTasks.single.bookId, book.id);
    expect(cleanup, isEmpty);
  });
}
