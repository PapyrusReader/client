import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/activity_groups.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/goals/reading_activity_calendar.dart';
import 'package:papyrus/models/reading_activity.dart';

typedef ActivityInput = ({List<ReadingActivity> ledger, ActivityQuery query});
typedef ActivityResult = ({
  ActivitySummary summary,
  Set<String> corrected,
  List<ActivityGroup> groups,
});

ActivityResult calculateActivity(ActivityInput request) {
  final input = request.query;
  final ledger = request.ledger;
  final range = input.range;
  final timezone = input.timezone;
  final now = input.now;
  final corrected = ledger
      .where((activity) => activity.kind == 'reversal')
      .map((activity) => activity.correctionOf)
      .whereType<String>()
      .toSet();

  final filtered = _filterActivities(ledger, input, corrected);
  final visible = filtered.where((entry) => _inRange(entry, range)).toList();
  final totals = projectReadingTotals(visible, range.start, range.end, timezone: timezone, now: now);
  final calendarEntries = input.kind == 'corrected' ? const <ReadingActivity>[] : filtered;
  return (
    groups: groupActivityDays(visible, timezone, range),
    corrected: corrected,
    summary: (
      seconds: totals.seconds,
      finishedBooks: totals.finishedBooks,
      pages: totals.pages.floor(),
      years: _activityYears(filtered, input),
      calendar: readingActivityCalendar(calendarEntries, range: input.yearRange, timezone: timezone, now: now),
    ),
  );
}

List<ReadingActivity> _filterActivities(List<ReadingActivity> ledger, ActivityQuery input, Set<String> corrected) {
  final scoped = ledger.where((activity) => _matchesScope(activity, input));
  bool matchesKind(ReadingActivity activity) => switch (input.kind) {
    'reader' => activity.source == 'reader',
    'manual' => activity.source != 'reader',
    'completed' => activity.kind == 'completion',
    _ => true,
  };

  // Resolve reversals before filtering by source, since a manual correction can undo reader activity.
  return input.kind == 'corrected'
      ? scoped.where((activity) => corrected.contains(activity.id) && activity.kind != 'reversal').toList()
      : effectiveActivities(scoped).where(matchesKind).toList();
}

bool _matchesScope(ReadingActivity activity, ActivityQuery input) {
  final goal = input.selected;
  if (input.bookId != null && input.bookId != activity.bookId) {
    return false;
  }

  if (input.shelf?.contains(activity.bookId) == false || input.topic?.contains(activity.bookId) == false) {
    return false;
  }

  return goal == null || matchesGoal(goal, activity);
}

bool _inRange(ReadingActivity activity, GoalRange range) {
  if (activity.kind == 'reading' && activity.endTime.isAfter(activity.startTime)) {
    return activity.endTime.isAfter(range.start) && activity.startTime.isBefore(range.end);
  }

  return range.contains(activity.endTime);
}

List<int> _activityYears(List<ReadingActivity> filtered, ActivityQuery input) {
  final timezone = input.timezone;
  final currentYear = GoalCalendar.local(input.now, timezone).year;
  final availableYears = {currentYear, input.year};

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

  return availableYears.where((y) => y <= currentYear).toList()..sort((a, b) => b.compareTo(a));
}
