import 'dart:math';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';

class GoalProgress {
  const GoalProgress({
    required this.goal,
    required this.range,
    required this.elapsedEnd,
    required this.seconds,
    required this.pages,
    required this.finishedBooks,
    required this.days,
    required this.activities,
    required this.estimated,
    required this.qualifiedDays,
    this.contributionsByDay = const {},
    this.activityIntervals = const {},
    this.pageCredits = const {},
    this.hasOverlappingTime = false,
    this.hasCreationCutoff = false,
  });

  final ReadingGoal goal;
  final GoalRange range;
  final DateTime elapsedEnd;
  final int seconds;
  final double pages;
  final int finishedBooks;
  final int days;
  final List<ReadingActivity> activities;
  final bool estimated;
  final Set<DateTime> qualifiedDays;

  final Map<DateTime, List<ReadingActivity>> contributionsByDay;

  /// Eligible intervals in Unix microseconds, used for presentation only.
  final Map<String, List<(int, int)>> activityIntervals;

  final Map<String, Map<DateTime, double>> pageCredits;
  final bool hasOverlappingTime;
  final bool hasCreationCutoff;

  Iterable<(int, int)> _intervalsFor(ReadingActivity activity) => [
    for (final id in activity.constituentIds.isEmpty ? [activity.id] : activity.constituentIds)
      ...?activityIntervals[id],
  ];

  int eligibleSecondsFor(ReadingActivity activity) =>
      unionMicroseconds(_intervalsFor(activity).toList()) ~/ Duration.microsecondsPerSecond;

  int get value => min(goal.targetValue, switch (goal.type) {
    GoalType.books => finishedBooks,
    GoalType.pages => pages.floor(),
    GoalType.minutes => seconds ~/ 60,
    GoalType.days => days,
  });

  Set<DateTime> get creditedDays => goal.type == GoalType.days && days > goal.targetValue
      ? (qualifiedDays.toList()..sort()).take(goal.targetValue).toSet()
      : qualifiedDays;

  double pagesFor(ReadingActivity activity, {DateTime? day}) {
    final ids = activity.constituentIds.isEmpty ? [activity.id] : activity.constituentIds;
    var total = 0.0;
    for (final id in ids) {
      final credits = pageCredits[id];
      if (credits == null) continue;
      total += day == null ? credits.values.fold(0.0, (total, value) => total + value) : credits[day] ?? 0;
    }
    return total;
  }

  int secondsForDay(Iterable<ReadingActivity> entries, GoalRange day) {
    final start = day.start.microsecondsSinceEpoch;
    final end = day.end.microsecondsSinceEpoch;

    return unionMicroseconds([
          for (final entry in entries)
            for (final interval in _intervalsFor(entry))
              if (interval.$1 < end && interval.$2 > start) (max(start, interval.$1), min(end, interval.$2)),
        ]) ~/
        Duration.microsecondsPerSecond;
  }

  double get fraction {
    final currentValue = switch (goal.type) {
      GoalType.minutes => seconds / 60,
      GoalType.pages => pages,
      _ => value,
    };

    return (currentValue / goal.targetValue).clamp(0, 1);
  }

  bool get reached => fraction >= 1;
  ReadingGoal get projected => goal.copyWith(currentValue: value, estimatedPages: estimated);
}

GoalRule ruleAt(ReadingGoal goal, DateTime at) => _GoalRules(goal).at(at);

/// Sort once per projection. A revision applies at its timestamp, including
/// when several revisions share the same instant.
class _GoalRules {
  _GoalRules(ReadingGoal goal)
    : initial = GoalRule(
        at: goal.createdAt,
        target: goal.targetValue,
        title: goal.title,
        active: goal.isActive,
        archived: goal.isArchived,
      ),
      revisions = [...goal.rules]..sort((left, right) => left.at.compareTo(right.at));

  final GoalRule initial;
  final List<GoalRule> revisions;

  int firstAfter(DateTime instant) {
    var low = 0;
    var high = revisions.length;

    while (low < high) {
      final middle = (low + high) ~/ 2;

      if (revisions[middle].at.isAfter(instant)) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }

    return low;
  }

  GoalRule at(DateTime instant) => beforeRevision(firstAfter(instant));

  GoalRule beforeRevision(int index) => index == 0 ? initial : revisions[index - 1];
}

bool matchesGoal(ReadingGoal goal, ReadingActivity activity) => switch (goal.scope) {
  GoalScope.library => true,
  GoalScope.book => goal.selectedBookIds.contains(activity.bookId),
  GoalScope.shelf => activity.shelfIds.contains(goal.scopeId),
};

