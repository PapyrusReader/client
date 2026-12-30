import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/reading_activity_calendar.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/providers/goals_provider.dart';
import 'package:papyrus/widgets/goals/reading_activity_timeline.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/widgets/statistics/statistics_activity_tab.dart';
import 'package:provider/provider.dart';

final midnight = DateTime.utc(2026, 12, 4);

enum _Event { reading, manual, timer, completion }

ReadingActivity _entry(
  String id,
  (int, int) interval, {
  _Event event = _Event.reading,
  List<PageCoverage> coverage = const [],
}) => ReadingActivity(
  id: id,
  bookId: 'book',
  bookTitle: 'The Storm of Steel',
  sessionId: event == _Event.timer ? 'timer' : id,
  deviceType: event == _Event.timer ? 'physical_timer' : null,
  source: event == _Event.manual || event == _Event.timer ? 'manual' : 'reader',
  kind: event == _Event.completion ? 'completion' : 'reading',
  startTime: midnight.add(Duration(seconds: interval.$1)),
  endTime: midnight.add(Duration(seconds: interval.$2)),
  createdAt: midnight.add(Duration(seconds: interval.$2)),
  coverage: coverage,
);

Future<void> pumpTimeline(WidgetTester tester, List<ReadingActivity> entries) async {
  final book = Book(id: 'book', title: 'The Storm of Steel', author: 'Ernst Jünger', addedAt: midnight);
  final store = DataStore()..loadData(books: [book]);
  final goals = GoalsProvider(now: () => midnight.add(const Duration(days: 1)), watchClock: false)..attach(store);
  addTearDown(store.dispose);
  addTearDown(goals.dispose);

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ReadingActivityTimeline(
            activities: entries,
            provider: goals,
            timezone: 'UTC',
            showSessionTable: true,
          ),
        ),
      ),
    ),
  );

  await tester.pumpAndSettle();
}

Future<void> _scrollPastHeatmap(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 600);
  addTearDown(tester.view.reset);
  final store = DataStore()..loadData();
  addTearDown(store.dispose);
  await store.commitTracking(
    activities: [
      for (var day = 0; day < 10; day++)
        _entry('day-$day', (-day * Duration.secondsPerDay, 60 - day * Duration.secondsPerDay)),
    ],
  );

  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: store,
      child: MaterialApp(
        home: Scaffold(body: StatisticsActivityTab(now: () => midnight.add(const Duration(days: 1)))),
      ),
    ),
  );
  await tester.pumpAndSettle();

  final heatmap = find.byKey(const Key('reading-activity-heatmap'));
  final grid = find.descendant(of: heatmap, matching: find.byType(SingleChildScrollView));
  final horizontal = tester.widget<SingleChildScrollView>(grid).controller!;
  horizontal.jumpTo(80);
  await tester.pumpAndSettle();
  final timeline = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
  timeline.jumpTo(timeline.maxScrollExtent);
  await tester.pumpAndSettle();
  expect(heatmap, findsNothing);
  timeline.jumpTo(0);
  await tester.pumpAndSettle();
  expect(tester.widget<SingleChildScrollView>(grid).controller, same(horizontal));
  expect(horizontal.offset, 80);
}

class _ActivityStore extends DataStore {
  @override
  final _History history = _History();
}

class _History implements ActivityRepository {
  Completer<void>? firstPage;
  var nextPage = Completer<void>();

  @override
  Future<ActivitySummary> summary(ActivityQuery query) async =>
      (seconds: 0, finishedBooks: 0, pages: 0, years: [query.year], calendar: const <DateTime, ReadingActivityDay>{});

  final pages = <int>[];
  final details = <String>[];

  @override
  Future<ActivityPage> page(ActivityQuery query, int index) async {
    pages.add(index);
    await (index == 0 ? firstPage : nextPage)?.future;

    return (
      total: 11,
      rows: [
        for (var i = index * 10; i < (index == 0 ? 10 : 11); i++)
          (
            day: midnight,
            bookId: 'book$i',
            title: 'Title $i',
            first: midnight,
            last: midnight.add(const Duration(minutes: 10)),
            completed: false,
            multiple: true,
          ),
      ],
    );
  }

