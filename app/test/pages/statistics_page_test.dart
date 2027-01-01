import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/widgets/book/private_book_cover.dart';
import 'package:papyrus/widgets/goals/reading_activity_heatmap.dart';
import 'package:papyrus/widgets/shared/app_date_picker.dart';
import 'package:papyrus/widgets/statistics/statistics_activity_tab.dart';
import 'package:papyrus/widgets/statistics/activity_search_filter.dart';
import 'package:papyrus/widgets/statistics/book_statistics_sheet.dart';
import 'package:papyrus/pages/statistics_page.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/statistics/reading_charts.dart';
import 'package:papyrus/widgets/statistics/stat_card.dart';
import 'package:papyrus/widgets/statistics/stat_detail_row.dart';
import 'package:provider/provider.dart';

Future<void> pumpStatistics(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double scale = 1,
  ThemeData? theme,
  bool empty = false,
  PreferencesProvider? preferences,
  DateTime? at,
  DateTime Function()? clock,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final now = clock?.call() ?? at ?? DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final store = DataStore()..loadData();
  addTearDown(store.dispose);

  if (!empty) {
    await store.commitTracking(
      activities: [
        ReadingActivity(
          id: 'today',
          bookId: 'book',
          bookTitle: 'A book',
          startTime: today,
          endTime: today.add(const Duration(minutes: 30)),
          createdAt: today,
          source: 'reader',
          coverage: const [PageCoverage(key: 'book', start: 0, end: 1, pagesPerUnit: 12, estimated: true)],
        ),
        ReadingActivity(
          id: 'previous-year',
          bookId: 'book',
          bookTitle: 'A book',
          startTime: DateTime(now.year - 1),
          endTime: DateTime(now.year - 1).add(const Duration(minutes: 60)),
          createdAt: DateTime(now.year - 1),
          pages: 18,
        ),
      ],
    );
  }

  if (preferences == null) {
    SharedPreferences.setMockInitialValues({});
    preferences = PreferencesProvider(await SharedPreferences.getInstance());
    addTearDown(preferences.dispose);
  }

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: store),
        ChangeNotifierProvider.value(value: preferences),
      ],
      child: MaterialApp(
        theme: theme ?? AppTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: StatisticsPage(now: clock ?? () => now),
      ),
    ),
  );

  // Static skeletons on e-ink have no animation for pumpAndSettle to wait for.
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pumpAndSettle();
}

