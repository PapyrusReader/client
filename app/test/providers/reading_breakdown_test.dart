import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/shelf.dart';
import 'package:papyrus/providers/book_statistics.dart';
import 'package:papyrus/providers/statistics_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('changing every library book replaces its groups without counting old activity as extra books', () async {
    final now = DateTime(2026, 12, 27, 12);
    final store = DataStore()
      ..loadData(
        books: [
          for (final id in ['read', 'unread'])
            Book(id: id, title: id, author: 'A', fileFormat: BookFormat.pdf, addedAt: now),
        ],
        shelves: [Shelf(id: 's', name: 'Study', createdAt: now, updatedAt: now)],
      );
    addTearDown(store.dispose);
    await store.commitTracking(
      activities: [
        for (final id in ['read', 'removed'])
          ReadingActivity(
            id: id,
            bookId: id,
            bookTitle: id,
            startTime: now.subtract(const Duration(minutes: 5)),
            endTime: now,
            pages: 4,
            createdAt: now,
          ),
      ],
    );
    final provider = StatisticsProvider(now: () => now)..attach(store);
    addTearDown(provider.dispose);

    void checkGroups(List<String> labels) {
      for (final category in ReadingCategory.values) {
        final data = provider.readingGroups(category, BreakdownMetric.books);
        final group = data.groups.single;
        expect(group.label, labels[category.index]);
        expect(group.value, 2);
        expect(data.total, 2);
        expect(data.overlaps, isFalse);
        final books = provider.booksForGroup(group);
        expect(books.map((row) => row.id), unorderedEquals(['read', 'unread']));
        expect(books.singleWhere((row) => row.id == 'unread').sessions, isEmpty);
      }
    }

    checkGroups(['Unspecified', 'A', 'PDF', 'No shelf']);
    for (final book in store.books) {
      await store.updateBookAndWait(
        book.copyWith(author: 'B', fileFormat: BookFormat.epub, customMetadata: {'genre': 'Programming'}),
        previous: book,
      );
      await store.addBookToShelf(book.id, 's');
    }
    checkGroups(['Programming', 'B', 'EPUB', 'Study']);
    final pages = provider.readingGroups(ReadingCategory.genre, BreakdownMetric.pages);
    expect(pages.total, 8);
    expect(pages.groups.singleWhere((group) => group.label == 'Programming').value, 4);
    provider.setCustomDateRange(DateTime(2026, 11), DateTime(2026, 11, 2));
    checkGroups(['Programming', 'B', 'EPUB', 'Study']);
    expect(provider.readingGroups(ReadingCategory.genre, BreakdownMetric.time).total, 0);
  });
}
