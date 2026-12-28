import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/activity_repository.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/models/reading_goal.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/book/private_book_cover.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:provider/provider.dart';

class ReadingTimerHistory extends StatefulWidget {
  const ReadingTimerHistory({super.key});

  @override
  State<ReadingTimerHistory> createState() => _ReadingTimerHistoryState();
}

class _ReadingTimerHistoryState extends State<ReadingTimerHistory> {
  ActivityRepository? _history;
  Future<List<ReadingActivity>>? _recent;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final history = context.watch<DataStore>().history;
    if (_history != history) {
      _history = history;
      _recent = history?.recentSessions(8);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<DataStore>();
    final history = store.history;
    if (history == null) return _content(context, store, store.effectiveReadingActivities);
    return FutureBuilder<List<ReadingActivity>>(
      key: ObjectKey(history),
      future: _recent,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const Text('Unable to load recent sessions.');
        if (!snapshot.hasData) return const AppLinearProgressIndicator(semanticsLabel: 'Loading recent sessions');
        return _content(context, store, snapshot.data!);
      },
    );
  }

  Widget _content(BuildContext context, DataStore store, List<ReadingActivity> entries) {
    final theme = Theme.of(context);

    final sessions =
        groupReadingActivities(
            entries,
          ).where((activity) => activity.kind == 'reading' && activity.seconds > 0).toList()
          ..sort((left, right) => right.endTime.compareTo(left.endTime));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text('Recent sessions', style: theme.textTheme.titleMedium),
        ),
        const SizedBox(height: Spacing.md),
        if (sessions.isEmpty)
          Text(
            'No saved sessions yet.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        for (final session in sessions.take(8)) ...[
          if (session != sessions.first) const Divider(height: Spacing.lg),
          _session(context, store, session),
        ],
      ],
    );
  }

  Widget _session(BuildContext context, DataStore store, ReadingActivity session) {
    final theme = Theme.of(context);
    final book = store.bookForHistory(session.bookId);
    final title = book?.title ?? session.bookTitle;
    final date = DateFormat.yMMMd().add_jm().format(session.endTime.toLocal());
    final duration = session.seconds < 60 ? '${session.seconds}s' : formatDuration(session.seconds ~/ 60);

    return Row(
      key: ValueKey('recent-session-${session.id}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 36,
          height: 54,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: CoverImage(
              thumbnail: true,
              bookId: book?.id,
              imageUrl: book?.coverUrl,
              mediaId: book?.coverMediaId,
              placeholder: ColoredBox(
                color: theme.colorScheme.primaryContainer,
                child: Icon(Icons.menu_book_outlined, color: theme.colorScheme.onPrimaryContainer, size: 20),
              ),
            ),
          ),
        ),
        const SizedBox(width: Spacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Tooltip(
                message: title,
                child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
              ),
              const SizedBox(height: Spacing.xs),
              Text(date, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
        const SizedBox(width: Spacing.sm),
        Text(duration, style: theme.textTheme.labelLarge),
      ],
    );
  }
}
