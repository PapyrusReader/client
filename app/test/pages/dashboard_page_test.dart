import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/pages/dashboard_page.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/dashboard/quick_stats_widget.dart';
import 'package:papyrus/widgets/dashboard/weekly_activity_chart.dart';
import 'package:papyrus/widgets/library/collection_cover_preview.dart';
import 'package:papyrus/widgets/shared/empty_state.dart';
import 'package:papyrus/widgets/statistics/reading_charts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _History extends Fake implements ActivityRepository {
  var daily = Completer<Map<DateTime, int>>();
  final period = Completer<List<ReadingActivity>>();

  @override
  Future<Map<DateTime, int>> dailyMicroseconds(String timezone, DateTime now) => daily.future;

  @override
  Future<List<ReadingActivity>> entries({GoalRange? range, String? bookId, Set<String>? ids}) => period.future;
}

class _Store extends DataStore {
  @override
  final _History history = _History();
}

Future<void> _pumpDashboard(WidgetTester tester, DataStore store) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = PreferencesProvider(await SharedPreferences.getInstance());
  addTearDown(preferences.dispose);

  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const DashboardPage()),
      GoRoute(
        name: 'BOOK_DETAILS',
        path: '/details/:bookId',
        builder: (_, state) => Text(state.uri.toString()),
      ),
      GoRoute(
        name: 'BOOK_READER',
        path: '/read/:bookId',
        builder: (_, state) => Text(state.uri.toString()),
      ),
    ],
  );

  addTearDown(router.dispose);

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: store),
        ChangeNotifierProvider.value(value: preferences),
      ],
      child: MaterialApp.router(theme: AppTheme.dark, routerConfig: router),
    ),
  );
}

Future<void> _checkEmptyMonth(WidgetTester tester) async {
  await tester.tap(find.text('Month'));
  await tester.pumpAndSettle();
  expect(find.text('This month'), findsOneWidget);

  final chart = find.byType(WeeklyActivityChart);
  final card = find.ancestor(of: chart, matching: find.byType(Card));
  final content = tester.getRect(card).deflate(Spacing.md + BorderWidths.thin);
  expect(tester.getTopLeft(find.text('Reading time')), content.topLeft);
  expect(tester.getBottomRight(chart), content.bottomRight);
  final populated = tester.getSize(chart);
  await tester.tap(find.byTooltip('Previous month'));
  await tester.pumpAndSettle();
  expect(find.text('Last month'), findsOneWidget);
  expect(tester.getSize(chart), populated);
  expect(find.descendant(of: chart, matching: find.byType(EmptyState)), findsOneWidget);
}

void main() {
  testWidgets('library values appear together before the chart and stay visible during refresh', (tester) async {
    final now = DateTime.now();
    final book = Book(id: 'book', title: 'A book', author: 'An author', addedAt: now);
    final store = _Store()..loadData(books: [book]);
    addTearDown(store.dispose);
    await _pumpDashboard(tester, store);

    final card = find.byType(QuickStatsWidget);
    Finder value(String text) => find.descendant(of: card, matching: find.text(text));
    final size = tester.getSize(card);
    expect(value('Total reading time'), findsOneWidget);
    expect(value('0s'), findsNothing);
    expect(value('1'), findsNothing);

    store.history.daily.complete({now: const Duration(hours: 4, minutes: 56).inMicroseconds});
    await tester.pump();
    expect(value('1'), findsOneWidget);
    expect(value('4h 56m'), findsOneWidget);
    expect(tester.getSize(card), size);
    store.history.period.complete([]);
    await tester.pumpAndSettle();

    store.history.daily = Completer<Map<DateTime, int>>();
    store.loadData(books: []);
    await tester.pump();
    expect(value('1'), findsOneWidget);
    expect(value('4h 56m'), findsOneWidget);

    store.history.daily.complete({});
    await tester.pumpAndSettle();
    expect(value('0'), findsNWidgets(3));
    expect(value('0s'), findsOneWidget);
  });

  testWidgets('a phone can inspect both periods and resume at the stored position', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    final book = Book(
      id: 'book',
      title: 'Paged Out! #1',
      author: 'Paged Out! Institute',
      addedAt: now,
      fileFormat: BookFormat.epub,
      pageCount: 68,
      currentPosition: 66 / 68,
      readingStatus: LibraryReadingStatus.inProgress,
    );

    final store = DataStore()..loadData(books: [book]);
    addTearDown(store.dispose);

    await store.commitTracking(
      activities: [
        ReadingActivity(
          id: 'today',
          bookId: book.id,
          bookTitle: book.title,
          startTime: today,
          endTime: today.add(const Duration(seconds: 42)),
          createdAt: today,
        ),
      ],
    );

    await _pumpDashboard(tester, store);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byType(Card).first), const Offset(Spacing.md, Spacing.md));
    expect(find.text('Page 67 of 68'), findsOneWidget);
    expect(find.byType(CollectionCoverPreview), findsNWidgets(2));
    expect(find.text('Goals'), findsOneWidget);
    expect(find.text('No active goals'), findsOneWidget);
    final summary = find.textContaining('42s total');
    expect(tester.widget<Text>(summary).data, endsWith('${(42 / today.weekday).round()}s per day'));
    final plot = tester.getRect(find.byType(ReadingActivityBarChart));
    expect(tester.getCenter(find.text('This week')).dx, plot.center.dx);
    expect(tester.getCenter(summary).dx, plot.center.dx);
    expect(tester.getTopLeft(summary).dy, greaterThan(plot.bottom));
    await _checkEmptyMonth(tester);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('/read/book'), findsOneWidget);
  });

  testWidgets('wide layout keeps a physical book beside recent additions and opens its details', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);

    final book = Book(
      id: 'print',
      title: 'The Time Machine',
      author: 'H. G. Wells',
      addedAt: DateTime.now(),
      isPhysical: true,
      readingStatus: LibraryReadingStatus.inProgress,
    );

    final store = DataStore()..loadData(books: [book]);
    addTearDown(store.dispose);
    await _pumpDashboard(tester, store);
    await tester.pumpAndSettle();
    final details = find.text('Book details');
    expect(tester.getTopLeft(find.byType(Card).first).dy, Spacing.md);
    expect(tester.getCenter(find.text('This week')).dy, tester.getCenter(find.text('Reading time')).dy);
    expect(tester.getRect(find.text('Recently added')).left, greaterThan(tester.getRect(details).right));
    expect(find.text('Continue'), findsNothing);
    await tester.tap(details);
    await tester.pumpAndSettle();
    expect(find.text('/details/print'), findsOneWidget);
  });
}
