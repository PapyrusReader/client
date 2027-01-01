import 'package:papyrus/services/reading_device_identity.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/tracking_repository.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/goal_period_record.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';

typedef GoalWindow = ({ReadingGoal goal, GoalRange range});

class GoalsProvider extends ChangeNotifier {
  GoalsProvider({DateTime Function()? now, this.watchClock = true, this.loadProgress = true, this.paged = false})
    : _now = now ?? DateTime.now;
  final bool watchClock;
  final bool loadProgress;
  final bool paged;
  List<(String, DateTime, DateTime)> _page = [];
  List<GoalProgress>? _pageResults;
  int _request = 0;
  List<ReadingActivity>? _progressEntries;
  int _revision = 0;
  DateTime? _progressResetAt;
  List<ReadingActivity> get progressEntries => _progressEntries ?? store.readingActivities;

  final DateTime Function() _now;
  DataStore? _store;
  Object? _pendingSave;
  String? _progressError;
  String? _saveError;
  Timer? _clock;
  DataStore get store => _store!;

  String? get error {
    if (_store?.isLoaded != true && _store?.libraryLoadError != null) {
      return 'Your reading goals will appear when the connection is restored.';
    }

    return _progressError ?? _saveError;
  }

  bool get isLoading {
    final awaitingProgress = !paged && loadProgress && _store?.history != null && _progressEntries == null;
    return (_store?.isLoaded != true || awaitingProgress) && error == null;
  }

  DateTime get now => _now().toUtc();

  void attach(DataStore dataStore) {
    if (identical(_store, dataStore)) {
      return;
    }

    _request++;
    _page = [];
    _pageResults = null;
    _store?.removeListener(_changed);
    _store = dataStore;
    _revision++;
    _pendingSave = null;
    _saveError = null;
    _progressError = null;
    _progressEntries = null;
    _progressResetAt = dataStore.statisticsResetAt;
    dataStore.addListener(_changed);

    if (watchClock) {
      _clock ??= Timer.periodic(const Duration(minutes: 1), (_) => _changed());
    }
    // Attaching from a page's dependency update must not persist periods and
    // notify the DataStore's listeners while that page is still building.

    scheduleMicrotask(() {
      if (identical(_store, dataStore)) {
        _changed();
      }
    });
  }

  void _changed() {
    _page = [];
    _pageResults = null;
    _request++;
    final revision = ++_revision;
    _progressError = null;

    if (!store.isLoaded) {
      _pendingSave = null;
      _saveError = null;
    }

    if (!store.isLoaded || store.history == null || _progressResetAt != store.statisticsResetAt) {
      _progressEntries = null;
      _progressResetAt = store.statisticsResetAt;
    }

    if (!paged && loadProgress && store.isLoaded && store.history != null) {
      unawaited(_refreshProgress(revision));
    }

    notifyListeners();

    if (loadProgress && _pendingSave == null && _store?.isLoaded == true) {
      unawaited(_sealPeriods());
    }
  }

  Future<void> _refreshProgress(int revision) async {
    final history = store.history!;

    final starts = [
      for (final goal in store.storedGoals)
        if (!goal.isArchived && GoalCalendar.currentPeriod(goal, now).end.isAfter(now))
          GoalCalendar.currentPeriod(goal, now).start,
    ];

    if (starts.isEmpty) {
      _progressEntries = const [];
      return;
    }

    // A save and its database snapshot both refresh progress. Keep the last
    // result available so goal changes can be projected immediately.
    final start = starts.reduce((a, b) => a.isBefore(b) ? a : b);
    final range = GoalRange(start, now.add(const Duration(microseconds: 1)));

    try {
      final entries = await history.entries(range: range);
      if (_revision != revision || _store?.history != history) return;
      _progressEntries = entries;
    } catch (_) {
      if (_revision != revision || _store?.history != history) return;
      _progressError = 'Unable to load goal progress.';
    }

    notifyListeners();
  }

  List<GoalProgress> get current => store.goalDefinitions
      .where((goal) => !goal.isArchived)
      .map((goal) => projectGoal(goal, progressEntries, now))
      .where((progress) => progress.range.end.isAfter(now))
      .toList();

