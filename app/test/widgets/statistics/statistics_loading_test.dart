import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/pages/statistics_page.dart';
import 'package:papyrus/providers/statistics_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/widgets/statistics/statistics_activity_tab.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final now = DateTime.utc(2026, 12, 25, 12);
  Finder skeleton() => find.bySemanticsLabel(RegExp(r'^Loading (statistics|activity)$'));
  final updating = find.byWidgetPredicate((w) => w is AppLinearProgressIndicator && w.value == null);

  testWidgets('Overview waits for the library and keeps results visible while changing periods', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = PreferencesProvider(await SharedPreferences.getInstance());
    final store = DataStore();
    addTearDown(preferences.dispose);
    addTearDown(store.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: store),
          ChangeNotifierProvider.value(value: preferences),
        ],
        child: MaterialApp(home: StatisticsPage(now: () => now)),
      ),
    );
    expect(skeleton(), findsOneWidget);
    expect(find.byType(AppCircularProgressIndicator), findsNothing);
    expect(find.text('Reading habits'), findsNothing);

    store.loadData();
    await tester.pumpAndSettle();
    expect(skeleton(), findsNothing);
    final month = find.byKey(const ValueKey('statistics-period-month'));
    final controls = tester.getRect(month);
    final tabs = tester.getRect(find.byType(TabBar));
    await tester.tap(month);
    await tester.pump();
    expect(updating, findsOneWidget);
    final loader = tester.getRect(updating);
    expect(loader.topLeft, tabs.bottomLeft);
    expect(loader.topRight, tabs.bottomRight);
    expect(tester.getRect(month), controls);
    expect(find.text('Reading habits'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(updating, findsNothing);
    expect(tester.getRect(month), controls);
    expect(find.textContaining('Dec 1, 2026'), findsWidgets);

    await tester.tap(find.widgetWithText(Tab, 'Activity'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.byKey(const Key('reading-activity-heatmap')), findsNothing);
    expect(skeleton(), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reading-activity-heatmap')), findsOneWidget);
  });

  testWidgets('preset reuse stops when the ledger or calendar day changes', (tester) async {
    var today = DateTime(2026, 12, 25, 12);
    final store = DataStore()..loadData();
    final stats = StatisticsProvider(now: () => today, deferLoading: true)..attach(store);
    addTearDown(store.dispose);
    addTearDown(stats.dispose);
    await tester.pump();
    final initial = stats.readingTimeData;
    stats.setPeriod(StatsPeriod.month);
    await tester.pump();
    stats.setPeriod(StatsPeriod.week);
    await tester.pump();
    expect(stats.readingTimeData, same(initial));

    stats.setPeriod(StatsPeriod.month);
    await tester.pump();
    await store.commitTracking(
      activities: [
        ReadingActivity(
          id: 'later',
          bookId: 'book',
          bookTitle: 'A book',
          startTime: today.subtract(const Duration(minutes: 10)),
          endTime: today,
          createdAt: today,
        ),
      ],
    );
    await tester.pump();
    stats.setPeriod(StatsPeriod.week);
    await tester.pump();
    expect(stats.totalReadingSeconds, 600);
    stats.setPeriod(StatsPeriod.month);
    await tester.pump();
    today = DateTime(2026, 12, 28, 12);
    stats.setPeriod(StatsPeriod.week);
    await tester.pump();
    expect(stats.totalReadingSeconds, 0);
    expect(stats.readingTimeData.first.date, DateTime(2026, 12, 28));
  });

  testWidgets('Activity keeps the calendar visible while applying and clearing a date', (tester) async {
    final store = DataStore();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: store,
        child: MaterialApp(
          home: Scaffold(body: StatisticsActivityTab(now: () => now)),
        ),
      ),
    );
    expect(skeleton(), findsOneWidget);
    expect(find.byType(AppCircularProgressIndicator), findsNothing);
    expect(find.text('No reading activity'), findsNothing);
    store.loadData();
    await tester.pumpAndSettle();
    expect(skeleton(), findsNothing);
    final day = find.byTooltip('Dec 23, 2026: No reading');
    for (final control in [day, find.byTooltip('Clear dates')]) {
      await tester.ensureVisible(control);
      await tester.pumpAndSettle();
      await tester.tap(control);
      await tester.pump();
      expect(updating, findsOneWidget);
      expect(day, findsOneWidget);
      await tester.pumpAndSettle();
      expect(updating, findsNothing);
    }
    expect(find.byTooltip('Clear dates'), findsNothing);
  });
}