void _activityNavigation() {
  testWidgets('statistics backdrops cover the sidebar and block navigation', _sidebarBackdrop);

  testWidgets('Activity keeps the loaded calendar between minutes and advances at New Year', (tester) async {
    var now = DateTime(2026, 12, 31, 12);
    await pumpStatistics(tester, clock: () => now);
    await tester.tap(find.text('Activity'));
    await tester.pumpAndSettle();
    ReadingActivityHeatmap calendar() => tester.widget(find.byType(ReadingActivityHeatmap));
    final initial = calendar();
    expect(initial.year, 2026);

    now = now.add(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(calendar(), same(initial));

    now = DateTime(2027, 1, 1, 12);
    await tester.pump(const Duration(hours: 12));
    await tester.pumpAndSettle();
    expect(calendar().year, 2027);
  });

  testWidgets('a background Activity tab drops the previous library before the next slide', (tester) async {
    await pumpStatistics(tester, at: DateTime(2026, 12, 27, 12), size: const Size(1200, 1100));
    final store = tester.element(find.byType(StatisticsPage)).read<DataStore>();
    await tester.tap(find.text('Activity'));
    await tester.pumpAndSettle();
    expect(find.text('A book'), findsOneWidget);
    await tester.tap(find.text('Overview'));
    await tester.pumpAndSettle();

    store.clear();
    store.loadData();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Activity'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('A book', skipOffstage: false), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('No reading activity'), findsOneWidget);
  });

  for (final theme in [AppTheme.dark, AppTheme.light, AppTheme.eink]) {
    testWidgets('statistics tabs swipe both ways and retain activity scroll in ${theme.brightness}', (tester) async {
      await pumpStatistics(tester, size: const Size(390, 600), theme: theme);
      final pages = find.byType(TabBarView);
      final controller = DefaultTabController.of(tester.element(pages));
      expect(controller.index, 0);
      expect(find.text('Pages read'), findsOneWidget);
      await tester.drag(pages, const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(controller.index, 1);
      expect(find.text('Days read'), findsNothing);
      expect(find.text('pages read'), findsOneWidget);

      final activityScroll = find
          .descendant(
            of: find.byKey(const PageStorageKey('statistics-activity-scroll')),
            matching: find.byType(Scrollable),
          )
          .first;

      await tester.ensureVisible(find.text('Filters'));
      await tester.tap(find.text('Filters'));
      await tester.pumpAndSettle();
      final heatmapWidth = tester.getSize(find.byKey(const Key('reading-activity-heatmap'))).width;
      final dropdowns = find.byWidgetPredicate(
        (widget) => widget is DropdownButtonFormField<String> || widget is ActivitySearchFilter,
      );
      expect(dropdowns, findsNWidgets(3));
      for (var index = 0; index < 3; index++) {
        expect(tester.getSize(dropdowns.at(index)).width, heatmapWidth);
      }
      await tester.scrollUntilVisible(find.text('Custom range'), 180, scrollable: activityScroll);
      await tester.pumpAndSettle();
      final offset = tester.state<ScrollableState>(activityScroll).position.pixels;
      expect(offset, greaterThan(0));
      await tester.drag(pages, const Offset(300, 0));
      await tester.pumpAndSettle();
      expect(controller.index, 0);
      expect(find.text('Days read'), findsOneWidget);
      await tester.tap(find.widgetWithText(Tab, 'Activity'));
      await tester.pumpAndSettle();
      expect(controller.index, 1);
      expect(tester.state<ScrollableState>(activityScroll).position.pixels, closeTo(offset, 1));
      await tester.tap(find.text('Overview'));
      await tester.pumpAndSettle();
      expect(controller.index, 0);
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> _removedBookRow(WidgetTester tester) async {
  await pumpStatistics(tester);
  final card = find.widgetWithText(StatSectionCard, 'Reading by book');
  final store = tester.element(card).read<DataStore>();
  final marker = find.byTooltip('Removed from library');

  void checkByline() {
    expect(find.descendant(of: card, matching: find.text('A book')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('A. Writer, B. Writer')), findsOneWidget);
    expect(find.text('Removed'), findsNothing);
  }

  store.replaceBooksFromSync([
    Book(
      id: 'book',
      title: 'A book',
      author: 'A. Writer',
      coverMediaId: 'history-cover',
      coAuthors: const ['B. Writer'],
      addedAt: DateTime(2026),
    ),
  ]);

  await tester.pumpAndSettle();
  checkByline();
  expect(marker, findsNothing);

  store.replaceBooksFromSync([]);
  await tester.pumpAndSettle();
  checkByline();
  expect(find.descendant(of: marker, matching: find.byIcon(Icons.remove_circle)), findsOneWidget);
  final cover = tester.widget<CoverImage>(find.descendant(of: marker, matching: find.byType(CoverImage)));
  expect(cover.mediaId, 'history-cover');
}

void _checkBookDetails(WidgetTester tester, Finder sheet) {
  final readingTime = tester.getTopLeft(find.descendant(of: sheet, matching: find.text('Reading time')));
  final firstRead = tester.getTopLeft(find.descendant(of: sheet, matching: find.text('First read')));
  expect(firstRead.dy, readingTime.dy);
  expect(firstRead.dx, greaterThan(readingTime.dx));
  Finder detail(String label) => find.descendant(of: sheet, matching: find.text(label));
  expect(detail('30m'), findsWidgets);
  expect(detail('Reading speed'), findsOneWidget);
  expect(detail('24.0 pages/hr'), findsOneWidget);

  final activity = find.widgetWithText(TextButton, 'View activity');
  final selectedPeriod = find.descendant(of: sheet, matching: find.widgetWithText(ChoiceChip, 'Selected period'));
  expect(tester.getCenter(activity).dy, tester.getCenter(selectedPeriod).dy);
  expect(tester.getTopLeft(activity).dx, greaterThan(tester.getTopRight(selectedPeriod).dx));
}

void _bookStatistics() {
  testWidgets('the book table keeps authors after removal and marks the cover', _removedBookRow);

  testWidgets('a phone can scroll and sort the book table without changing tabs', (tester) async {
    await pumpStatistics(tester, size: const Size(390, 844));
    final card = find.widgetWithText(StatSectionCard, 'Reading by book');
    Finder inTable(Finder matching) => find.descendant(of: card, matching: matching);

    final book = inTable(find.text('Book'));
    await tester.ensureVisible(book);
    await tester.drag(book, const Offset(-240, 0));
    await tester.pumpAndSettle();
    final lastRead = inTable(find.text('Last read'));
    expect(lastRead.hitTestable(), findsOneWidget);
    await tester.tap(lastRead);
    await tester.pumpAndSettle();
    final arrow = inTable(find.byIcon(Icons.arrow_downward));
    expect(tester.getTopRight(arrow).dx, closeTo(tester.getTopLeft(lastRead).dx, 0.1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('book drill-down switches period and carries title and dates into Activity', (tester) async {
    await pumpStatistics(tester, size: const Size(1440, 1000), at: DateTime(2026, 12, 26, 12));
    expect(find.text('Unknown author'), findsOneWidget);
    await tester.tap(find.text('A book'));
    await tester.pumpAndSettle();
    final sheet = find.byType(BookStatisticsSheet);
    _checkBookDetails(tester, sheet);
    await tester.tap(find.descendant(of: sheet, matching: find.text('All time')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: sheet, matching: find.text('1h 30m')), findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('20.0 pages/hr')), findsOneWidget);
    await tester.tap(find.text('View activity'));
    await tester.pumpAndSettle();
    final bookFilter = find.widgetWithText(ActivitySearchFilter, 'A book');
    expect(bookFilter, findsOneWidget);
    expect(find.text('1h 30m'), findsOneWidget);
    final clear = find.byTooltip('Clear dates');
    expect(clear, findsOneWidget);
    expect(find.text('Today'), findsNothing);
    expect(find.text('Clear dates'), findsNothing);
    await tester.tap(bookFilter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Any').last);
    await tester.pumpAndSettle();
    expect(bookFilter, findsNothing);
    expect(clear, findsOneWidget);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(find.text('30m'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _sidebarBackdrop(WidgetTester tester) async {
  const size = Size(1600, 1100);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final preferences = PreferencesProvider(await SharedPreferences.getInstance());
  final store = DataStore()..loadData();
  addTearDown(preferences.dispose);
  addTearDown(store.dispose);
  final now = DateTime(2026, 12, 26, 12);
  var sidebarTaps = 0;

  await store.commitTracking(
    activities: [
      for (var i = 0; i < 7; i++)
        ReadingActivity(
          id: 'entry-$i',
          bookId: 'book-$i',
          bookTitle: 'Book $i',
          startTime: now.subtract(const Duration(minutes: 10)),
          endTime: now,
          createdAt: now,
        ),
    ],
  );

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: store),
        ChangeNotifierProvider.value(value: preferences),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              SizedBox(
                width: 280,
                child: TextButton(onPressed: () => sidebarTaps++, child: const Text('Sidebar')),
              ),
              Expanded(
                child: Navigator(
                  onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => StatisticsPage(now: () => now)),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final sidebar = tester.getCenter(find.text('Sidebar'));
  final barrier = find.byWidgetPredicate((widget) => widget is ModalBarrier && (widget.color?.a ?? 0) > 0);

  for (final label in ['View all', 'Book 0']) {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
    expect(tester.getRect(barrier), Offset.zero & size, reason: label);
    await tester.tapAt(sidebar);
    await tester.pumpAndSettle();
    expect(sidebarTaps, 0);
    expect(barrier, findsNothing, reason: label);
  }

  await tester.tap(find.text('Custom range'));
  await tester.pumpAndSettle();
  expect(tester.getRect(barrier), Offset.zero & size);
  expect(find.byType(DateRangePickerDialog), findsOneWidget);
}

Future<void> _heatmapSelection(WidgetTester tester) async {
  final zone = GoalCalendar.systemTimezone;
  GoalCalendar.systemTimezone = 'Europe/Berlin';
  addTearDown(() => GoalCalendar.systemTimezone = zone);
  final store = DataStore()..loadData();
  addTearDown(store.dispose);
  final dates = DateTimeRange(start: DateTime(2026, 3, 28), end: DateTime(2026, 3, 30));

  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: store,
      child: MaterialApp(
        home: Scaffold(
          body: StatisticsActivityTab(
            now: () => DateTime.utc(2026, 12, 1),
            selection: ActivitySelection(dates, null),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  Finder cell(int day) => find.byTooltip('Mar $day, 2026: No reading');
  double outline(int day) {
    final tile = tester.widget<Material>(find.descendant(of: cell(day), matching: find.byType(Material)));
    return (tile.shape! as RoundedRectangleBorder).side.width;
  }

  expect([for (var day = 27; day <= 31; day++) outline(day)], [.5, 2, 2, 2, .5]);
  await tester.tap(cell(29));
  await tester.pumpAndSettle();
  expect([outline(28), outline(29), outline(30)], [.5, 2, .5]);
  final range = find.widgetWithText(OutlinedButton, 'Mar 29');
  final clear = find.byTooltip('Clear dates');
  expect(tester.getRect(range).contains(tester.getCenter(clear)), isTrue);
  await tester.tap(clear);
  await tester.pumpAndSettle();
  expect(outline(29), .5);
  expect(clear, findsNothing);
  expect(find.widgetWithText(OutlinedButton, 'Custom range'), findsOneWidget);
}

Future<void> _checkPresetPositions(WidgetTester tester, Finder custom, Rect customRect) async {
  final keys = ['week', 'month', 'year', 'allTime'];
  Rect buttonRect(String key) => tester.getRect(find.byKey(ValueKey('statistics-period-$key')));
  final original = {for (final key in keys) key: buttonRect(key)};
  for (final period in ['week', 'month']) {
    await tester.tap(find.byKey(ValueKey('statistics-period-$period')));
    await tester.pumpAndSettle();

    expect({for (final key in keys) key: buttonRect(key)}, original);

    expect(tester.getRect(custom), customRect);
  }
}

void _periodControls() {
  testWidgets('the selected week advances at midnight and on resume without a store change', (tester) async {
    var now = DateTime(2026, 12, 27, 23, 58);
    await pumpStatistics(tester, clock: () => now);
    expect(find.textContaining('Dec 21, 2026'), findsOneWidget);

    now = DateTime(2026, 12, 28);
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(find.textContaining('Dec 28, 2026'), findsOneWidget);
    expect(find.text('A book'), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    now = DateTime(2027, 1, 4, 12);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.textContaining('Jan 4, 2027'), findsOneWidget);
  });

  for (final size in [const Size(390, 844), const Size(1200, 900)]) {
    testWidgets('presets keep their geometry and the picker shows the selected dates at ${size.width}', (tester) async {
      await pumpStatistics(
        tester,
        size: size,
        theme: size.width < 600 ? AppTheme.light : AppTheme.dark.copyWith(visualDensity: VisualDensity.compact),
      );
      final custom = size.width < 600
          ? find.widgetWithIcon(IconButton, Icons.date_range_outlined)
          : find.widgetWithIcon(OutlinedButton, Icons.date_range_outlined);
      final customRect = tester.getRect(custom);
      expect(customRect.right, closeTo(size.width - (size.width < 600 ? 16 : 24), 1));

      await _checkPresetPositions(tester, custom, customRect);
      final metricsTop = tester.getTopLeft(find.text('Reading time')).dy;
      await tester.tap(custom);
      await tester.pumpAndSettle();
      final dates = tester.widget<DateRangePickerDialog>(find.byType(DateRangePickerDialog)).initialDateRange!;
      final label = formatDateRangeLabel(dates.start, dates.end);
      await tester.tap(find.text('Apply').last);
      await tester.pumpAndSettle();

      void checkLayout(Finder button) {
        expect(tester.getRect(button).height, customRect.height);
        expect(tester.getTopLeft(find.text('Reading time')).dy, metricsTop);
        expect(find.byKey(const ValueKey('statistics-period-week')).hitTestable(), findsOneWidget);
      }

      final range = find.widgetWithText(OutlinedButton, label);
      expect(range.hitTestable(), findsOneWidget);
      checkLayout(range);
      expect(find.textContaining('·'), findsNothing);
      final clear = find.byTooltip('Clear dates');
      expect(tester.getRect(range).contains(tester.getCenter(clear)), isTrue);
      final buttonLabel = find.descendant(of: range, matching: find.text(label));
      expect(tester.getRect(clear).left, greaterThanOrEqualTo(tester.getRect(buttonLabel).right));
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(clear, findsNothing);
      expect(find.byType(DateRangePickerDialog), findsNothing);
      expect(tester.getRect(custom), customRect);
      checkLayout(custom);
      final month = find.byKey(const ValueKey('statistics-period-month'));
      final selected = find.ancestor(of: month, matching: find.byType(Semantics)).first;
      expect(tester.widget<Semantics>(selected).properties.selected, isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}

void main() {
  setUpAll(() async {
    // The test font overflows the phone picker when both dates include a year.
    final flutterRoot = Platform.environment['FLUTTER_ROOT']!;
    final font = File('$flutterRoot/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf');
    await (FontLoader('Roboto')..addFont(Future.value(ByteData.sublistView(font.readAsBytesSync())))).load();
  });

  testWidgets('heatmap outlines the inclusive date range, a single day and then clears', _heatmapSelection);
  group('Activity navigation', _activityNavigation);
  group('Reading by book', _bookStatistics);
  group('Period controls', _periodControls);

  testWidgets('activity restores scroll and expansion independently', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 420);
    addTearDown(tester.view.reset);
    final yesterday = DateTime.now().toUtc().subtract(const Duration(days: 1));
    final now = DateTime.utc(yesterday.year, yesterday.month, yesterday.day, 12);

    final store = DataStore()..loadData();

    await store.commitTracking(
      activities: [
        ReadingActivity(
          id: 'morning',
          bookId: 'alice',
          bookTitle: 'Alice',
          source: 'reader',
          startTime: now.subtract(const Duration(hours: 1)),
          endTime: now.subtract(const Duration(minutes: 58)),
          createdAt: now,
        ),
        ReadingActivity(
          id: 'manual',
          bookId: 'alice',
          bookTitle: 'Alice',
          startTime: now.subtract(const Duration(minutes: 10)),
          endTime: now,
          createdAt: now,
        ),
      ],
    );

    addTearDown(store.dispose);
    final bucket = PageStorageBucket();

    Future<void> openPage(int revision) async {
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: store,
          child: MaterialApp(
            theme: AppTheme.dark,
            home: PageStorage(
              bucket: bucket,
              child: Scaffold(
                body: StatisticsActivityTab(key: ValueKey(revision), now: () => now),
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
    }

    await openPage(0);
    final scrollKey = find.byKey(const PageStorageKey('statistics-activity-scroll'));
    // Mimic the saved zero offset from the web failure. Expansion rows must
    // never read a numeric scroll offset as their boolean state.
    bucket.writeState(tester.element(scrollKey), 0.0);
    await openPage(1);
    expect(tester.takeException(), isNull);
    final scrollable = find.descendant(of: scrollKey, matching: find.byType(Scrollable)).first;
    final finished = find.text('books completed');
    await tester.scrollUntilVisible(finished, 120, scrollable: scrollable);
    final totals = find.ancestor(of: finished, matching: find.byType(Wrap)).first;
    final filters = find.ancestor(of: find.text('Filters'), matching: find.byType(Wrap)).first;
    expect(find.text('Log reading'), findsNothing);
    expect(tester.getTopLeft(finished).dx, tester.getTopLeft(filters).dx);
    expect(tester.getTopLeft(totals).dy - tester.getBottomLeft(filters).dy, Spacing.lg + Spacing.sm);
    final bookRow = find.widgetWithText(ExpansionTile, 'Alice');
    await tester.scrollUntilVisible(bookRow, 200, scrollable: scrollable);
    await tester.ensureVisible(find.text('Alice'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    final offset = tester.state<ScrollableState>(scrollable).position.pixels;
    expect(offset, greaterThan(0));
    await openPage(2);
    expect(tester.takeException(), isNull);
    expect(tester.state<ScrollableState>(scrollable).position.pixels, closeTo(offset, 1));
    expect(find.text('Goal history'), findsNothing);
    await tester.scrollUntilVisible(bookRow, -200, scrollable: scrollable);
    expect(find.text('10m'), findsOneWidget);
    final tile = tester.widget<ExpansionTile>(bookRow);
    final expandedChild = find.byWidget(tile.children.first);
    await tester.ensureVisible(expandedChild);
    await tester.pumpAndSettle();
    expect(expandedChild.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in [390.0, 1440.0]) {
    testWidgets('page alignment updates statistics with standard margins at $width', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final preferences = PreferencesProvider(await SharedPreferences.getInstance());
      addTearDown(preferences.dispose);
      await pumpStatistics(tester, size: Size(width, 1000), preferences: preferences);
      final period = find.byKey(const ValueKey('statistics-period-week'));
      final margin = width < 840 ? 16.0 : 24.0;
      final custom = width < 600
          ? find.widgetWithIcon(IconButton, Icons.date_range_outlined)
          : find.widgetWithIcon(OutlinedButton, Icons.date_range_outlined);
      Rect controlsBounds() => tester.getRect(period).expandToInclude(tester.getRect(custom));
      final tabs = find.byType(TabBar);

      if (width >= Breakpoints.desktopSmall) {
        final bounds = tester.getRect(tabs);
        expect(bounds.bottom, ComponentSizes.appBarHeight + BorderWidths.thin);
        expect(bounds.left, margin);
        expect(bounds.right, width - margin);
      }

      expect(tester.getRect(period).left, margin);
      expect(controlsBounds().top, tester.getRect(find.byType(TabBar)).bottom + margin);
      expect(tester.getCenter(period).dy, tester.getCenter(custom).dy);
      expect(tester.getRect(custom).right, width - margin);
      preferences.pageAlignment = 'center';
      await tester.pumpAndSettle();
      final centeredMargin = width > 1168 ? (width - 1120) / 2 : margin;
      if (width >= Breakpoints.desktopSmall) {
        expect(tester.getRect(tabs).left, centeredMargin);
        expect(tester.getRect(tabs).right, width - centeredMargin);
        expect(tester.getRect(tabs).bottom, ComponentSizes.appBarHeight + BorderWidths.thin);
      }

      expect(tester.getRect(period).left, centeredMargin);
      expect(controlsBounds().top, tester.getRect(find.byType(TabBar)).bottom + margin);
      expect(tester.getRect(custom).right, width - centeredMargin);
      preferences.pageAlignment = 'left';
      await tester.pumpAndSettle();
      expect(tester.getRect(period).left, margin);
      expect(tester.getRect(custom).right, width - margin);
      expect(tester.takeException(), isNull);
    });
  }

  for (final width in [390.0, 1200.0]) {
    testWidgets('Monday Week shows all seven days at $width', (tester) async {
      await pumpStatistics(tester, size: Size(width, 1000), at: DateTime(2026, 11, 2, 12));
      expect(find.text('Nov 2, 2026 – Nov 8, 2026'), findsOneWidget);

      for (final metric in ['Time', 'Pages']) {
        await tester.tap(find.text(metric).first);
        await tester.pumpAndSettle();
        final chart = tester.widget<ReadingActivityBarChart>(find.byType(ReadingActivityBarChart));
        expect(chart.activities.map((day) => day.date), List.generate(7, (i) => DateTime(2026, 11, 2 + i)));
        expect(chart.activities.skip(1).every((day) => day.readingMinutes == 0 && day.pagesRead == 0), isTrue);

        for (var day = 0; day < 7; day++) {
          expect(
            find.descendant(
              of: find.byType(ReadingActivityBarChart),
              matching: find.byKey(ValueKey('activity-axis-tick-$day')),
            ),
            findsOneWidget,
          );
        }

        if (width > 600) {
          for (final day in ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun']) {
            expect(find.descendant(of: find.byType(ReadingActivityBarChart), matching: find.text(day)), findsOneWidget);
          }
        }
      }

      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('period and chart controls update totals while broader scopes stay explicit', (tester) async {
    await pumpStatistics(tester, size: const Size(1200, 900), at: DateTime(2026, 12, 27, 12));
    expect(find.text('30m'), findsWidgets);
    expect(find.byType(ReadingActivityBarChart), findsOneWidget);
    await tester.tap(find.text('Pages').first);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ReadingActivityBarChart>(find.byType(ReadingActivityBarChart)).metric,
      ReadingActivityMetric.pages,
    );
    await tester.tap(find.text('All time'));
    await tester.pumpAndSettle();
    expect(find.byType(StatSectionCard), findsNWidgets(6));
    expect(find.text('Books completed'), findsOneWidget);
    expect(find.text('1h 30m'), findsWidgets);
    final dateButton = find.widgetWithIcon(OutlinedButton, Icons.date_range_outlined);
    expect(tester.getTopLeft(find.text('1h 30m').first).dy, tester.getBottomLeft(dateButton).dy + Spacing.lg);
    expect(find.textContaining('latest 60 days'), findsNothing);
    final genreCard = find.widgetWithText(StatSectionCard, 'Reading by genre');
    expect(genreCard, findsOneWidget);
    expect(find.text('No books in your library'), findsOneWidget);
    final categoryIcon = find.descendant(of: genreCard, matching: find.byIcon(Icons.category_outlined));
    expect(categoryIcon, findsOneWidget);
    expect(find.text('Unspecified'), findsNothing);
    final pages = find.descendant(of: genreCard, matching: find.text('Pages'));
    await tester.ensureVisible(pages);
    await tester.tap(pages);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: genreCard, matching: find.text('No data in this range')),
      findsOneWidget,
    );
    expect(categoryIcon, findsOneWidget);
    expect(find.text('Unspecified'), findsNothing);
    expect(find.text('30'), findsWidgets);
    expect(find.textContaining('≈'), findsNothing);
    expect(find.text('Lifetime streaks'), findsNothing);
    expect(find.text('Current streak'), findsOneWidget);
    expect(find.text('Best streak'), findsOneWidget);
    expect(find.byType(ReadingBarChart), findsNWidgets(2));
    expect(find.byType(ExpansionTile), findsNothing);
    expect(find.byType(Divider), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom dates do not falsely select Week and cancelling preserves the range', (tester) async {
    await pumpStatistics(tester, size: const Size(1200, 900));
    final week = find.byKey(const ValueKey('statistics-period-week'));
    final weekSemantics = find.ancestor(of: week, matching: find.byType(Semantics)).first;
    bool? weekSelected() => tester.widget<Semantics>(weekSemantics).properties.selected;

    final dateButton = find.widgetWithIcon(OutlinedButton, Icons.date_range_outlined);
    final material = tester.widget<Material>(find.descendant(of: dateButton, matching: find.byType(Material)));
    expect(material.shape, isA<StadiumBorder>());
    await tester.tap(dateButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply').last);
    await tester.pumpAndSettle();
    expect(weekSelected(), isFalse);
    await tester.tap(dateButton);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(weekSelected(), isFalse);
    await tester.tap(find.text('Week'));
    await tester.pumpAndSettle();
    expect(weekSelected(), isTrue);
    expect(find.text('This week'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, 'Custom range'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('independent columns follow content and activity controls share the header', (tester) async {
    await pumpStatistics(tester, size: const Size(1200, 1000));
    final cards = find.byType(StatSectionCard);
    expect(tester.getTopLeft(cards.at(1)).dy, tester.getBottomLeft(cards.at(0)).dy + Spacing.lg);
    expect(tester.getTopLeft(cards.at(4)).dy, tester.getBottomLeft(cards.at(3)).dy + Spacing.lg);
    for (final (title, firstRow) in [('Reading habits', 'Sessions'), ('Books by status', 'Unread')]) {
      final card = find.widgetWithText(StatSectionCard, title);
      final row = find.descendant(of: card, matching: find.text(firstRow));
      expect(tester.getTopLeft(row).dy - tester.getBottomLeft(find.text(title)).dy, Spacing.md);
    }
    final habits = find.widgetWithText(StatSectionCard, 'Reading habits');
    final rows = find.descendant(of: habits, matching: find.byType(StatDetailRow));
    expect(rows, findsNWidgets(6));
    for (final row in rows.evaluate()) {
      final leader = find.descendant(of: find.byWidget(row.widget), matching: find.byType(CustomPaint));
      expect(tester.getSize(leader).width, greaterThan(0));
      final label = find.byWidget((row.widget as StatDetailRow).label);
      final box = tester.renderObject<RenderBox>(label);
      final baseline = box.getDryBaseline(box.constraints, TextBaseline.alphabetic)!;
      expect(tester.getBottomLeft(leader).dy, closeTo(tester.getTopLeft(label).dy + baseline, 0.01));
    }
    expect(find.text('Reading by book'), findsOneWidget);
    final header = tester.getRect(find.text('Reading activity'));
    final controls = tester.getRect(find.byType(ChoiceChip).first);
    expect(controls.left, greaterThan(header.right));
    expect(controls.center.dy, greaterThan(header.center.dy));
    expect(controls.center.dy, lessThan(header.bottom + 24));

    final help = find.byIcon(Icons.help_outline);
    await tester.ensureVisible(find.text('Weekly'));
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.text('Average reading time per day', findRichText: true), findsOneWidget);
    await tester.tap(find.text('Time of day'));
    await tester.pumpAndSettle();
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.text('Total reading time in each 4-hour block', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone custom range stays beside periods and empty states omit explanatory copy', (tester) async {
    await pumpStatistics(tester, size: const Size(320, 740), empty: true);
    final week = tester.getRect(find.byKey(const ValueKey('statistics-period-week')));
    final custom = tester.getRect(find.widgetWithIcon(IconButton, Icons.date_range_outlined));
    expect(custom.center.dy, closeTo(week.center.dy, 1));
    expect(custom.right, closeTo(304, 1));
    expect(find.text('Custom range'), findsNothing);
    expect(find.textContaining('Read a book or log reading'), findsNothing);
    expect(find.textContaining('Daily average uses'), findsNothing);
    await tester.tap(find.byTooltip('Custom range'));
    await tester.pumpAndSettle();
    expect(find.text('Select date range'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final scenario in [
    (name: 'small phone', size: const Size(320, 740), scale: 1.0, theme: AppTheme.light),
    (name: 'large text', size: const Size(390, 844), scale: 2.0, theme: AppTheme.dark),
    (name: 'tablet e-ink', size: const Size(768, 1024), scale: 1.3, theme: AppTheme.eink),
    (name: 'desktop', size: const Size(1440, 900), scale: 1.0, theme: AppTheme.dark),
  ]) {
    testWidgets('${scenario.name} keeps populated and empty content usable', (tester) async {
      await pumpStatistics(tester, size: scenario.size, scale: scenario.scale, theme: scenario.theme);
      expect(tester.takeException(), isNull);

      final cards = find.byType(StatSectionCard);
      final insets = [
        for (final (index, card) in tester.widgetList<StatSectionCard>(cards).indexed)
          tester.getTopLeft(find.text(card.title)).dy - tester.getTopLeft(cards.at(index)).dy,
      ];

      expect(insets, everyElement(closeTo(insets.first, 0.01)));

      if (scenario.size.width < Breakpoints.desktopSmall) {
        expect(cards, findsNWidgets(6));

        for (var index = 1; index < 6; index++) {
          final gap = tester.getTopLeft(cards.at(index)).dy - tester.getBottomLeft(cards.at(index - 1)).dy;
          expect(gap, closeTo(Spacing.lg, 0.01));
        }
      }

      await tester.scrollUntilVisible(
        find.text('Reading by genre'),
        300,
        scrollable: find
            .descendant(
              of: find.byKey(const PageStorageKey('statistics-overview-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await pumpStatistics(tester, size: scenario.size, scale: scenario.scale, theme: scenario.theme, empty: true);
      expect(find.text('No reading time in this range'), findsOneWidget);
      expect(find.byType(ReadingActivityBarChart), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