/// UTC interval unions remove concurrent-device double counting.
int unionMicroseconds(List<(int, int)> ranges) {
  if (ranges.isEmpty) {
    return 0;
  }

  ranges.sort((left, right) => left.$1.compareTo(right.$1));
  var start = ranges.first.$1;
  var end = ranges.first.$2;
  var total = 0;

  for (final range in ranges.skip(1)) {
    if (range.$1 <= end) {
      end = max(end, range.$2);
    } else {
      total += end - start;
      start = range.$1;
      end = range.$2;
    }
  }

  return total + end - start;
}

/// Normalized ranges can put a whole page just below an integer after scaling.
double normalizePageCount(double pages) {
  final whole = pages.roundToDouble();
  return (pages - whole).abs() < 1e-9 ? whole : pages;
}

int _firstTouchingRange(List<(double, double)> ranges, double start) {
  // Sequential reading usually extends the last range.
  var index = ranges.length;

  while (index > 0 && ranges[index - 1].$2 >= start) {
    index--;
  }

  return index;
}

/// Merge a page extent into the sorted, disjoint ranges for one book, day and page key.
double _addCoverage(List<(double, double)> ranges, double start, double end) {
  if (end <= start) {
    return 0;
  }

  final index = _firstTouchingRange(ranges, start);

  if (index < ranges.length) {
    final (from, to) = ranges[index];

    if (from <= start && end <= to) {
      return 0;
    }
  }

  var next = index;
  var previousLength = 0.0;

  while (next < ranges.length && ranges[next].$1 <= end) {
    previousLength += ranges[next].$2 - ranges[next].$1;
    start = min(start, ranges[next].$1);
    end = max(end, ranges[next].$2);
    next++;
  }

  ranges.replaceRange(index, next, [(start, end)]);
  return end - start - previousLength;
}

/// First instant at which the union of the intervals reaches the requested duration.
int? _timeTargetEnd(List<(int, int)> intervals, int remaining) {
  intervals.sort((left, right) => left.$1.compareTo(right.$1));
  var previousEnd = intervals.first.$1;

  for (final (start, end) in intervals) {
    final from = max(start, previousEnd);

    if (from >= end) {
      continue;
    }

    if (end - from >= remaining) {
      return from + remaining;
    }

    remaining -= end - from;
    previousEnd = end;
  }

  return null;
}

GoalProgress projectReadingTotals(
  List<ReadingActivity> readingActivities,
  DateTime start,
  DateTime end, {
  required String timezone,
  String? bookId,
  DateTime? now,
}) => projectGoal(
  ReadingGoal(
    id: 'projection',
    type: GoalType.minutes,
    targetValue: 1,
    period: GoalPeriod.custom,
    startDate: start.toUtc(),
    endDate: end.toUtc(),
    createdAt: start.toUtc(),
    timezone: timezone,
    isRecurring: false,
    scope: bookId == null ? GoalScope.library : GoalScope.book,
    scopeId: bookId,
  ),
  readingActivities,
  (now ?? end).toUtc(),
);

GoalProgress projectGoal(
  ReadingGoal definition,
  Iterable<ReadingActivity> ledger,
  DateTime now, {
  GoalRange? period,
  bool collectContributions = false,
  bool collectPageCredits = false,
}) {
  final range = period ?? GoalCalendar.currentPeriod(definition, now);
  return _GoalProjection(definition, range, now, collectContributions, collectPageCredits).calculate(ledger);
}

ReadingGoal _periodGoal(ReadingGoal definition, GoalRange range, DateTime now, _GoalRules rules) {
  final historical = !range.end.isAfter(now);
  final rule = rules.at(historical ? range.end.subtract(const Duration(microseconds: 1)) : now);

  return definition.copyWith(
    targetValue: rule.target,
    title: rule.title,
    startDate: range.start,
    endDate: range.end,
    isActive: historical ? rule.active : definition.isActive,
    isArchived: historical
        ? (!definition.isRecurring && definition.isArchived || rule.archived)
        : definition.isArchived,
  );
}

class _GoalProjection {
  _GoalProjection(this.definition, this.range, this.now, this.collectContributions, this.collectPageCredits);

  final ReadingGoal definition;
  final GoalRange range;
  final DateTime now;
  final bool collectContributions;
  final bool collectPageCredits;
  late final rules = _GoalRules(definition);
  late final goal = _periodGoal(definition, range, now, rules);
  late final cutoff = definition.createdAt.isAfter(range.start) ? definition.createdAt : range.start;
  late final limit = range.end.isBefore(now) ? range.end : now;
  final times = <DateTime, List<(int, int)>>{};
  final pages = <String, List<(double, double)>>{};
  final scales = <String, double>{};
  final books = <String>{};
  final contributions = <DateTime, List<ReadingActivity>>{};
  final counted = <ReadingActivity>[];
  final activityIntervals = <String, List<(int, int)>>{};
  var hasCreationCutoff = false;
  final pageCredits = <String, Map<DateTime, double>>{};
  late double remainingPages = goal.targetValue.toDouble();
  var pageCount = 0.0;
  var estimated = false;

