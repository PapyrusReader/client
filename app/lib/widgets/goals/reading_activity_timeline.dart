import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/activity_groups.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/providers/goals_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/book/private_book_cover.dart';
import 'package:papyrus/widgets/goals/book_activity_sessions.dart';
import 'package:papyrus/widgets/goals/goal_card.dart';
import 'package:papyrus/widgets/goals/log_reading_sheet.dart';
import 'package:papyrus/widgets/shared/pagination_controls.dart';

/// Pages through daily book totals, with session and manual log details on demand.
class ReadingActivityTimeline extends StatefulWidget {
  const ReadingActivityTimeline({
    super.key,
    this.activities = const [],
    this.groups,
    this.paged,
    this.onPageLoadingChanged,
    required this.provider,
    required this.timezone,
    this.correctedIds = const {},
    this.range,
    this.goalProgress,
    this.showSessionTable = false,
  });

  final List<ReadingActivity> activities;
  final List<ActivityGroup>? groups;
  final ({ActivityRepository history, ActivityQuery query, ActivityPage first})? paged;
  final ValueChanged<bool>? onPageLoadingChanged;
  final GoalsProvider provider;
  final String timezone;
  final Set<String> correctedIds;
  final GoalRange? range;
  final GoalProgress? goalProgress;
  final bool showSessionTable;

  @override
  State<ReadingActivityTimeline> createState() => _ReadingActivityTimelineState();
}

class _ReadingActivityTimelineState extends State<ReadingActivityTimeline> {
  ActivityPage? _loaded;
  bool _loading = false;
  int? _failedPage;
  int _revision = 0;
  int _page = 0;

  late var _groups = _groupByDayAndBook();

  void _setLoading(bool loading) {
    if (_loading == loading) return;

    _loading = loading;
    widget.onPageLoadingChanged?.call(loading);
  }

  @override
  void dispose() {
    _setLoading(false);
    super.dispose();
  }

  @override
  void didUpdateWidget(ReadingActivityTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.paged != oldWidget.paged) {
      _revision++;
      _setLoading(false);
      _failedPage = null;
      _loaded = null;

      if (widget.paged == null) {
        _page = 0;
      } else if (_page > 0) {
        final last = (widget.paged!.first.total - 1) ~/ activityPageSize;
        _changePage(_page.clamp(0, last), scroll: false);
      }
    }

