import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/goal_period_record.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/widgets/statistics/activity_search_filter.dart';
import 'package:papyrus/widgets/statistics/statistics_activity_tab.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets('large filters load options as needed when opened, scrolled and searched', _lazyOptions);
  testWidgets('activity can search authors and historical goals and clear each filter independently', _activityFilters);
}

Future<void> _lazyOptions(WidgetTester tester) async {
  var visited = 0;
  String? selected;

  Iterable<ActivityFilterOption> options(String query) sync* {
    for (var index = 0; index < 20000; index++) {
      visited++;
      final title = 'Book $index';

      if (title.toLowerCase().contains(query)) {
        yield (id: '$index', title: title, detail: '');
      }
    }
  }

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ActivitySearchFilter(
          width: 220,
          label: 'Book',
          resetLabel: 'Any',
          selectedId: null,
          selectedLabel: null,
          options: options,
          onChanged: (id) => selected = id,
        ),
      ),
    ),
  );

  expect(visited, 0);
  await tester.tap(find.text('Any'));
  await tester.pumpAndSettle();
  final initial = visited;
  expect(initial, inInclusiveRange(1, 50));
  await tester.drag(find.text('Book 1'), const Offset(0, -580));
  await tester.pumpAndSettle();
  expect(visited, greaterThan(initial));
  expect(visited, lessThan(100));
  await tester.enterText(find.byType(TextField), 'missing');
  await tester.pumpAndSettle();
  expect(find.text('No books found'), findsOneWidget);
  await tester.enterText(find.byType(TextField), '  BOOK 19999  ');
  await tester.pumpAndSettle();
  await tester.tap(find.text('Book 19999'));
  await tester.pumpAndSettle();
  expect(selected, '19999');
  expect(find.byType(TextField), findsNothing);
}

Future<void> _activityFilters(WidgetTester tester) async {
  final now = DateTime.utc(2026, 12, 27);
  final goal = ReadingGoal(
    id: 'previous',
    title: 'Winter reading',
    type: GoalType.books,
    targetValue: 3,
    period: GoalPeriod.yearly,
    startDate: DateTime.utc(2025),
    endDate: DateTime.utc(2026),
  );

  final store = DataStore()
    ..loadData(
      books: [Book(id: 'a', title: 'Lumen', author: 'A. Writer', addedAt: now)],
    );
  addTearDown(store.dispose);

  await store.commitTracking(
    periods: [
      GoalPeriodRecord(id: 'first', goalId: goal.id, definition: goal),
      GoalPeriodRecord(id: 'second', goalId: goal.id, definition: goal),
    ],
  );

  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: store,
      child: MaterialApp(
        home: Scaffold(body: StatisticsActivityTab(now: () => now)),
      ),
    ),
  );
  await tester.pumpAndSettle();

  Future<void> select(String label, String query, String result) async {
    final field = find.widgetWithText(ActivitySearchFilter, label);
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), query);
    await tester.pumpAndSettle();
    await tester.tap(find.text(result).last);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ActivitySearchFilter, result), findsOneWidget);
  }

  await select('Goal', 'WINTER', 'Winter reading');
  await select('Book', 'writer', 'Lumen');
  await select('Goal', '', 'Whole library');
  expect(find.widgetWithText(ActivitySearchFilter, 'Lumen'), findsOneWidget);
  await select('Book', '', 'Any');
  expect(tester.takeException(), isNull);
}