  GoalProgress calculate(Iterable<ReadingActivity> ledger) {
    final effective = effectiveActivities(ledger)
      ..sort((left, right) {
        final order = left.endTime.compareTo(right.endTime);
        return order == 0 ? left.id.compareTo(right.id) : order;
      });

    for (final activity in effective) {
      if (!matchesGoal(definition, activity)) {
        continue;
      }

      // An interval can cross rule changes. Check page exposure instants
      // separately from the elapsed reading time.
      final creditedPoint = _recordPoint(activity);
      final creditedTime = activity.kind == 'reading' && _recordTime(activity);

      if (creditedPoint || creditedTime) {
        counted.add(activity);
      }
    }

    return _result();
  }

  bool _eligibleAt(DateTime point) {
    if (point.isBefore(cutoff) || !point.isBefore(range.end)) {
      return false;
    }

    final rule = rules.at(point);
    return !point.isAfter(now) && rule.active && !rule.archived;
  }

  bool _recordPoint(ReadingActivity activity) {
    final point = activity.kind == 'reading' && activity.endTime.isAfter(activity.startTime)
        ? activity.endTime.subtract(const Duration(microseconds: 1))
        : activity.endTime;

    if (!_eligibleAt(point) && activity.coverage.isEmpty) {
      return false;
    }

    if (activity.kind == 'completion') {
      _recordCompletion(activity, point);
      return true;
    }

    if (activity.kind != 'reading') {
      return false;
    }

    return _recordExposures(activity, point);
  }

  bool _recordExposures(ReadingActivity activity, DateTime point) {
    final byDay = <DateTime, List<PageCoverage>>{};

    for (final extent in activity.coverage) {
      final days = {
        for (final instant in extent.credits(point))
          if (!instant.isBefore(activity.startTime) && _eligibleAt(instant))
            GoalCalendar.midnight(instant, goal.timezone),
      };

      for (final day in days) {
        byDay.putIfAbsent(day, () => []).add(extent);
      }
    }

    if (activity.pages > 0) byDay.putIfAbsent(GoalCalendar.midnight(point, goal.timezone), () => []);

    for (final day in byDay.entries) {
      _recordPages(activity, day.key, day.value);
    }

    return byDay.isNotEmpty;
  }

  void _recordCompletion(ReadingActivity activity, DateTime point) {
    final first = books.add(activity.bookId);

    if (!collectContributions || goal.type != GoalType.books) {
      return;
    }

    if (first && books.length <= goal.targetValue) {
      final day = GoalCalendar.midnight(point, goal.timezone);
      contributions.putIfAbsent(day, () => []).add(activity);
    }
  }

  void _recordPages(ReadingActivity activity, DateTime day, List<PageCoverage> extents) {
    var added = activity.pages.toDouble();

    for (final coverage in extents) {
      final bookRange = coverage.bookRange(activity.bookId);
      final extent = bookRange ?? coverage;
      final key = '${day.toIso8601String()}:${activity.bookId}:${extent.key}';
      final ranges = pages.putIfAbsent(key, () => []);
      final extended = _addCoverage(ranges, extent.start, extent.end);

      // Book coordinates survive metadata edits. Older chapter records
      // retain their original per-day calibration.
      final scale = bookRange?.pagesPerUnit ?? scales.putIfAbsent(key, () => coverage.pagesPerUnit);
      final earnsCredit = extended > 0 && remainingPages > added;
      estimated |= coverage.estimated && (goal.type != GoalType.pages || earnsCredit);
      added += extended * scale;
    }

    pageCount += added;

    if (goal.type == GoalType.pages) {
      _creditPages(activity, day, added);
    } else if (collectPageCredits && added > 0) {
      // The activity table needs each entry's share of the deduplicated daily total.
      pageCredits.putIfAbsent(activity.id, () => {})[day] = added;
    }
  }

  void _creditPages(ReadingActivity activity, DateTime day, double added) {
    if (added <= 0 || remainingPages <= 0) {
      return;
    }

    final credit = min(normalizePageCount(added), remainingPages);
    remainingPages = normalizePageCount(remainingPages - credit);

    if (collectContributions) {
      pageCredits.putIfAbsent(activity.id, () => {})[day] = credit;
      contributions.putIfAbsent(day, () => []).add(activity);
    }
  }

  bool _recordTime(ReadingActivity activity) {
    var cursor = activity.startTime.isAfter(cutoff) ? activity.startTime : cutoff;
    final end = activity.endTime.isBefore(limit) ? activity.endTime : limit;
    var contributed = false;

    while (cursor.isBefore(end)) {
      final next = rules.firstAfter(cursor);
      final rule = rules.beforeRevision(next);
      final stop = _intervalEnd(cursor, end, next);

      if (rule.active && !rule.archived) {
        _recordInterval(activity, cursor, stop);
        contributed = true;
      }

      cursor = stop;
    }

    return contributed;
  }

