import 'package:papyrus/models/reading_session.dart';

/// Coverage of an identified reader page, deduplicated across checkpoints.
class PageCoverage {
  const PageCoverage({
    required this.key,
    required this.start,
    required this.end,
    required this.pagesPerUnit,
    this.estimated = false,
    this.creditOffsets = const [0],
  });

  final String key;
  final double start;
  final double end;
  final double pagesPerUnit;
  final bool estimated;
  final List<int> creditOffsets;

  Iterable<DateTime> credits(DateTime point) sync* {
    for (final offset in creditOffsets) {
      yield point.subtract(Duration(microseconds: offset));
    }
  }

  static String bookKey(String bookId) => '$bookId:epub:book';

  /// Restore the same book coordinates even when a count edit changes the
  /// number of partitions needed to fit the sync limit.
  PageCoverage? bookRange(String bookId) {
    final base = bookKey(bookId);
    if (key == base) return this;
    if (!key.startsWith('$base:')) return null;

    final parts = key.substring(base.length + 1).split(':');
    if (parts.length != 2) return null;
    final units = int.tryParse(parts.first);
    final unit = int.tryParse(parts.last);
    if (units == null || unit == null || units < 2 || units > 9007199254740991 || unit < 0 || unit >= units) {
      return null;
    }

    return PageCoverage(
      key: base,
      start: (unit + start) / units,
      end: (unit + end) / units,
      pagesPerUnit: pagesPerUnit * units,
      estimated: estimated,
    );
  }

  Map<String, dynamic> toJson() => {
    'key': key,
    'start': start,
    'end': end,
    'pages_per_unit': pagesPerUnit,
    'estimated': estimated,
    if (creditOffsets.length != 1 || creditOffsets.first != 0) 'credit_offsets_us': creditOffsets,
  };

  factory PageCoverage.fromJson(Map<String, dynamic> json) => PageCoverage(
    key: json['key'] as String,
    start: (json['start'] as num).toDouble(),
    end: (json['end'] as num).toDouble(),
    pagesPerUnit: (json['pages_per_unit'] as num).toDouble(),
    estimated: json['estimated'] == true,
    creditOffsets: (json['credit_offsets_us'] as List?)?.cast<int>() ?? const [0],
  );
}

/// Append-only reading ledger. Corrections reverse a record and add a replacement.
class ReadingActivity {
  const ReadingActivity({
    required this.id,
    required this.bookId,
    required this.bookTitle,
    required this.startTime,
    required this.endTime,
    required this.createdAt,
    this.sessionId,
    this.startPosition,
    this.endPosition,
    this.deviceType,
    this.recordedSeconds,
    this.constituentIds = const [],
    this.source = 'manual',
    this.kind = 'reading',
    this.deviceId = 'manual',
    this.shelfIds = const [],
    this.pages = 0,
    this.coverage = const [],
    this.note,
    this.correctionOf,
  });

  final String? sessionId;
  final double? startPosition;
  final double? endPosition;
  final String? deviceType;
  final int? recordedSeconds;
  final List<String> constituentIds;
  final String id;
  final String bookId;
  final String bookTitle;
  final DateTime startTime;
  final DateTime endTime;
  final DateTime createdAt;
  final String source;
  final String kind;
  final String deviceId;
  final List<String> shelfIds;
  final int pages;
  final List<PageCoverage> coverage;
  final String? note;
  final String? correctionOf;
  bool get isReaderInterval => kind == 'reading' && source == 'reader' && deviceType != 'physical_timer';
  bool get isEstimated => coverage.any((value) => value.estimated);
  int get seconds => recordedSeconds ?? endTime.difference(startTime).inSeconds;

  ReadingActivity fromCutoff(DateTime cutoff) => ReadingActivity(
    id: id,
    sessionId: sessionId,
    bookId: bookId,
    bookTitle: bookTitle,
    startTime: cutoff,
    endTime: endTime,
    endPosition: endPosition,
    createdAt: createdAt,
    source: source,
    kind: kind,
    deviceId: deviceId,
    deviceType: deviceType,
    shelfIds: shelfIds,
    pages: pages,
    coverage: coverage,
    note: note,
    correctionOf: correctionOf,
  );

  ReadingSession get session => ReadingSession(
    id: id,
    bookId: bookId,
    startTime: startTime,
    endTime: endTime,
    startPosition: startPosition ?? 0,
    endPosition: endPosition,
    pagesRead: pages,
    deviceType: deviceType ?? source,
    deviceName: deviceId,
    createdAt: createdAt,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'session_id': sessionId,
    'start_position': startPosition,
    'end_position': endPosition,
    'device_type': deviceType,
    'book_id': bookId,
    'book_title': bookTitle,
    'start_time': startTime.toUtc().toIso8601String(),
    'end_time': endTime.toUtc().toIso8601String(),
    'created_at': createdAt.toUtc().toIso8601String(),
    'source': source,
    'kind': kind,
    'device_id': deviceId,
    'shelf_ids': shelfIds,
    'pages': pages,
    'coverage': coverage.map((value) => value.toJson()).toList(),
    'note': note,
    'correction_of': correctionOf,
  };

