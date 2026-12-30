import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/pages/statistics_page.dart';
import 'package:papyrus/providers/statistics_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:papyrus/widgets/goals/reading_activity_heatmap.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/widgets/statistics/stat_card.dart';
import 'package:papyrus/widgets/statistics/statistics_activity_tab.dart';
import 'package:papyrus/widgets/statistics/statistics_loading.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

final now = DateTime.utc(2026, 12, 25, 12);
Finder skeleton() => find.bySemanticsLabel(RegExp(r'^Loading (statistics|activity)$'));
final updating = find.byWidgetPredicate((w) => w is AppLinearProgressIndicator && w.value == null);

void main() {
  testWidgets('Overview placeholders follow the available width and text scale', _skeletonLayout);
  testWidgets('skeleton appears immediately and stays for at least 200 ms', _skeletonMinimum);
  testWidgets('skeletons animate unless motion is disabled or the display is e-ink', _skeletonMotion);
  testWidgets('Overview waits for the library and keeps results visible while changing periods', _overviewLoading);
  testWidgets('preset reuse stops when the ledger or calendar day changes', _presetCache);
  testWidgets('Activity preserves the requested dates and book on library replacement', _replaceLibrary);
  testWidgets('Activity limits the picker to the supplied day', _pickerDay);
  testWidgets('Activity mounts the last week when switching between 53 and 54 weeks', _calendarWeeks);
  testWidgets('Activity keeps the calendar visible while applying and clearing a date', _activityLoading);
}

Future<void> _skeletonLayout(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1200, 900);
  addTearDown(tester.view.reset);

  for (final (width, scale, stacked) in [(1120.0, 1.0, false), (390.0, 1.0, true), (1120.0, 2.0, true)]) {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: const Size(1200, 900), textScaler: TextScaler.linear(scale)),
          child: Center(
            child: SizedBox(width: width, child: const StatisticsLoading(loading: true, child: null)),
          ),
        ),
      ),
    );

    final cards = find.byType(StatSectionFrame);
    expect(cards, findsNWidgets(6));
    final chart = tester.getRect(cards.first);
    final habits = tester.getRect(cards.at(stacked ? 1 : 3));
    expect(habits.top, stacked ? greaterThan(chart.bottom) : equals(chart.top));
    expect(habits.left, stacked ? equals(chart.left) : greaterThan(chart.right));
    expect(tester.takeException(), isNull);
  }

  await tester.pumpWidget(const SizedBox());
}

Future<void> _skeletonMinimum(WidgetTester tester) async {
  Future<void> showPage({required bool loading}) => tester.pumpWidget(
    MaterialApp(
      home: StatisticsLoading(loading: loading, child: loading ? null : const Text('Ready')),
    ),
  );

  await showPage(loading: false);
  expect(find.text('Ready'), findsOneWidget);
  await showPage(loading: true);
  expect(skeleton(), findsOneWidget);
  await tester.pump(const Duration(milliseconds: 50));
  await showPage(loading: false);
  await tester.pump(const Duration(milliseconds: 149));
  expect(skeleton(), findsOneWidget);
  expect(find.text('Ready'), findsNothing);
  await tester.pump(const Duration(milliseconds: 1));
  expect(skeleton(), findsNothing);
  expect(find.text('Ready'), findsOneWidget);

  await showPage(loading: true);
  await tester.pump(const Duration(milliseconds: 350));
  expect(skeleton(), findsOneWidget);
  await showPage(loading: false);
  expect(skeleton(), findsNothing);
  expect(find.text('Ready'), findsOneWidget);
}

Future<void> _skeletonMotion(WidgetTester tester) async {
  Future<void> showLoader(ThemeData theme, {bool reduceMotion = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        themeAnimationDuration: Duration.zero,
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: const StatisticsLoading(loading: true, child: null),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
  }

  await showLoader(AppTheme.dark);
  final mask = find.byType(ShaderMask);
  final initial = tester.widget<ShaderMask>(mask).shaderCallback;
  await tester.pump(const Duration(milliseconds: 300));
  expect(tester.widget<ShaderMask>(mask).shaderCallback, isNot(same(initial)));

  await showLoader(AppTheme.dark, reduceMotion: true);
  expect(mask, findsNothing);
  expect(skeleton(), findsOneWidget);
  await showLoader(AppTheme.eink);
  expect(mask, findsNothing);
  expect(skeleton(), findsOneWidget);
  await tester.pumpAndSettle();
}

Future<void> _overviewLoading(WidgetTester tester) async {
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
}

Future<void> _presetCache(WidgetTester tester) async {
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
}

Future<void> _activityLoading(WidgetTester tester) async {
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
  await tester.pump();
  await tester.pump();
  await tester.pump();
  expect(find.byType(ReadingActivityHeatmap, skipOffstage: false), findsOneWidget);
  expect(find.byType(ReadingActivityHeatmap), findsNothing);
  expect(skeleton(), findsOneWidget);
  expect(updating, findsNothing);
  expect(find.byType(ShaderMask), findsOneWidget);
  await tester.pumpAndSettle();
  expect(skeleton(), findsNothing);
  expect(find.byTooltip('Dec 31, 2026: Future date'), findsOneWidget);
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
}

Future<void> _replaceLibrary(WidgetTester tester) async {
  final date = DateTime(2026, 12, 24);
  final selection = ActivitySelection(DateTimeRange(start: date, end: date), 'book');

  Future<void> showLibrary(String name, String id) async {
    final store = DataStore()..loadData();
    addTearDown(store.dispose);

    await store.commitTracking(
      activities: [
        _entry(id, name, date),
        _entry('other', 'Other book', date),
        _entry(id, 'Earlier', DateTime(2026, 12, 22)),
      ],
    );

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: store,
        child: MaterialApp(
          home: Scaffold(
            body: StatisticsActivityTab(now: () => now, selection: selection),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  await showLibrary('Original', 'book');
  expect(find.text('Original'), findsWidgets);
  await showLibrary('Replacement', 'book');
  expect(find.text('Original'), findsNothing);
  expect(find.byTooltip('Clear dates'), findsOneWidget);
  expect(find.text('1m'), findsOneWidget);
  expect(find.text('Replacement'), findsWidgets);

  await showLibrary('Unrelated', 'different');
  expect(find.text('Replacement'), findsNothing);
  expect(find.text('No reading activity'), findsOneWidget);
  expect(find.byTooltip('Clear dates'), findsOneWidget);
}

ReadingActivity _entry(String id, String title, DateTime start) => ReadingActivity(
  id: title,
  bookId: id,
  bookTitle: title,
  startTime: start,
  endTime: start.add(const Duration(minutes: 1)),
  createdAt: start,
);

Future<void> _pickerDay(WidgetTester tester) async {
  final store = DataStore()..loadData();
  addTearDown(store.dispose);
  final today = DateTime(2026, 12, 21);

  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: store,
      child: MaterialApp(
        home: Scaffold(
          body: StatisticsActivityTab(now: () => now, today: today),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Custom range'));
  await tester.pumpAndSettle();
  expect(tester.widget<DateRangePickerDialog>(find.byType(DateRangePickerDialog)).lastDate, today);
}

Future<void> _calendarWeeks(WidgetTester tester) async {
  for (final year in [2011, 2012, 2013, 2012]) {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReadingActivityHeatmap(
            now: now,
            year: year,
            timezone: 'UTC',
            onYearChanged: (_) {},
            onDaySelected: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Dec 31, $year: No reading'), findsOneWidget);
  }
}
