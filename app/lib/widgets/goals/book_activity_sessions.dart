import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/goals/goal_calendar.dart';
import 'package:papyrus/goals/goal_progress.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/providers/goals_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/goals/log_reading_sheet.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// Sessions for one book in the Statistics activity timeline.
class BookActivitySessions extends StatefulWidget {
  const BookActivitySessions({
    super.key,
    required this.title,
    required this.cover,
    required this.authors,
    required this.entries,
    required this.correctedIds,
    required this.provider,
    required this.totals,
    this.deferred,
  });

  final Widget title;
  final Widget cover;
  final String authors;
  final List<ReadingActivity> entries;
  final Set<String> correctedIds;
  final GoalsProvider provider;
  final GoalProgress totals;

  final ({
    ActivityHeader header,
    ActivityQuery query,
    Future<({List<ReadingActivity> entries, GoalProgress totals})> Function() load,
  })?
  deferred;

  @override
  State<BookActivitySessions> createState() => _BookActivitySessionsState();
}

class _BookActivitySessionsState extends State<BookActivitySessions> {
  GoalProgress? _loaded;
  GoalProgress get totals => _loaded ?? widget.totals;
  List<ReadingActivity>? _sessions;
  bool _loading = false;
  bool _failed = false;
  int _revision = 0;