  DateTime _intervalEnd(DateTime cursor, DateTime end, int next) {
    final midnight = GoalCalendar.nextDay(cursor, goal.timezone);
    final stop = midnight.isBefore(end) ? midnight : end;

    if (next < rules.revisions.length && rules.revisions[next].at.isBefore(stop)) {
      return rules.revisions[next].at;
    }

    return stop;
  }

  void _recordInterval(ReadingActivity activity, DateTime start, DateTime stop) {
    final day = GoalCalendar.midnight(start, goal.timezone);
    final interval = (start.microsecondsSinceEpoch, stop.microsecondsSinceEpoch);
    times.putIfAbsent(day, () => []).add(interval);
    activityIntervals.putIfAbsent(activity.id, () => []).add(interval);
    hasCreationCutoff |= activity.startTime.isBefore(definition.createdAt);

    final timeGoal = goal.type == GoalType.minutes || goal.type == GoalType.days;

    if (!collectContributions || !timeGoal) {
      return;
    }

    final entries = contributions.putIfAbsent(day, () => []);

    if (entries.isEmpty || entries.last != activity) {
      entries.add(activity);
    }
  }

  GoalProgress _result() {
    final dailyMicros = times.map((day, intervals) => MapEntry(day, unionMicroseconds(intervals)));

    final qualified = dailyMicros.entries
        .where((entry) => entry.value >= definition.minimumMinutes * Duration.microsecondsPerMinute)
        .map((entry) => entry.key)
        .toSet();

    final totalMicros = dailyMicros.values.fold<int>(0, (total, value) => total + value);

    final creditedMicros = collectContributions ? _creditTime(qualified, totalMicros) : totalMicros;
    counted.sort((left, right) => right.startTime.compareTo(left.startTime));

    return GoalProgress(
      goal: goal,
      range: range,
      elapsedEnd: limit,
      seconds: totalMicros ~/ Duration.microsecondsPerSecond,
      pages: normalizePageCount(pageCount),
      finishedBooks: books.length,
      days: qualified.length,
      activities: counted,
      estimated: estimated,
      qualifiedDays: qualified,
      contributionsByDay: contributions,
      pageCredits: pageCredits,
      activityIntervals: activityIntervals,
      hasCreationCutoff: hasCreationCutoff,
      hasOverlappingTime:
          activityIntervals.values.fold<int>(0, (total, ranges) => total + unionMicroseconds([...ranges])) >
          creditedMicros,
    );
  }

  int _creditTime(Set<DateTime> qualified, int totalMicros) {
    final dailyCutoffs = <DateTime, int>{};
    final dayGoal = goal.type == GoalType.days;
    final completedTimeGoal =
        goal.type == GoalType.minutes && totalMicros >= goal.targetValue * Duration.microsecondsPerMinute;

    if (dayGoal) {
      final days = qualified.toList()..sort();

      for (final day in days.take(goal.targetValue)) {
        dailyCutoffs[day] = _timeTargetEnd(times[day]!, goal.minimumMinutes * Duration.microsecondsPerMinute)!;
      }
    } else if (completedTimeGoal) {
      final completion = _timeTargetEnd(
        times.values.expand((intervals) => intervals).toList(),
        goal.targetValue * Duration.microsecondsPerMinute,
      )!;

      for (final day in times.keys) {
        dailyCutoffs[day] = completion;
      }
    } else {
      return totalMicros;
    }

    return _clipIntervals(dailyCutoffs);
  }

  int _clipIntervals(Map<DateTime, int> dailyCutoffs) {
    final creditedIds = <DateTime, Set<String>>{};

    activityIntervals.updateAll((id, intervals) {
      final credited = <(int, int)>[];

      for (final (start, end) in intervals) {
        final instant = DateTime.fromMicrosecondsSinceEpoch(start, isUtc: true);
        final day = GoalCalendar.midnight(instant, goal.timezone);
        final cutoff = dailyCutoffs[day];

        if (cutoff != null && start < cutoff) {
          credited.add((start, min(end, cutoff)));
          creditedIds.putIfAbsent(day, () => {}).add(id);
        }
      }

      return credited;
    });

    for (final day in contributions.entries) {
      final ids = creditedIds[day.key];
      day.value.removeWhere((entry) => ids == null || !ids.contains(entry.id));
    }

    contributions.removeWhere((day, entries) => entries.isEmpty);
    return unionMicroseconds(activityIntervals.values.expand((intervals) => intervals).toList());
  }
}
