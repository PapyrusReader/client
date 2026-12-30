import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/reading_activity_calendar.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';

typedef ActivityQuery = ({
  Set<String>? shelf,
  Set<String>? topic,
  ReadingGoal? selected,
  String? bookId,
  String kind,
  String timezone,
  DateTime now,
  int year,
  GoalRange yearRange,
  GoalRange range,
});

typedef ActivitySummary = ({
  int seconds,
  int finishedBooks,
  int pages,
  List<int> years,
  Map<DateTime, ReadingActivityDay> calendar,
});

typedef ActivityHeader = ({
  DateTime day,
  String bookId,
  String title,
  DateTime first,
  DateTime last,
  bool completed,
  bool multiple,
});

const activityPageSize = 10;
typedef ActivityPage = ({List<ActivityHeader> rows, int total});

/// Bound to the local database and reset cutoff of one library snapshot.
abstract interface class ActivityRepository {
  Future<ActivitySummary> summary(ActivityQuery query);
  Future<ActivityPage> page(ActivityQuery query, int index);
  Future<List<ReadingActivity>> sessions(ActivityQuery query, ActivityHeader header);
  Future<List<ReadingActivity>> entries({GoalRange? range, String? bookId, Set<String>? ids});
  Future<Map<DateTime, int>> dailyMicroseconds(String timezone, DateTime now);
  Future<DateTime?> firstRead();
  Future<List<ReadingActivity>> recentSessions(int limit);
}