  List<ReadingGoal> get activeGoals => current.map((progress) => progress.projected).toList();
  List<ReadingGoal> get completedGoals => store.goalDefinitions.where((goal) => goal.isArchived).toList();
  bool get hasActiveGoals => current.isNotEmpty;
  bool get hasCompletedGoals => store.goalPeriods.isNotEmpty || completedGoals.isNotEmpty;
  GoalProgress progress(ReadingGoal goal) => projectGoal(goal, progressEntries, now);

  Map<String, ReadingGoal> get historyDefinitions => {
    for (final record in store.goalPeriods) record.goalId: record.definition,
    for (final goal in store.goalDefinitions) goal.id: goal,
  };

  ReadingGoal? historyGoal(String? id) {
    if (id == null) {
      return null;
    }

    return store.getReadingGoal(id) ??
        store.storedGoalPeriods.where((record) => record.goalId == id).lastOrNull?.definition;
  }

  Iterable<ReadingGoal> get activityGoals sync* {
    yield* store.storedGoals;

    // Deleted goals may have multiple closed periods. Use the same last definition as history.
    final past = <String, ReadingGoal>{};

    for (final record in store.storedGoalPeriods) {
      if (store.getReadingGoal(record.goalId) == null) {
        past[record.goalId] = record.definition;
      }
    }

    yield* past.values;
  }

  List<GoalProgress> get history => periodHistory().toList();

  Iterable<GoalProgress> periodHistory({String? goalId}) =>
      windows(goalId: goalId).map((period) => projectGoal(period.goal, progressEntries, now, period: period.range));

  List<GoalWindow> windows({
    String? goalId,
    GoalType? type,
    GoalRange? dates,
    bool includeArchived = true,
  }) {
    final periods = <(String, DateTime), ({ReadingGoal goal, GoalRange range})>{};
    final instant = now;

    bool includes(ReadingGoal goal) =>
        (goalId == null || goal.id == goalId) &&
        (type == null || goal.type == type) &&
        (includeArchived || store.getReadingGoal(goal.id)?.isArchived != true);

    void add(ReadingGoal goal, GoalRange range) {
      if (!store.isAfterStatisticsReset(range.end)) {
        return;
      }

      if (dates == null || range.start.isBefore(dates.end) && range.end.isAfter(dates.start)) {
        periods[(goal.id, range.start)] = (goal: goal, range: range);
      }
    }

    for (final goal in store.goalDefinitions.where(includes)) {
      for (final period in GoalCalendar.pastPeriods(goal, instant)) {
        add(goal, period);
      }
    }

    for (final record in store.goalPeriods) {
      final goal = store.getReadingGoal(record.goalId) ?? record.definition;

      if (includes(goal)) {
        add(goal, GoalRange(record.definition.startDate, record.definition.endDate));
      }
    }

    final sorted = periods.values.toList()
      ..sort((left, right) {
        final byDate = right.range.end.compareTo(left.range.end);
        return byDate != 0 ? byDate : left.goal.id.compareTo(right.goal.id);
      });

    return sorted;
  }

  /// Page definitions first. A filter may select disjoint periods years apart.
  List<GoalProgress>? pageProgress(List<GoalWindow> windows) {
    final history = store.history;
    if (history == null || windows.isEmpty) return _project(windows, store.readingActivities);
    final key = [for (final entry in windows) (entry.goal.id, entry.range.start, entry.range.end)];
    if (listEquals(key, _page)) return _pageResults;
    _page = key;
    _pageResults = null;
    final request = ++_request;

    scheduleMicrotask(() async {
      final entries = <String, ReadingActivity>{};
      final seen = <(DateTime, DateTime)>{};
      try {
        for (final period in windows) {
          if (request != _request) return;
          final range = period.range;
          if (!seen.add((range.start, range.end))) continue;
          for (final entry in await history.entries(range: range)) {
            entries[entry.id] = entry;
          }
        }

        if (request != _request || history != _store?.history) return;
        _progressEntries = entries.values.toList();
        _pageResults = _project(windows, progressEntries);
        _progressError = null;
      } catch (_) {
        if (request != _request || history != _store?.history) return;
        _progressError = 'Unable to load goal progress.';
        _pageResults = const [];
      }

      notifyListeners();
    });
    return null;
  }

  List<GoalProgress> _project(List<GoalWindow> windows, List<ReadingActivity> entries) {
    final instant = now;
    final effective = effectiveActivities(entries);
    return [
      for (final period in windows)
        projectGoal(
          period.goal,
          effective.where(
            (entry) => entry.startTime.isBefore(period.range.end) && !entry.endTime.isBefore(period.range.start),
          ),
          instant,
          period: period.range,
        ),
    ];
  }

