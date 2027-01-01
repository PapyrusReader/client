import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/providers/dashboard_provider.dart';
import 'package:papyrus/providers/goals_provider.dart';
import 'package:papyrus/providers/statistics_provider.dart';

class _History extends Fake implements ActivityRepository {
  final ranges = <GoalRange>[];
  bool fail = false;
  Completer<List<ReadingActivity>>? pending;

  @override
  Future<Map<DateTime, int>> dailyMicroseconds(String timezone, DateTime now) async => {};

  @override
  Future<List<ReadingActivity>> entries({GoalRange? range, String? bookId, Set<String>? ids}) async {
    if (fail) throw StateError('History unavailable');
    if (pending != null) return pending!.future;
    ranges.add(range!);
    final start = range.start;
    return [
      ReadingActivity(
        id: 'entry',
        bookId: 'book',
        bookTitle: 'A book',
        startTime: start,
        endTime: start.add(const Duration(minutes: 5)),
        createdAt: start,
      ),
    ];
  }
}

class _Store extends DataStore {
  @override
  final _History history = _History();
}

void main() {
  testWidgets('a failed month load clears the week before retrying', (tester) async {
    final now = DateTime(2026, 12, 24, 12);
    final store = _Store()..loadData();
    final entry = ReadingActivity(
      id: 'entry',
      bookId: 'book',
      bookTitle: 'A book',
      startTime: now.subtract(const Duration(minutes: 5)),
      endTime: now,
      createdAt: now,
    );

    store.history.pending = Completer<List<ReadingActivity>>()..complete([entry]);
    final statistics = StatisticsProvider(now: () => now)..attach(store);
    addTearDown(store.dispose);
    addTearDown(statistics.dispose);
    await tester.pump();
    expect(statistics.totalReadingSeconds, 300);

    store.history.fail = true;
    statistics.setPeriod(StatsPeriod.month);
    await tester.pump();
    expect(statistics.error, 'Unable to load statistics.');
    expect(statistics.isLoading, isFalse);
    expect(statistics.hasResults, isFalse);
    expect(statistics.bookStats, isEmpty);
    expect(statistics.readingTimeData, isEmpty);
    expect(statistics.previous, isNull);

    store.history.fail = false;
    final retry = statistics.refresh();
    expect(statistics.hasResults, isFalse);
    await tester.pump();
    await retry;
    expect(statistics.error, isNull);
    expect(statistics.selectedPeriod, StatsPeriod.month);
    expect(statistics.totalReadingSeconds, 300);
  });

  testWidgets('a synchronous library switch invalidates pending overview results', (tester) async {
    final now = DateTime(2026, 12, 24, 12);
    final previous = _Store()..loadData();
    final current = DataStore()..loadData();
    final pending = Completer<List<ReadingActivity>>();
    previous.history.pending = pending;
    final statistics = StatisticsProvider(now: () => now)..attach(previous);
    addTearDown(previous.dispose);
    addTearDown(current.dispose);
    addTearDown(statistics.dispose);
    await tester.pump();
    expect(statistics.isLoading, isTrue);

    statistics.attach(current);
    pending.complete([
      ReadingActivity(
        id: 'old-entry',
        bookId: 'old-book',
        bookTitle: 'Previous library',
        startTime: now.subtract(const Duration(minutes: 5)),
        endTime: now,
        createdAt: now,
      ),
    ]);
    await tester.pump();
    expect(statistics.bookStats, isEmpty);
    expect(statistics.totalReadingSeconds, 0);
    expect(statistics.isLoading, isFalse);
    expect(statistics.error, isNull);
  });

  test('the dashboard skips expired goals and the gap between a past week and today', () async {
    final expired = ReadingGoal(
      id: 'expired',
      type: GoalType.minutes,
      targetValue: 30,
      period: GoalPeriod.custom,
      isRecurring: false,
      startDate: DateTime.utc(2010),
      endDate: DateTime.utc(2011),
    );
    final store = _Store()..loadData(readingGoals: [expired]);
    final dashboard = DashboardProvider()..attach(store);
    addTearDown(store.dispose);
    addTearDown(dashboard.dispose);
    await pumpEventQueue();
    expect(dashboard.activeGoals, isEmpty);
    expect(store.history.ranges.single.end.difference(store.history.ranges.single.start).inHours, lessThan(170));
    for (var week = 0; week < 5; week++) {
      dashboard.goToPreviousPeriod();
      await pumpEventQueue();
    }
    expect(store.history.ranges.last.end.isBefore(store.history.ranges.first.start), isTrue);
    expect(store.history.ranges.every((range) => range.end.difference(range.start).inHours < 170), isTrue);
  });

  test('dashboard drops the previous period on failure and recovers on navigation', () async {
    final store = _Store()..loadData();
    final dashboard = DashboardProvider()..attach(store);
    addTearDown(store.dispose);
    addTearDown(dashboard.dispose);
    await pumpEventQueue();
    expect(dashboard.weeklyActivity.first.readingMinutes, 5);

    store.history.fail = true;
    dashboard.goToPreviousPeriod();
    await pumpEventQueue();
    expect(dashboard.error, isNotNull);
    expect(dashboard.weeklyActivity, isEmpty);

    store.history.fail = false;
    dashboard.goToNextPeriod();
    await pumpEventQueue();
    expect(dashboard.error, isNull);
    expect(dashboard.weeklyActivity.first.readingMinutes, 5);
  });

  test('goal progress recovers independently of saving periods and switching libraries', () async {
    final now = DateTime.utc(2026, 12, 24, 12);
    final goal = ReadingGoal(
      id: 'goal',
      type: GoalType.minutes,
      targetValue: 30,
      period: GoalPeriod.daily,
      startDate: DateTime.utc(2026, 12, 24),
      endDate: DateTime.utc(2026, 12, 25),
    );

    final store = _Store()..loadData(readingGoals: [goal]);
    final other = DataStore()..loadData();
    store.history.fail = true;
    final goals = GoalsProvider(now: () => now, watchClock: false)..attach(store);
    addTearDown(store.dispose);
    addTearDown(other.dispose);
    addTearDown(goals.dispose);
    await pumpEventQueue();
    expect(goals.error, isNotNull);
    await goals.refresh();
    expect(goals.error, isNotNull);

    store.history.fail = false;
    store.loadData();
    expect(goals.isLoading, isTrue);
    await pumpEventQueue();
    expect(goals.error, isNull);
    expect(goals.progressEntries.single.id, 'entry');

    store.history.fail = true;
    store.loadData();
    await pumpEventQueue();
    expect(goals.error, isNotNull);
    goals.attach(other);
    expect(goals.error, isNull);
    expect(goals.progressEntries, isEmpty);
  });
}
