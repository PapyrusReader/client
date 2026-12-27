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
  final days = <DateTime, Map<String, List<ReadingActivity>>>{};
  final contributions = goalProgress?.contributionsByDay;

  if (contributions != null) {
    for (final day in contributions.entries) {
      final books = days[day.key] = {};

      for (final entry in day.value.reversed) {
        books.putIfAbsent(entry.bookId, () => []).add(entry);
      }
    }

    return _bookGroups(days);
  }

  final sorted = [...activities]
    ..sort((left, right) {
      final time = right.endTime.compareTo(left.endTime);
      return time != 0 ? time : left.id.compareTo(right.id);
    });

  for (final entry in sorted) {
    // A reader interval crossing midnight belongs to each exposed day. Keep
    // its original identity so inspecting or correcting it still edits one entry.
    final entryDays = <DateTime>{};

    if (entry.kind == 'reading' && entry.endTime.isAfter(entry.startTime)) {
      var cursor = entry.startTime;

      if (range != null && cursor.isBefore(range.start)) {
        cursor = range.start;
      }

      final end = range != null && range.end.isBefore(entry.endTime) ? range.end : entry.endTime;

      while (cursor.isBefore(end)) {
        entryDays.add(GoalCalendar.midnight(cursor, timezone));
        cursor = GoalCalendar.nextDay(cursor, timezone);
      }
    } else if (range == null || range.contains(entry.endTime)) {
      entryDays.add(GoalCalendar.midnight(entry.endTime, timezone));
    }

    for (final day in entryDays) {
      days.putIfAbsent(day, () => {}).putIfAbsent(entry.bookId, () => []).add(entry);
    }
  }

  return _bookGroups(days);
}

List<ActivityGroup> _bookGroups(Map<DateTime, Map<String, List<ReadingActivity>>> days) {
  final dates = days.keys.toList()..sort((left, right) => right.compareTo(left));

  return [
    for (final day in dates)
      for (final entries in days[day]!.values) (day, entries),
  ];
}