  Future<void> _sealPeriods() async {
    final request = Object();
    _pendingSave = request;
    String? saveError;

    try {
      final target = store.trackingRepository;
      final known = store.goalPeriods.map((value) => value.id).toSet();
      final records = <GoalPeriodRecord>[];

      for (final goal in store.goalDefinitions) {
        for (final period in GoalCalendar.pastPeriods(goal, now)) {
          if (!store.isAfterStatisticsReset(period.end)) {
            continue;
          }

          final id = const Uuid().v5(
            Namespace.url.value,
            'papyrus:goal-period:${goal.id}:${period.start.microsecondsSinceEpoch}',
          );

          if (known.contains(id)) {
            continue;
          }

          final rule = ruleAt(goal, period.end.subtract(const Duration(microseconds: 1)));

          final definition = goal.copyWith(
            startDate: period.start,
            endDate: period.end,
            targetValue: rule.target,
            title: rule.title,
            isActive: rule.active,
            isArchived: rule.archived,
            isRecurring: false,
            rules: goal.rules.where((rule) => rule.at.isBefore(period.end)).toList(),
          );

          records.add(GoalPeriodRecord(id: id, goalId: goal.id, definition: definition));
        }
      }

      if (records.isNotEmpty) {
        await store.commitTracking(periods: records, repository: target);
      }
    } catch (_) {
      saveError = 'Could not save goal history. Please try again.';
    }

    if (_pendingSave == request) {
      _saveError = saveError;
      _pendingSave = null;
    }
  }

  Future<void> loadGoals() => store.waitUntilLoaded();
  Future<void> refresh() => _sealPeriods();

  Future<void> createGoal({
    required GoalType type,
    required int target,
    required GoalPeriod period,
    bool isRecurring = true,
    DateTime? startDate,
    DateTime? endDate,
    String? title,
    GoalScope scope = GoalScope.library,
    String? scopeId,
    List<String> bookIds = const [],
    int minimumMinutes = 5,
    String? timezone,
    String? replaceGoalId,
    TrackingRepository? repository,
  }) async {
    final origin = repository ?? store.trackingRepository;
    final replacing = replaceGoalId == null ? null : store.getReadingGoal(replaceGoalId);

    if (replaceGoalId != null && replacing == null) {
      throw StateError('This goal no longer exists.');
    }

    if (target < 1 || minimumMinutes < 1 || minimumMinutes > 1440) {
      throw ArgumentError('Targets must be positive.');
    }

    final selected = bookIds.toSet().toList()..sort();

    if (selected.length > 1000) {
      throw ArgumentError('Choose up to 1,000 books.');
    }

    if (scope == GoalScope.book && selected.isEmpty && scopeId != null) {
      selected.add(scopeId);
    }

    if (scope == GoalScope.book && selected.isEmpty || scope == GoalScope.shelf && scopeId == null) {
      throw ArgumentError('Choose books or a shelf.');
    }

    if (scope != GoalScope.book && selected.isNotEmpty) {
      throw ArgumentError('Book selection requires a book scope.');
    }

    if (scope == GoalScope.book && type == GoalType.books && target > selected.length) {
      throw ArgumentError('Target cannot exceed the number of selected books.');
    }

    final zone = timezone ?? await GoalCalendar.deviceTimezone();
    final created = now;

    final range = period == GoalPeriod.custom
        ? GoalRange(startDate ?? created, endDate ?? GoalCalendar.nextDay(created.add(const Duration(days: 30)), zone))
        : GoalCalendar.calendarPeriod(period, created, zone);

    if (!range.end.isAfter(created)) {
      throw ArgumentError('The deadline must be in the future.');
    }

    final goal = ReadingGoal(
      id: const Uuid().v4(),
      type: type,
      targetValue: target,
      period: period,
      startDate: range.start,
      endDate: range.end,
      createdAt: created,
      title: title?.trim().isEmpty == true ? null : title,
      timezone: zone,
      scope: scope,
      scopeId: scope == GoalScope.book ? selected.first : scopeId,
      bookIds: selected.length > 1 ? List.unmodifiable(selected) : const [],
      minimumMinutes: minimumMinutes,
      isRecurring: period != GoalPeriod.custom && isRecurring,
      rules: [GoalRule(at: created, target: target, title: title?.trim().isEmpty == true ? null : title)],
    );

    await store.commitTracking(
      goals: [if (replacing != null) _revisedGoal(replacing, archived: true, active: false), goal],
      repository: origin,
    );
  }