  @override
  Future<List<ReadingActivity>> sessions(ActivityQuery query, ActivityHeader header) async {
    details.add(header.bookId);
    return [_entry('a', (0, 60)), _entry('b', (540, 600))];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _replacePendingSelection(WidgetTester tester) async {
  final store = _ActivityStore()..loadData();
  addTearDown(store.dispose);
  final pending = Completer<void>();
  store.history.firstPage = pending;

  Future<void> show(ActivitySelection? selection) => tester.pumpWidget(
    ChangeNotifierProvider<DataStore>.value(
      value: store,
      child: MaterialApp(
        home: DefaultTabController(
          length: 2,
          initialIndex: 1,
          child: Scaffold(
            body: StatisticsActivityTab(now: () => midnight, selection: selection),
          ),
        ),
      ),
    ),
  );

  await show(null);
  await tester.pump();
  expect(store.history.pages, [0]);
  final tabs = DefaultTabController.of(tester.element(find.byType(StatisticsActivityTab)));
  tabs.index = 0;
  tabs.animateTo(1);
  await show(ActivitySelection(DateTimeRange(start: midnight, end: midnight), 'another-book'));
  pending.complete();
  await tester.pump();
  await tester.pump();
  expect(tabs.indexIsChanging, isTrue);
  expect(find.byKey(const Key('reading-activity-heatmap'), skipOffstage: false), findsNothing);
  await tester.pumpAndSettle();
  expect(find.text('No reading activity'), findsOneWidget);
}

Future<void> _showPagedActivity(WidgetTester tester, DataStore store) async {
  await tester.pumpWidget(
    ChangeNotifierProvider<DataStore>.value(
      value: store,
      child: MaterialApp(
        home: Scaffold(body: StatisticsActivityTab(now: () => midnight.add(const Duration(days: 1)))),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _refreshLaterPage(WidgetTester tester) async {
  final store = _ActivityStore()..loadData();
  addTearDown(store.dispose);
  final history = store.history;
  history.nextPage.complete();

  await _showPagedActivity(tester, store);
  final older = find.byTooltip('Older entries');
  await tester.ensureVisible(older);
  await tester.pumpAndSettle();
  await tester.tap(older);
  await tester.pumpAndSettle();
  expect(find.text('Title 10'), findsOneWidget);

  history.nextPage = Completer<void>();
  store.loadData();
  await tester.pump();
  await tester.pump();
  expect(history.pages, [0, 1, 0, 1]);
  expect(find.text('Title 10'), findsNothing);
  expect(find.text('Page 1 of 2'), findsOneWidget);

  store.loadData();
  await tester.pump();
  await tester.pump();
  expect(history.pages, [0, 1, 0, 1, 0, 1]);
  history.nextPage.completeError(StateError('Offline'));
  await tester.pumpAndSettle();
  expect(find.text('Title 10'), findsNothing);
  history.nextPage = Completer<void>()..complete();
  final retry = find.text('Try again');
  await tester.ensureVisible(retry);
  await tester.pumpAndSettle();
  await tester.tap(retry);
  await tester.pumpAndSettle();
  expect(find.text('Page 2 of 2'), findsOneWidget);
  expect(find.text('Title 10'), findsOneWidget);
}

void main() {
  testWidgets('a refreshed timeline drops stale rows while reloading and retrying a later page', _refreshLaterPage);
  testWidgets('a late page cannot replace a new selection during the tab transition', _replacePendingSelection);

  testWidgets('a new page reads just its headers and expansion loads only one day and book', (tester) async {
    final store = _ActivityStore()..loadData();
    final history = store.history;
    addTearDown(store.dispose);

    await _showPagedActivity(tester, store);
    expect(history.details, isEmpty);
    expect(history.pages, [0]);
    final older = find.byTooltip('Older entries');
    await tester.ensureVisible(older);
    await tester.pumpAndSettle();
    final controls = tester.getRect(older);
    await tester.tap(older);
    await tester.pump();
    final loader = find.byType(AppLinearProgressIndicator);
    expect(tester.getTopLeft(loader).dy, tester.getTopLeft(find.byType(StatisticsActivityTab)).dy);
    expect(tester.getRect(older), controls);

    history.nextPage.complete();
    await tester.pumpAndSettle();
    expect(loader, findsNothing);
    expect(history.pages, [0, 1]);
    expect(history.details, isEmpty);
    expect(find.text('Title 0'), findsNothing);
    await tester.tap(find.text('Title 10'));
    await tester.pumpAndSettle();
    expect(history.details, ['book10']);
    expect(find.text('Duration'), findsOneWidget);
    expect(find.text('1m'), findsNWidgets(2));
  });

  testWidgets('scrolling through history keeps the heatmap and its visible weeks', _scrollPastHeatmap);

  test('reader breaks under five minutes merge without adding idle or overlapping time', () {
    final sessions = dailyBookSessions([
      _entry('later', (780, 790)),
      _entry('resume', (419, 480)),
      _entry('overlap', (50, 100)),
      _entry('start', (0, 120)),
    ]);

    expect(sessions.map((session) => session.seconds), [10, 181]);
    expect(sessions.last.constituentIds, ['start', 'overlap', 'resume']);
  });

  test('manual logs, completion and timers stay separate from nearby reading', () {
    final sessions = dailyBookSessions([
      _entry('first', (0, 10)),
      _entry('log', (15, 20), event: _Event.manual),
      _entry('second', (30, 50)),
      _entry('timer1', (60, 120), event: _Event.timer),
      _entry('timer2', (150, 210), event: _Event.timer),
      _entry('done', (215, 215), event: _Event.completion),
    ]);

    expect(sessions.map((session) => session.id), ['done', 'timer1', 'second', 'log', 'first']);
    expect(sessions[1].seconds, 120);
  });

  testWidgets('a grouped session opens directly with its original checkpoints', (tester) async {
    await pumpTimeline(tester, [_entry('first', (0, 25)), _entry('second', (60, 90))]);
    expect(find.byType(ExpansionTile), findsNothing);
    final author = find.text('Ernst Jünger');
    final time = find.text('00:00 – 00:01');
    expect(tester.getTopLeft(author).dy, greaterThan(tester.getTopLeft(find.text('The Storm of Steel')).dy));
    expect(tester.getTopLeft(time).dx, greaterThan(tester.getTopRight(author).dx));
    expect(find.textContaining('·'), findsNothing);
    await tester.tap(find.text('The Storm of Steel'));
    await tester.pumpAndSettle();
    expect(find.text('55 sec'), findsOneWidget);
    await tester.tap(find.text('Delete activity'));
    await tester.pumpAndSettle();
    expect(find.text('This activity will no longer count toward your goals or statistics.'), findsOneWidget);
  });

  testWidgets('expanded table clips time at midnight and credits repeated pages once', (tester) async {
    const page = [PageCoverage(key: 'page', start: 0, end: 1, pagesPerUnit: 3)];
    await pumpTimeline(tester, [
      _entry('a', (-120, 60), coverage: page),
      _entry('b', (120, 138), coverage: page),
      _entry('c', (600, 621), coverage: page),
    ]);

    expect(find.text('00:00 – 00:10'), findsOneWidget);
    expect(find.text('Ernst Jünger'), findsNWidgets(2));
    await tester.tap(find.text('The Storm of Steel').first);
    await tester.pumpAndSettle();
    expect(find.text('00:00 – 00:02'), findsOneWidget);
    expect(find.text('1m 18s'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);

    await tester.tap(find.text('00:10'));
    await tester.pumpAndSettle();
    expect(find.text('21 sec'), findsOneWidget);
  });
}
