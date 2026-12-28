import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/goal_period_record.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/pages/goals_page.dart';

import '../helpers/test_helpers.dart';

void main() {
  final now = DateTime.utc(2026, 12, 28, 12);

  final goal = ReadingGoal(
    id: 'goal',
    title: 'Archived daily goal',
    type: GoalType.books,
    targetValue: 1,
    period: GoalPeriod.daily,
    startDate: now.subtract(const Duration(hours: 12)),
    endDate: now.add(const Duration(hours: 12)),
    isArchived: true,
    isActive: false,
    isRecurring: false,
  );

  testWidgets('deleting a restorable archived goal does not recreate an archived entry', (tester) async {
    final store = DataStore()..loadData(readingGoals: [goal]);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      createTestPage(
        page: GoalsPage.history(now: () => now),
        dataStore: store,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archived daily goal'));
    await tester.pumpAndSettle();
    expect(find.text('Restore goal'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete archived goal?'), findsOneWidget);
    expect(find.text('This entry will be removed from goal history.'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(store.goalDefinitions, isEmpty);
    expect(store.goalPeriods, isEmpty);
    expect(find.text('No goal history yet'), findsOneWidget);
  });

  testWidgets('deleting a saved archived entry keeps earlier periods', (tester) async {
    final store = DataStore()..loadData();
    addTearDown(store.dispose);
    final earlier = goal.copyWith(
      title: 'Earlier period',
      startDate: goal.startDate.subtract(const Duration(days: 1)),
      endDate: goal.startDate,
      isArchived: false,
    );

    await store.commitTracking(
      periods: [
        GoalPeriodRecord(id: 'previous', goalId: goal.id, definition: earlier),
        GoalPeriodRecord(
          id: 'archived',
          goalId: goal.id,
          definition: goal.copyWith(endDate: now),
        ),
      ],
    );

    await tester.pumpWidget(
      createTestPage(
        page: GoalsPage.history(now: () => now),
        dataStore: store,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archived daily goal'));
    await tester.pumpAndSettle();
    final delete = find.widgetWithText(OutlinedButton, 'Delete');
    await tester.tap(delete);
    await tester.pumpAndSettle();
    expect(find.text('This entry will be removed from goal history.'), findsOneWidget);
    final confirm = find.widgetWithText(FilledButton, 'Delete');
    final colors = Theme.of(tester.element(confirm)).colorScheme;
    final style = tester.widget<FilledButton>(confirm).style!;
    expect(style.backgroundColor?.resolve({}), colors.error);
    expect(style.foregroundColor?.resolve({}), colors.onError);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(store.goalPeriods, hasLength(2));
    await tester.tap(delete);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(store.goalPeriods.single.id, 'previous');
    expect(find.text('Archived daily goal'), findsNothing);
    await tester.tap(find.text('Earlier period'));
    await tester.pumpAndSettle();
    expect(delete, findsNothing);
    expect(find.text('Done'), findsOneWidget);
  });
}