  Future<void> updateGoal({
    required String goalId,
    int? target,
    String? title,
    GoalType? type,
    TrackingRepository? repository,
  }) async {
    final goal = store.getReadingGoal(goalId);

    if (goal == null) {
      throw StateError('This goal no longer exists.');
    }

    if (type != null && type != goal.type) {
      await createGoal(
        type: type,
        target: target ?? goal.targetValue,
        period: goal.period,
        isRecurring: goal.isRecurring,
        endDate: goal.endDate,
        title: title ?? goal.title,
        scope: goal.scope,
        scopeId: goal.scopeId,
        bookIds: goal.bookIds,
        minimumMinutes: goal.minimumMinutes,
        timezone: goal.timezone,
        replaceGoalId: goalId,
        repository: repository,
      );

      return;
    }

    if (target != null && target < 1) {
      throw ArgumentError('Target must be positive.');
    }

    if (target != null &&
        goal.type == GoalType.books &&
        goal.scope == GoalScope.book &&
        target > goal.selectedBookIds.length) {
      throw ArgumentError('Target cannot exceed the number of selected books.');
    }

    await _revise(goal, target: target, title: title, repository: repository);
  }

  Future<void> _revise(
    ReadingGoal goal, {
    int? target,
    String? title,
    bool? active,
    bool? archived,
    TrackingRepository? repository,
  }) => store.commitTracking(
    goals: [_revisedGoal(goal, target: target, title: title, active: active, archived: archived)],
    repository: repository,
  );

  ReadingGoal _revisedGoal(ReadingGoal goal, {int? target, String? title, bool? active, bool? archived}) {
    var at = now;

    final rules = goal.rules.isEmpty
        ? [
            GoalRule(
              at: goal.createdAt,
              target: goal.targetValue,
              title: goal.title,
              active: goal.isActive,
              archived: goal.isArchived,
            ),
          ]
        : [...goal.rules];

    if (!at.isAfter(rules.last.at)) {
      at = rules.last.at.add(const Duration(microseconds: 1));
    }

    final rule = GoalRule(
      at: at,
      target: target ?? goal.targetValue,
      title: title ?? goal.title,
      active: active ?? goal.isActive,
      archived: archived ?? goal.isArchived,
    );

    return goal.copyWith(
      targetValue: rule.target,
      title: rule.title,
      isActive: rule.active,
      isArchived: rule.archived,
      rules: [...rules, rule],
    );
  }

  Future<void> pauseGoal(String id, bool paused, {TrackingRepository? repository}) =>
      _revise(store.getReadingGoal(id)!, active: !paused, repository: repository);

  Future<void> archiveGoal(String id, {TrackingRepository? repository}) =>
      _revise(store.getReadingGoal(id)!, archived: true, active: false, repository: repository);

  Future<void> restoreGoal(String id, {TrackingRepository? repository}) =>
      _revise(store.getReadingGoal(id)!, archived: false, active: true, repository: repository);

  GoalPeriodRecord? archivedPeriod(GoalProgress? history) {
    if (history == null || !history.goal.isArchived || store.getReadingGoal(history.goal.id) != null) {
      return null;
    }

    return store.storedGoalPeriods.where((record) {
      final definition = record.definition;
      return record.goalId == history.goal.id &&
          definition.isArchived &&
          definition.startDate.isAtSameMomentAs(history.range.start) &&
          definition.endDate.isAtSameMomentAs(history.range.end);
    }).firstOrNull;
  }

  Future<void> deleteArchivedPeriod(GoalProgress history, {TrackingRepository? repository}) async {
    final period = archivedPeriod(history);

    if (period != null) {
      await store.commitTracking(deleteArchivedPeriodId: period.id, repository: repository);
    }
  }

