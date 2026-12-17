import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:papyrus/pages/goals_page.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'support/tracking_app.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('real EPUB/PDF reader activity reaches Goals and survives closing', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final app = TrackingValidationApp();
    await app.initialize();
    await tester.pumpWidget(app.build());
    await tester.pumpAndSettle();
    expect(find.byType(GoalsPage), findsOneWidget);

    Future<void> closeReader() async {
      await Navigator.of(tester.element(find.byType(PapyrusReader))).maybePop();

      for (var frame = 0; frame < 100 && find.byType(GoalsPage).evaluate().isEmpty; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(find.byType(GoalsPage), findsOneWidget);
    }

    Future<ReaderController> openReader(String format) async {
      await tester.tap(find.text('Open $format'));

      for (var frame = 0; frame < 150; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
        final reader = tester.widgetList<PapyrusReader>(find.byType(PapyrusReader)).firstOrNull;
        if (reader?.controller?.snapshot.contentReady == true) return reader!.controller!;
      }

      fail('The $format reader did not display a page.');
    }

    Future<void> finishAndClose(ReaderController controller) async {
      final seek = controller.goToProgress(1);
      for (var frame = 0; frame < 100 && !controller.snapshot.atEnd; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(controller.snapshot.atEnd, isTrue);
      await seek.timeout(const Duration(seconds: 5));
      expect(find.byType(AlertDialog), findsNothing);
      await closeReader();
    }

    for (final format in ['epub', 'pdf']) {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final reader = await openReader(format);

      // EPUB cover-only chapters have no text coverage, so turn to readable content.
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(seconds: 1));

        if (format == 'epub' && i >= 3 && i <= 5 && find.byTooltip('Next').evaluate().isNotEmpty) {
          await tester.tap(find.byTooltip('Next'));
        }

        if (app.store.readingActivities.any((activity) => activity.bookId == format && activity.coverage.isNotEmpty)) {
          break;
        }
      }

      await finishAndClose(reader);

      final saved = await app.database.getById(format);
      expect(saved!.readingStatus, LibraryReadingStatus.completed);
      expect(saved.completedAt, isNotNull);
      expect(
        app.store.readingActivities.where((entry) => entry.bookId == format && entry.kind == 'completion'),
        hasLength(1),
      );

      final reopened = await openReader(format);
      expect(reopened.snapshot.atEnd, isTrue, reason: 'Reopening $format should restore its last page.');
      final viewport = tester.getRect(find.byType(PapyrusReader));
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(Offset(viewport.left + viewport.width * .15, viewport.center.dy));
      await gesture.moveBy(const Offset(30, 0));
      await tester.pump();
      await gesture.moveBy(Offset(viewport.width * .6, 0));
      await tester.pump(const Duration(milliseconds: 80));
      await gesture.up();
      for (
        var frame = 0;
        frame < 100 && app.store.getBook(format)?.readingStatus != LibraryReadingStatus.inProgress;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(reopened.snapshot.atEnd, isFalse, reason: 'Swiping back must leave the last $format page.');
      expect(app.store.getBook(format)!.readingStatus, LibraryReadingStatus.inProgress);
      var turned = false;
      final previous = reopened.goPrevious().then((_) => turned = true);
      for (var frame = 0; frame < 100 && (!turned || !reopened.snapshot.contentReady); frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await previous.timeout(const Duration(seconds: 5));
      final reopenedLocator = reopened.snapshot.locator;
      await closeReader();
      final earlier = (await app.database.getById(format))!;
      expect(earlier.readingStatus, LibraryReadingStatus.inProgress);
      expect(earlier.currentPosition, lessThan(saved.currentPosition));

      final resumed = await openReader(format);
      expect(resumed.snapshot.atEnd, isFalse);
      expect((await app.database.getById(format))!.readingStatus, LibraryReadingStatus.inProgress);
      expect(resumed.snapshot.locator, reopenedLocator);
      await finishAndClose(resumed);
      final finishedAgain = (await app.database.getById(format))!;
      expect(finishedAgain.readingStatus, LibraryReadingStatus.completed);
      expect(finishedAgain.completedAt, saved.completedAt);
      expect(
        app.store.readingActivities.where((entry) => entry.bookId == format && entry.kind == 'completion'),
        hasLength(1),
      );

      final activity = app.store.effectiveReadingActivities
          .where((activity) => activity.bookId == format && activity.kind == 'reading')
          .toList();

      expect(activity, isNotEmpty);
      expect(activity.fold<int>(0, (total, activity) => total + activity.seconds), greaterThanOrEqualTo(10));
      expect(activity.expand((activity) => activity.coverage), isNotEmpty);
    }

    final totals = app.goals.current;
    expect(totals.firstWhere((item) => item.goal.type == GoalType.minutes).seconds, greaterThanOrEqualTo(20));

    binding.reportData = {
      'activity_count': app.store.readingActivities.length,
      'seconds': totals.first.seconds,
      'estimated_pages': totals.first.pages,
      'sources': app.store.readingActivities.map((activity) => activity.source).toSet().toList(),
    };

    await tester.pumpWidget(const SizedBox.shrink());
    await app.close();
  });
}