  factory ReadingActivity.fromJson(Map<String, dynamic> json) => ReadingActivity(
    id: json['id'] as String,
    sessionId: json['session_id'] as String?,
    startPosition: (json['start_position'] as num?)?.toDouble(),
    endPosition: (json['end_position'] as num?)?.toDouble(),
    deviceType: json['device_type'] as String?,
    bookId: json['book_id'] as String,
    bookTitle: json['book_title'] as String,
    startTime: DateTime.parse(json['start_time'] as String).toUtc(),
    endTime: DateTime.parse(json['end_time'] as String).toUtc(),
    createdAt: DateTime.parse(json['created_at'] as String).toUtc(),
    source: json['source'] as String? ?? 'manual',
    kind: json['kind'] as String? ?? 'reading',
    deviceId: json['device_id'] as String? ?? 'manual',
    shelfIds: List<String>.from(json['shelf_ids'] as List? ?? []),
    pages: json['pages'] as int? ?? 0,
    coverage: (json['coverage'] as List? ?? [])
        .map((value) => PageCoverage.fromJson(Map<String, dynamic>.from(value as Map)))
        .toList(),
    note: json['note'] as String?,
    correctionOf: json['correction_of'] as String?,
  );
}

List<ReadingActivity> effectiveActivities(Iterable<ReadingActivity> activities) {
  final unique = {for (final value in activities) value.id: value};
  final reversed = unique.values.where((value) => value.kind == 'reversal').map((value) => value.correctionOf).toSet();
  return unique.values.where((value) => value.kind != 'reversal' && !reversed.contains(value.id)).toList();
}

/// Checkpoints remain immutable records; presentation groups a reading session.
List<ReadingActivity> groupReadingActivities(
  Iterable<ReadingActivity> ledger, {
  bool groupUnidentifiedReaderEntries = false,
}) {
  final groups = <(String, String?, String?), List<ReadingActivity>>{};

  for (final entry in ledger) {
    final reader = entry.source == 'reader' && entry.kind == 'reading';
    final timer = entry.deviceType == 'physical_timer' && entry.kind == 'reading';
    final hasSession = (reader || timer) && entry.sessionId != null;
    // The timeline supplies a single civil day when combining unidentified reader entries.
    final byBook = groupUnidentifiedReaderEntries && reader && !hasSession;
    final key = (entry.bookId, hasSession ? entry.sessionId : null, hasSession || byBook ? null : entry.id);
    groups.putIfAbsent(key, () => []).add(entry);
  }

  return groups.values.map(_combineCheckpoints).toList()..sort(_latestFirst);
}

/// The activity timeline supplies one book and one calendar day at a time.
/// Briefly leaving the reader can start a new session ID without ending a sitting.
List<ReadingActivity> dailyBookSessions(Iterable<ReadingActivity> entries) {
  const breakLength = Duration(minutes: 5);
  final ordered = entries.toList()..sort((left, right) => left.startTime.compareTo(right.startTime));
  final readerGroups = <List<ReadingActivity>>[];
  final other = <ReadingActivity>[];
  DateTime? lastEnd;

  for (final entry in ordered) {
    if (!entry.isReaderInterval) {
      other.add(entry);
      lastEnd = null;
      continue;
    }

    if (lastEnd == null || entry.startTime.difference(lastEnd) >= breakLength) {
      readerGroups.add([entry]);
      lastEnd = entry.endTime;
      continue;
    }

    readerGroups.last.add(entry);

    if (entry.endTime.isAfter(lastEnd)) {
      lastEnd = entry.endTime;
    }
  }

  return [...readerGroups.map(_combineCheckpoints), ...groupReadingActivities(other)]..sort(_latestFirst);
}

int _latestFirst(ReadingActivity left, ReadingActivity right) => right.endTime.compareTo(left.endTime);

ReadingActivity _combineCheckpoints(List<ReadingActivity> entries) {
  entries.sort((left, right) => left.startTime.compareTo(right.startTime));

  if (entries.length == 1) {
    return entries.first;
  }

  final first = entries.first;
  final last = entries.reduce((left, right) => left.endTime.isAfter(right.endTime) ? left : right);
  var cursor = first.startTime;
  var end = first.endTime;
  var microseconds = 0;

  for (final entry in entries.skip(1)) {
    if (entry.startTime.isAfter(end)) {
      microseconds += end.difference(cursor).inMicroseconds;
      cursor = entry.startTime;
    }

    if (entry.endTime.isAfter(end)) {
      end = entry.endTime;
    }
  }

  microseconds += end.difference(cursor).inMicroseconds;

  return ReadingActivity(
    id: first.id,
    sessionId: first.sessionId,
    bookId: first.bookId,
    bookTitle: first.bookTitle,
    startTime: first.startTime,
    endTime: last.endTime,
    startPosition: first.startPosition,
    endPosition: last.endPosition,
    deviceType: first.deviceType,
    createdAt: first.createdAt,
    source: first.source,
    deviceId: first.deviceId,
    shelfIds: first.shelfIds,
    recordedSeconds: microseconds ~/ Duration.microsecondsPerSecond,
    pages: entries.fold(0, (total, activity) => total + activity.pages),
    coverage: entries.expand((activity) => activity.coverage).toList(),
    constituentIds: entries.map((activity) => activity.id).toList(),
  );
}