  Future<void> deleteGoal(String id, {TrackingRepository? repository}) async {
    await _sealPeriods();
    final goal = store.getReadingGoal(id);

    if (goal == null) {
      return;
    }

    if (goal.isArchived) {
      await store.commitTracking(deleteGoalId: id, repository: repository);
      return;
    }

    final period = GoalCalendar.currentPeriod(goal, now);

    final record = GoalPeriodRecord(
      id: const Uuid().v5(Namespace.url.value, 'papyrus:goal-period:$id:${period.start.microsecondsSinceEpoch}'),
      goalId: id,
      definition: goal.copyWith(
        startDate: period.start,
        endDate: now.isBefore(period.end) ? now : period.end,
        isRecurring: false,
        isArchived: true,
        isActive: false,
        rules: [
          ...goal.rules,
          GoalRule(
            at: goal.rules.isNotEmpty && !now.isAfter(goal.rules.last.at)
                ? goal.rules.last.at.add(const Duration(microseconds: 1))
                : now,
            target: goal.targetValue,
            title: goal.title,
            active: false,
            archived: true,
          ),
        ],
      ),
    );

    await store.commitTracking(periods: [record], deleteGoalId: id, repository: repository);
  }

  Future<List<ReadingActivity>> _originals(ReadingActivity original) async {
    final ids = {original.id, ...original.constituentIds};
    final history = store.history;
    if (history == null) return store.effectiveReadingActivities.where((entry) => ids.contains(entry.id)).toList();
    final entries = await history.entries(ids: ids, bookId: original.bookId);
    if (_store?.history != history || entries.isEmpty) throw StateError('The selected activity changed.');
    return entries;
  }

  Future<void> logReading({
    required Book book,
    required DateTime end,
    int minutes = 0,
    int pages = 0,
    bool finished = false,
    String? note,
    ReadingActivity? correcting,
    TrackingRepository? repository,
  }) async {
    if (end.isAfter(now) || minutes < 0 || pages < 0 || minutes == 0 && pages == 0 && !finished) {
      throw ArgumentError('Choose a past time and enter reading time, pages, or completion.');
    }

    final created = now;
    final shelfIds = correcting?.shelfIds ?? store.getShelfIdsForBook(book.id);

    final activities = <ReadingActivity>[
      if (correcting != null)
        for (final entry in await _originals(correcting)) store.reversalFor(entry, note: 'Corrected entry'),
    ];

    if (minutes > 0 || pages > 0) {
      activities.add(
        ReadingActivity(
          id: const Uuid().v4(),
          bookId: book.id,
          bookTitle: book.title,
          startTime: end.subtract(Duration(minutes: minutes)),
          endTime: end,
          createdAt: created,
          deviceId: ReadingDeviceIdentity.current,
          pages: pages,
          shelfIds: shelfIds,
          note: note,
        ),
      );
    }

    if (finished) {
      activities.add(
        ReadingActivity(
          id: const Uuid().v4(),
          bookId: book.id,
          bookTitle: book.title,
          startTime: end,
          endTime: end,
          createdAt: created,
          deviceId: ReadingDeviceIdentity.current,
          kind: 'completion',
          shelfIds: shelfIds,
          note: note,
        ),
      );
    }

    final anotherCompletion = store.effectiveReadingActivities.any(
      (activity) => activity.bookId == book.id && activity.kind == 'completion' && activity.id != correcting?.id,
    );

    final updated = switch (finished) {
      true => book.copyWith(readingStatus: LibraryReadingStatus.completed, completedAt: end),
      false when correcting?.kind == 'completion' && !anotherCompletion => book.copyWith(
        readingStatus: LibraryReadingStatus.inProgress,
        clearCompletedAt: true,
      ),
      false => book.copyWith(
        lastReadAt: book.lastReadAt != null && book.lastReadAt!.isAfter(end) ? book.lastReadAt : end,
      ),
    };

    await store.commitTracking(activities: activities, book: updated, previousBook: book, repository: repository);
  }

  Future<void> reverseActivity(ReadingActivity original, {TrackingRepository? repository}) async {
    final book = store.getBook(original.bookId);

    final anotherCompletion = store.effectiveReadingActivities.any(
      (activity) => activity.bookId == original.bookId && activity.kind == 'completion' && activity.id != original.id,
    );

    await store.commitTracking(
      activities: [
        for (final entry in await _originals(original)) store.reversalFor(entry, note: 'Undone from activity history'),
      ],
      book: original.kind == 'completion' && book?.readingStatus == LibraryReadingStatus.completed && !anotherCompletion
          ? book!.copyWith(readingStatus: LibraryReadingStatus.inProgress, clearCompletedAt: true)
          : null,
      previousBook: book,
      repository: repository,
    );
  }

  @override
  void dispose() {
    _request++;
    _clock?.cancel();
    _store?.removeListener(_changed);
    _store = null;
    super.dispose();
  }
}