  @override
  void didUpdateWidget(BookActivitySessions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.deferred?.query != oldWidget.deferred?.query ||
        widget.deferred?.header != oldWidget.deferred?.header ||
        widget.entries != oldWidget.entries) {
      _revision++;
      _loaded = null;
      _sessions = null;
      _loading = false;
      _failed = false;
    }
  }

  Future<void> _load({bool open = false}) async {
    if (_loading) return;
    if (_sessions == null) {
      final revision = ++_revision;
      setState(() {
        _loading = true;
        _failed = false;
      });
      try {
        final result = await widget.deferred!.load();
        if (!mounted || revision != _revision) return;
        final sessions = dailyBookSessions(result.entries);
        if (sessions.isEmpty) throw StateError('Activity changed');
        setState(() {
          _loaded = result.totals;
          _sessions = sessions;
          _loading = false;
        });
      } catch (_) {
        if (mounted && revision == _revision) {
          setState(() {
            _loading = false;
            _failed = true;
          });
        }
        return;
      }
    }
    if (open && mounted) _details(context, _sessions!.first);
  }

  static const _padding = EdgeInsets.symmetric(horizontal: Spacing.md, vertical: Spacing.xs);

  @override
  Widget build(BuildContext context) {
    final deferred = widget.deferred;
    final entries = widget.entries;
    if (deferred == null) _sessions ??= dailyBookSessions(entries);
    final clock = DateFormat.Hm();
    final first =
        deferred?.header.first ??
        entries.map((entry) => entry.startTime).reduce((left, right) => left.isBefore(right) ? left : right);
    final last = deferred?.header.last ?? _sessions!.first.endTime;
    final header = _header(context, _time(first, last, clock));
    if (!(deferred?.header.multiple ?? _sessions!.length > 1)) {
      return ListTile(
        contentPadding: _padding,
        leading: widget.cover,
        title: header,
        // Align times with the rows that have an expansion arrow.
        trailing: SizedBox.square(
          dimension: IconSizes.medium,
          child: _loading
              ? const AppCircularProgressIndicator()
              : _failed
              ? const Icon(Icons.refresh)
              : null,
        ),
        onTap: () => _load(open: true),
      );
    }

    return ExpansionTile(
      tilePadding: _padding,
      shape: const Border(),
      collapsedShape: const Border(),
      leading: widget.cover,
      title: header,
      children: [
        Builder(
          builder: (context) {
            if (_sessions != null) return _sessionTable(context, _sessions!, clock);
            if (_failed) return TextButton(onPressed: _load, child: const Text('Try again'));
            if (!_loading) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && widget.deferred != null && _sessions == null) _load();
              });
            }
            return const AppLinearProgressIndicator(semanticsLabel: 'Loading sessions');
          },
        ),
      ],
    );
  }

  // Defer formatting and credit calculations until the book is expanded.
  Widget _sessionTable(BuildContext context, List<ReadingActivity> sessions, DateFormat clock) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _columns(context, 'Time', 'Duration', 'Pages', header: true),
        for (final session in sessions) ...[
          const Divider(height: 1, indent: Spacing.md, endIndent: Spacing.md),
          InkWell(
            onTap: () => _details(context, session),
            child: _columns(
              context,
              _time(session.startTime, session.endTime, clock),
              _duration(session),
              _pages(session),
              source: session.kind == 'completion' ? 'Completed' : _source(session),
            ),
          ),
        ],
      ],
    );
  }

  Widget _header(BuildContext context, String time) {
    final theme = Theme.of(context);
    final secondary = theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final fontSize = MediaQuery.textScalerOf(context).scale(secondary.fontSize!);
    final range = Text(time, style: secondary, textAlign: TextAlign.end);
    final book = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        widget.title,
        const SizedBox(height: Spacing.xs),
        Text(
          widget.authors.isEmpty ? 'Unknown author' : widget.authors,
          style: secondary,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 14 * fontSize) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              book,
              const SizedBox(height: Spacing.xs),
              range,
            ],
          );
        }

        return Row(
          children: [
            Expanded(child: book),
            const SizedBox(width: Spacing.sm),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.45),
              child: range,
            ),
          ],
        );
      },
    );
  }

  void _details(BuildContext context, ReadingActivity session) => showReadingActivityDetails(
    context,
    provider: widget.provider,
    activity: session,
    corrected: widget.deferred?.query.kind == 'corrected' || widget.correctedIds.contains(session.id),
    sessionPages: _pages(session),
  );

  String? _source(ReadingActivity session) => switch (session) {
    ReadingActivity(kind: 'reading', deviceType: 'physical_timer') => 'Timer',
    ReadingActivity(kind: 'reading', source: 'manual') => 'Manual',
    _ => null,
  };

  String _time(DateTime first, DateTime last, DateFormat clock) {
    final range = totals.range;
    final start = first.isBefore(range.start) ? range.start : first;
    final end = last.isAfter(range.end) ? range.end : last;
    final timezone = totals.goal.timezone;
    final from = clock.format(GoalCalendar.local(start, timezone));
    final to = clock.format(GoalCalendar.local(end, timezone));

    return from == to ? from : '$from – $to';
  }

  String _duration(ReadingActivity session) {
    final seconds = totals.eligibleSecondsFor(session);

    if (seconds == 0) {
      return session.endTime.isAfter(session.startTime) ? '<1s' : '—';
    }

    final hours = seconds ~/ Duration.secondsPerHour;
    final minutes = seconds ~/ Duration.secondsPerMinute % Duration.minutesPerHour;
    final remainder = seconds % Duration.secondsPerMinute;

    return [if (hours > 0) '${hours}h', if (minutes > 0) '${minutes}m', if (remainder > 0) '${remainder}s'].join(' ');
  }

  String _pages(ReadingActivity session) {
    final pages = normalizePageCount(totals.pagesFor(session));

    if (pages <= 0) {
      return '—';
    }

    return pages < 1 ? '<1' : pages.floor().toString();
  }

  Widget _columns(
    BuildContext context,
    String time,
    String duration,
    String pages, {
    bool header = false,
    String? source,
  }) {
    final theme = Theme.of(context);
    final secondary = theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);

    return DefaultTextStyle.merge(
      style: header ? secondary : theme.textTheme.bodyMedium,
      child: Container(
        constraints: BoxConstraints(minHeight: header ? 36 : 48),
        padding: _padding,
        child: Row(
          children: [
            Expanded(
              flex: 5,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(time),
                  if (source != null) Text(source, style: secondary),
                ],
              ),
            ),
            const SizedBox(width: Spacing.sm),
            Expanded(flex: 5, child: Text(duration, textAlign: TextAlign.end)),
            const SizedBox(width: Spacing.sm),
            Expanded(flex: 4, child: Text(pages, textAlign: TextAlign.end)),
          ],
        ),
      ),
    );
  }
}