    if (oldWidget.groups != widget.groups ||
        oldWidget.activities != widget.activities ||
        oldWidget.timezone != widget.timezone ||
        oldWidget.range?.start != widget.range?.start ||
        oldWidget.range?.end != widget.range?.end) {
      _groups = _groupByDayAndBook();
    }
  }

  List<ActivityGroup> _groupByDayAndBook() =>
      widget.groups ??
      groupActivityDays(widget.activities, widget.timezone, widget.range, goalProgress: widget.goalProgress);

  @override
  Widget build(BuildContext context) {
    final paged = widget.paged;
    final loaded = _loaded ?? paged?.first;
    final pageCount = ((loaded?.total ?? _groups.length) / activityPageSize).ceil();
    // Display the new first page without losing the target across overlapping refreshes.
    final visiblePage = paged != null && _loaded == null ? 0 : _page;
    final page = visiblePage.clamp(0, pageCount > 0 ? pageCount - 1 : 0);
    final pageDays = <DateTime, List<Widget>>{};
    if (loaded != null) {
      for (final header in loaded.rows) {
        pageDays.putIfAbsent(header.day, () => []).add(_bookRow(context, header.day, const [], header: header));
      }
    } else {
      for (final (day, entries) in _groups.skip(page * activityPageSize).take(activityPageSize)) {
        pageDays.putIfAbsent(day, () => []).add(_bookRow(context, day, entries));
      }
    }

    final colors = Theme.of(context).colorScheme;
    final pagination = pageCount > 1
        ? PaginationControls.indexed(
            page: page,
            pageCount: pageCount,
            previousLabel: 'Newer entries',
            nextLabel: 'Older entries',
            onChanged: _changePage,
          )
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (pagination != null && widget.goalProgress != null) pagination,
        for (final (index, day) in pageDays.entries.indexed) ...[
          Padding(
            padding: EdgeInsets.only(
              top: index == 0 && widget.goalProgress != null ? Spacing.xs : Spacing.lg,
              bottom: Spacing.sm,
            ),
            child: Semantics(
              container: true,
              header: true,
              child: Text(
                DateFormat.yMMMEd().format(GoalCalendar.local(day.key, widget.timezone)),
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
          ),
          Material(
            color: colors.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.xl),
              side: BorderSide(color: colors.outlineVariant),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final group in day.value) ...[
                  if (group != day.value.first) const Divider(height: 1),
                  group,
                ],
              ],
            ),
          ),
        ],
        if (_failedPage case final page?)
          TextButton(onPressed: () => _changePage(page), child: const Text('Try again')),
        if (pagination != null && widget.goalProgress == null) ...[
          const SizedBox(height: Spacing.md),
          pagination,
        ],
      ],
    );
  }

  Future<void> _changePage(int page, {bool scroll = true}) async {
    final paged = widget.paged;
    final revision = ++_revision;
    if (paged != null) {
      _setLoading(page != 0);
      if (_failedPage != null) setState(() => _failedPage = null);

      try {
        final result = page == 0 ? paged.first : await paged.history.page(paged.query, page);
        if (!mounted || revision != _revision) return;
        _loaded = result.rows.isEmpty ? paged.first : result;
        if (result.rows.isEmpty) page = 0;
      } catch (_) {
        if (mounted && revision == _revision) {
          _setLoading(false);
          setState(() => _failedPage = page);
        }
        return;
      }
    }

    _setLoading(false);
    setState(() => _page = page);

    if (scroll && widget.goalProgress == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Scrollable.maybeOf(context, axis: Axis.vertical)?.position.ensureVisible(context.findRenderObject()!);
        }
      });
    }
  }

  Widget _bookRow(BuildContext context, DateTime day, List<ReadingActivity> entries, {ActivityHeader? header}) {
    final provider = widget.provider;
    final timezone = widget.timezone;
    final correctedIds = widget.correctedIds;
    final bookId = header?.bookId ?? entries.first.bookId;
    final book = provider.store.bookForHistory(bookId);
    final title = book?.title ?? header?.title ?? entries.first.bookTitle;
    final colors = Theme.of(context).colorScheme;
    final current = entries.where((entry) => !correctedIds.contains(entry.id)).toList();
    final end = GoalCalendar.nextDay(day, timezone);

    final goal = widget.goalProgress?.goal;
    final table = widget.showSessionTable;
    final range = widget.range;
    final paged = widget.paged;
    GoalProgress project(List<ReadingActivity> records) => projectGoal(
      goal ??
          ReadingGoal(
            id: 'timeline',
            type: GoalType.minutes,
            targetValue: 1,
            period: GoalPeriod.custom,
            createdAt: day,
            startDate: day,
            endDate: end,
            timezone: timezone,
            isRecurring: false,
          ),
      // Statistics already separates corrected records from active ones in its filter.
      table ? records : current,
      provider.now,
      collectPageCredits: table,
      period: GoalRange(
        range != null && range.start.isAfter(day) ? range.start : day,
        range != null && range.end.isBefore(end) ? range.end : end,
      ),
    );

    final totals = project(entries);
    final cover = SizedBox(
      width: widget.showSessionTable ? 28 : 36,
      height: widget.showSessionTable ? 42 : 54,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: CoverImage(
          thumbnail: true,
          bookId: book?.id,
          imageUrl: book?.coverUrl,
          mediaId: book?.coverMediaId,
          placeholder: ColoredBox(
            color: colors.primaryContainer,
            child: Icon(
              (header?.completed ?? totals.finishedBooks > 0)
                  ? LibraryReadingStatus.completed.icon
                  : Icons.menu_book_outlined,
              color: colors.onPrimaryContainer,
              size: 20,
            ),
          ),
        ),
      ),
    );

    final bookTitle = Tooltip(
      message: title,
      excludeFromSemantics: true,
      child: Text(
        title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.titleSmall,
      ),
    );

    final key = PageStorageKey('activity-book-$bookId-${day.toIso8601String()}');

    if (widget.showSessionTable) {
      return BookActivitySessions(
        key: key,
        title: bookTitle,
        authors: book?.allAuthors.trim() ?? '',
        cover: cover,
        entries: entries,
        correctedIds: correctedIds,
        provider: provider,
        totals: totals,
        deferred: header == null
            ? null
            : (
                header: header,
                query: paged!.query,
                load: () async {
                  final entries = await paged.history.sessions(paged.query, header);
                  return (entries: entries, totals: project(entries));
                },
              ),
      );
    }

    final progress = widget.goalProgress;
    final metric = progress?.goal.type;
    final dayRange = GoalRange(day, end);
    final seconds = progress?.secondsForDay(current, dayRange) ?? totals.seconds;
    final pages = metric == GoalType.pages
        ? current.fold(0.0, (total, entry) => total + progress!.pagesFor(entry, day: day))
        : totals.pages;

    final summary = [
      if ((metric == null || metric == GoalType.books) && totals.finishedBooks > 0)
        LibraryReadingStatus.completed.label,
      if ((metric == null || metric == GoalType.minutes || metric == GoalType.days) && seconds > 0)
        seconds < 60 ? '$seconds sec' : formatDuration(seconds ~/ 60),
      if ((metric == null || metric == GoalType.pages) && pages > 0) _pageLabel(pages),
      if (entries.any((entry) => correctedIds.contains(entry.id))) 'Corrected entries',
    ].join(' · ');

    return ExpansionTile(
      key: key,
      tilePadding: const EdgeInsets.all(Spacing.md),
      childrenPadding: const EdgeInsets.symmetric(horizontal: Spacing.md),
      shape: const Border(),
      collapsedShape: const Border(),
      leading: cover,
      title: bookTitle,
      subtitle: Padding(
        padding: const EdgeInsets.only(top: Spacing.xs),
        child: Text(summary.isEmpty ? 'Reading activity' : summary),
      ),
      children: [
        Builder(
          builder: (context) {
            final grouped = [
              ...groupReadingActivities(current, groupUnidentifiedReaderEntries: true),
              ...groupReadingActivities(
                entries.where((entry) => correctedIds.contains(entry.id)),
                groupUnidentifiedReaderEntries: true,
              ),
            ];

            return Column(
              children: [
                for (final entry in grouped)
                  ReadingActivityTile(
                    activity: entry,
                    provider: provider,
                    corrected: correctedIds.contains(entry.id),
                    showBookTitle: false,
                    metricSummary: metric == GoalType.pages ? _pageLabel(progress!.pagesFor(entry, day: day)) : null,
                    contributionLabel: _contributionLabel(entry, dayRange),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  String _pageLabel(double pages) {
    final whole = normalizePageCount(pages).floor();
    final unit = whole <= 1 ? 'page' : 'pages';
    return '${whole == 0 ? '<1' : whole} $unit';
  }

  String? _contributionLabel(ReadingActivity activity, GoalRange day) {
    final progress = widget.goalProgress;

    if (progress == null ||
        activity.kind != 'reading' ||
        (progress.goal.type != GoalType.minutes && progress.goal.type != GoalType.days)) {
      return null;
    }

    final eligible = progress.secondsForDay([activity], day);
    return eligible == activity.seconds ? null : '${goalTime(eligible)} for this goal';
  }
}
