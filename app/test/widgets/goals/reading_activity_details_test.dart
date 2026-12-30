import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/providers/goals_provider.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:papyrus/widgets/book_details/book_cover_image.dart';
import 'package:papyrus/widgets/goals/goal_controls.dart';
import 'package:papyrus/widgets/goals/log_reading_sheet.dart';
import 'package:papyrus/widgets/shared/searchable_book_field.dart';

void main() {
  for (final width in [390.0, 1200.0]) {
    testWidgets('activity presents book metadata and a single safe footer at $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 1000);
      tester.view.padding = const FakeViewPadding(bottom: 48);
      tester.view.viewPadding = const FakeViewPadding(bottom: 48);
      addTearDown(tester.view.reset);
      final now = DateTime.now().toUtc();
      final book = Book(id: 'book', title: 'Alice’s Adventures in Wonderland', author: 'Lewis Carroll', addedAt: now);

      final entry = ReadingActivity(
        id: 'entry',
        bookId: book.id,
        bookTitle: book.title,
        kind: 'completion',
        startTime: now,
        endTime: now,
        createdAt: now,
        note: 'A lovely ending.',
      );

      final store = DataStore()..loadData(books: [book]);
      await store.commitTracking(activities: [entry]);
      tester.platformDispatcher.textScaleFactorTestValue = width < 500 ? 2 : 1;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _openActivity(tester, store, entry, theme: AppTheme.dark);
      expect(find.text(book.author), findsOneWidget);
      expect(find.byType(CoverImagePreview), findsOneWidget);
      expect(find.text('Completed book'), findsOneWidget);
      expect(find.text('Note'), findsOneWidget);
      expect(find.text(entry.note!), findsOneWidget);
      expect(find.text('Cancel'), findsNothing);
      final done = find.widgetWithText(FilledButton, 'Done');
      expect(done.hitTestable(), findsOneWidget);
      expect(tester.getRect(done).bottom, lessThanOrEqualTo(952));
      final deleteActivity = find.text('Delete activity');
      expect(deleteActivity.hitTestable(), findsOneWidget);
      await tester.tap(deleteActivity);
      await tester.pumpAndSettle();
      expect(find.text('Delete activity?'), findsOneWidget);
      final confirm = find.widgetWithText(FilledButton, 'Delete');
      expect(tester.widget<FilledButton>(confirm).style?.backgroundColor?.resolve({}), AppTheme.dark.colorScheme.error);
      expect(
        FilledButtonTheme.of(tester.element(confirm)).style?.minimumSize,
        AppTheme.dark.filledButtonTheme.style?.minimumSize,
      );
      await tester.tap(confirm);
      await tester.pumpAndSettle();

      expect(
        store.readingActivities.any((activity) => activity.kind == 'reversal' && activity.correctionOf == entry.id),
        isTrue,
      );

      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('updating activity keeps the footer height and saves to the original book', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1000);
    addTearDown(tester.view.reset);
    final now = DateTime.now().toUtc();
    final book = Book(id: 'alice', title: 'Alice’s Adventures in Wonderland', author: 'Lewis Carroll', addedAt: now);

    final entry = ReadingActivity(
      id: 'entry',
      bookId: book.id,
      bookTitle: book.title,
      kind: 'completion',
      startTime: now,
      endTime: now,
      createdAt: now,
    );

    final store = DataStore()..loadData(books: [book]);
    await store.commitTracking(activities: [entry]);
    await _openActivity(tester, store, entry, theme: AppTheme.dark.copyWith(visualDensity: VisualDensity.compact));
    double height(Finder button) =>
        tester.getSize(find.descendant(of: button, matching: find.byType(Material)).first).height;

    final doneHeight = height(find.widgetWithText(FilledButton, 'Done'));
    await tester.tap(find.text('Update activity'));
    await tester.pumpAndSettle();
    expect(find.text('Update activity'), findsOneWidget);
    expect(height(find.widgetWithText(OutlinedButton, 'Cancel')), doneHeight);
    expect(height(find.widgetWithText(FilledButton, 'Update')), doneHeight);
    expect(find.byType(SearchableBookField), findsNothing);
    expect(find.byIcon(Icons.search), findsNothing);
    expect(find.descendant(of: find.byType(LogReadingSheet), matching: find.text(book.title)), findsOneWidget);
    expect(find.text(book.author), findsOneWidget);
    expect(find.byType(CoverImagePreview), findsOneWidget);

    final note = find.byWidgetPredicate(
      (widget) => widget is TextField && widget.decoration?.labelText == 'Note (optional)',
    );

    await tester.enterText(note, 'Updated note');
    await tester.tap(find.widgetWithText(FilledButton, 'Update'));
    await tester.pumpAndSettle();

    expect(
      store.readingActivities.where((activity) => activity.kind == 'reversal' && activity.correctionOf == entry.id),
      hasLength(1),
    );

    final replacement = store.readingActivities.singleWhere((activity) => activity.note == 'Updated note');
    expect(replacement.bookId, book.id);
    expect(replacement.kind, 'completion');
    expect(tester.takeException(), isNull);
  });

  testWidgets('removed book shows its retained author, cover and session details without editing', (tester) async {
    final entry = _removedEntry(source: 'manual');
    final book = Book(
      id: entry.bookId,
      title: entry.bookTitle,
      author: 'A. Writer',
      coverMediaId: 'retained-cover',
      addedAt: entry.createdAt,
    );
    final store = DataStore()..loadData(books: [book]);
    await store.commitTracking(activities: [entry]);
    await store.deleteBookAndWait(book.id);
    await _openActivity(tester, store, entry, theme: AppTheme.light);
    expect(find.text(entry.bookTitle), findsWidgets);
    expect(find.text(book.author), findsOneWidget);
    expect(tester.widget<CoverImagePreview>(find.byType(CoverImagePreview)).mediaId, book.coverMediaId);
    expect(find.text('01:45 – 01:46'), findsOneWidget);
    expect(find.text('34 sec'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Delete activity'), findsOneWidget);
    expect(find.byTooltip('Removed from library'), findsOneWidget);
    expect(find.text('Update activity'), findsNothing);
    expect(find.text('Cancel'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a reader entry without a retained book falls back to its recorded title', (tester) async {
    final entry = _removedEntry(source: 'reader');
    await _openActivity(tester, DataStore(), entry, theme: AppTheme.light);
    expect(find.text(entry.bookTitle), findsWidgets);
    expect(find.text('Unknown author'), findsOneWidget);
    expect(find.text('34 sec'), findsOneWidget);
    expect(find.byTooltip('Removed from library'), findsOneWidget);
  });
}

Future<void> _openActivity(
  WidgetTester tester,
  DataStore store,
  ReadingActivity entry, {
  required ThemeData theme,
}) async {
  final provider = GoalsProvider(watchClock: false)..attach(store);
  addTearDown(provider.dispose);
  addTearDown(store.dispose);

  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Scaffold(
        body: GoalControls(
          child: ReadingActivityTile(activity: entry, provider: provider),
        ),
      ),
    ),
  );

  await tester.tap(find.text(entry.bookTitle));
  await tester.pumpAndSettle();
}

ReadingActivity _removedEntry({required String source}) {
  final now = DateTime(2026, 12, 23, 1, 46).toUtc();

  return ReadingActivity(
    id: 'entry',
    bookId: 'removed',
    bookTitle: 'Remembered book',
    source: source,
    pages: source == 'manual' ? 2 : 0,
    startTime: now.subtract(const Duration(seconds: 34)),
    endTime: now,
    createdAt: now,
  );
}
