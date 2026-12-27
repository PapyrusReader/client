import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/models/reading_activity.dart';

typedef ActivityGroup = (DateTime, List<ReadingActivity>);

List<ActivityGroup> groupActivityDays(
  List<ReadingActivity> activities,
  String timezone,
  GoalRange? range, {
  GoalProgress? goalProgress,
}) {
  if (goalProgress != null) {
    return _bookGroups(goalProgress.contributionsByDay.map((day, entries) => MapEntry(day, entries.reversed)));
  }

  final days = <DateTime, List<ReadingActivity>>{};
  final sorted = [...activities]
    ..sort((left, right) {
      final time = right.endTime.compareTo(left.endTime);
      return time != 0 ? time : left.id.compareTo(right.id);
    });

  for (final entry in sorted) {
    for (final day in _activityDays(entry, timezone, range)) {
      days.putIfAbsent(day, () => []).add(entry);
    }
  }

  return _bookGroups(days);
}

// Keep one editable entry even when an interval spans several calendar days.
Iterable<DateTime> _activityDays(ReadingActivity entry, String timezone, GoalRange? range) sync* {
  final interval = entry.kind == 'reading' && entry.endTime.isAfter(entry.startTime);

  if (!interval) {
    if (range == null || range.contains(entry.endTime)) {
      yield GoalCalendar.midnight(entry.endTime, timezone);
    }
    return;
  }

  final start = range?.start ?? entry.startTime;
  final stop = range?.end ?? entry.endTime;
  var cursor = entry.startTime.isBefore(start) ? start : entry.startTime;
  final end = entry.endTime.isAfter(stop) ? stop : entry.endTime;

  while (cursor.isBefore(end)) {
    yield GoalCalendar.midnight(cursor, timezone);
    cursor = GoalCalendar.nextDay(cursor, timezone);
  }
}

List<ActivityGroup> _bookGroups(Map<DateTime, Iterable<ReadingActivity>> days) {
  final dates = days.keys.toList()..sort((left, right) => right.compareTo(left));
  final groups = <ActivityGroup>[];

  for (final day in dates) {
    final books = <String, List<ReadingActivity>>{};

    for (final entry in days[day]!) {
      books.putIfAbsent(entry.bookId, () => []).add(entry);
    }

    groups.addAll(books.values.map((entries) => (day, entries)));
  }

  return groups;
}
