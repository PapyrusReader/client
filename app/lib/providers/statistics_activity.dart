import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/activity_groups.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/goals/reading_activity_calendar.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';

typedef ActivityInput = ({List<ReadingActivity> ledger, ActivityQuery query});
typedef ActivityResult = ({
  ActivitySummary summary,
  Set<String> corrected,
  List<ActivityGroup> groups,
});

ActivityResult calculateActivity(ActivityInput request) {
  final input = request.query;
  final ledger = request.ledger;
  final (:shelf, :topic, :selected, :range, :now, :timezone, :year, :yearRange, bookId: _, kind: _) = input;
  final scoped = ledger
      .where(
        (activity) =>
            (input.bookId == null || input.bookId == activity.bookId) &&
            (shelf == null || shelf.contains(activity.bookId)) &&
            (topic == null || topic.contains(activity.bookId)) &&
            (selected == null || matchesGoal(selected, activity)),
      )
      .toList();

  final corrected = ledger
      .where((activity) => activity.kind == 'reversal')
      .map((activity) => activity.correctionOf)
      .whereType<String>()
      .toSet();

  bool matchesKind(ReadingActivity activity) => switch (input.kind) {
    'reader' => activity.source == 'reader',
    'manual' => activity.source != 'reader',
    'completed' => activity.kind == 'completion',
    _ => true,
  };

  // Resolve reversals before filtering by source, since a manual correction can undo reader activity.
  final filtered = input.kind == 'corrected'
      ? scoped.where((activity) => corrected.contains(activity.id) && activity.kind != 'reversal').toList()
      : effectiveActivities(scoped).where(matchesKind).toList();

  final visible = filtered.where((activity) {
    if (activity.kind == 'reading' && activity.endTime.isAfter(activity.startTime)) {
      return activity.endTime.isAfter(range.start) && activity.startTime.isBefore(range.end);
    }

    return range.contains(activity.endTime);
  }).toList();

  final totals = projectGoal(
    ReadingGoal(
      id: 'activity-summary',
      type: GoalType.minutes,
      targetValue: 1,
      period: GoalPeriod.custom,
      createdAt: range.start,
      startDate: range.start,
      endDate: range.end,
      timezone: timezone,
      isRecurring: false,
    ),
    visible,
    now,
    period: range,
  );

  final calendarEntries = input.kind == 'corrected' ? const <ReadingActivity>[] : filtered;
  final currentYear = GoalCalendar.local(now, timezone).year;
  final availableYears = {currentYear, year};
  for (final entry in filtered) {
    final first = GoalCalendar.local(entry.startTime, timezone).year;
    final point = entry.kind == 'reading' && entry.startTime.isBefore(entry.endTime)
        ? entry.endTime.subtract(const Duration(microseconds: 1))
        : entry.endTime;
    final last = GoalCalendar.local(point, timezone).year;
    for (var y = first; y <= last && y <= currentYear; y++) {
      availableYears.add(y);
    }
  }
  final years = availableYears.where((y) => y <= currentYear).toList()..sort((a, b) => b.compareTo(a));

  return (
    groups: groupActivityDays(visible, timezone, range),
    corrected: corrected,
    summary: (
      seconds: totals.seconds,
      finishedBooks: totals.finishedBooks,
      pages: totals.pages.floor(),
      years: years,
      calendar: readingActivityCalendar(calendarEntries, range: yearRange, timezone: timezone, now: now),
    ),
  );
}
