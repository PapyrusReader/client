import 'package:papyrus/goals/goal_progress.dart';

typedef _Interval = (int, int);

class ReadingPatterns {
  const ReadingPatterns(this.weekdays, this.timeOfDay);
  final List<int?> weekdays;
  final List<int> timeOfDay;
  static const hoursPerBand = 4;

  factory ReadingPatterns.fromPeriod(GoalProgress period) {
    final days = List.generate(7, (_) => <_Interval>[]);
    final bands = List.generate(24 ~/ hoursPerBand, (_) => <_Interval>[]);

    for (final entry in period.activities) {
      final timed = entry.source == 'reader' || entry.deviceType == 'physical_timer';

      for (final interval in period.activityIntervals[entry.id] ?? const <_Interval>[]) {
        _splitInterval(interval, days, timed ? bands : null);
      }
    }

    final first = period.range.start.toLocal();
    final end = period.range.end.toLocal();
    final count = DateTime.utc(
      end.year,
      end.month,
      end.day,
    ).difference(DateTime.utc(first.year, first.month, first.day)).inDays;

    int? average(int index) {
      final offset = (index + 1 - first.weekday) % 7;
      final occurrences = (count + 6 - offset) ~/ 7;
      return occurrences == 0
          ? null
          : (unionMicroseconds(days[index]) / Duration.microsecondsPerSecond / occurrences).round();
    }

    return ReadingPatterns(List.generate(7, average), [
      for (final band in bands) (unionMicroseconds(band) / Duration.microsecondsPerSecond).round(),
    ]);
  }

  // Split in civil time, measure in elapsed seconds, and merge overlaps across books.
  static void _splitInterval(_Interval interval, List<List<_Interval>> days, List<List<_Interval>>? bands) {
    var start = interval.$1;

    while (start < interval.$2) {
      final local = DateTime.fromMicrosecondsSinceEpoch(start);
      final index = local.hour ~/ hoursPerBand;
      final boundary = DateTime(local.year, local.month, local.day, (index + 1) * hoursPerBand);
      final next = boundary.microsecondsSinceEpoch;
      final stop = next < interval.$2 ? next : interval.$2;
      days[local.weekday - 1].add((start, stop));
      bands?[index].add((start, stop));
      start = stop;
    }
  }
}
