import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/data/repositories/tracking_repository.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/models/reading_activity.dart';
import 'package:papyrus/providers/goals_provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/goals/goal_controls.dart';
import 'package:papyrus/widgets/book_details/book_cover_image.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:papyrus/widgets/shared/app_date_picker.dart';
import 'package:papyrus/widgets/shared/searchable_book_field.dart';

class LogReadingSheet extends StatefulWidget {
  const LogReadingSheet({super.key, required this.provider, this.book, this.correcting});
  final GoalsProvider provider;
  final Book? book;
  final ReadingActivity? correcting;

  static Future<void> show(
    BuildContext context, {
    required GoalsProvider provider,
    Book? book,
    ReadingActivity? correcting,
  }) => showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: AppMotion.animationStyle(context),
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (_) => LogReadingSheet(provider: provider, book: book, correcting: correcting),
  );

  @override
  State<LogReadingSheet> createState() => _LogReadingSheetState();
}

class _LogReadingSheetState extends State<LogReadingSheet> {
  final _form = GlobalKey<FormState>();
  final _minutes = TextEditingController();
  final _pages = TextEditingController();
  final _note = TextEditingController();
  late final TrackingRepository? _repository;
  String? _bookId;
  DateTime _end = DateTime.now();
  bool _finished = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _repository = widget.provider.store.trackingRepository;
    _bookId = widget.book?.id ?? widget.correcting?.bookId;
    final original = widget.correcting;
    _minutes.text = original == null ? '' : '${original.seconds ~/ 60}';
    _pages.text = original == null ? '' : '${original.pages}';
    _note.text = original?.note ?? '';

    if (original != null) {
      _end = original.endTime.toLocal();
      _finished = original.kind == 'completion';
    }
  }

  @override
  void dispose() {
    _minutes.dispose();
    _pages.dispose();
    _note.dispose();
    super.dispose();
  }

  String? _nonNegative(String? value) {
    if (value == null || value.isEmpty) {
      return null;
    }

    final n = int.tryParse(value);
    return n == null || n < 0 || n > 100000 ? 'Enter a number from 0 to 100,000.' : null;
  }

  @override
  Widget build(BuildContext context) {
    final books = widget.provider.store.books;
    final updating = widget.correcting != null;
    final saveLabel = updating ? 'Update' : 'Save reading';

    return GoalControls(
      child: AppBottomSheet(
        title: updating ? 'Update activity' : 'Log reading',
        canClose: !_saving,
        onClose: () => Navigator.pop(context),
        body: Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (updating)
                _ReadingBookHeader(
                  book: widget.provider.store.getBook(_bookId!),
                  fallbackTitle: widget.correcting!.bookTitle,
                )
              else
                SearchableBookField(
                  key: ValueKey('log-book-$_bookId'),
                  books: books,
                  value: _bookId,
                  enabled: !_saving,
                  onChanged: (value) => setState(() => _bookId = value),
                ),
              if (books.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: Spacing.sm),
                  child: Text('Add a digital or physical book to your library before logging reading.'),
                ),
              const SizedBox(height: Spacing.lg),
              Wrap(
                spacing: Spacing.md,
                runSpacing: Spacing.sm,
                children: [
                  _dateControl(
                    label: 'Date',
                    child: OutlinedButton.icon(
                      onPressed: _saving
                          ? null
                          : () async {
                              final date = await showAppDatePicker(
                                context: context,
                                initialDate: _end,
                                firstDate: DateTime(1900),
                                lastDate: DateTime.now(),
                              );

                              if (date != null && mounted) {
                                setState(
                                  () => _end = DateTime(date.year, date.month, date.day, _end.hour, _end.minute),
                                );
                              }
                            },
                      icon: const Icon(Icons.event_outlined),
                      label: Text(DateFormat.yMMMd().format(_end)),
                    ),
                  ),
                  _dateControl(
                    label: 'Finished at',
                    child: OutlinedButton.icon(
                      onPressed: _saving
                          ? null
                          : () async {
                              final time = await showDialog<TimeOfDay>(
                                context: context,
                                animationStyle: AppMotion.animationStyle(context),
                                builder: (_) => TimePickerDialog(initialTime: TimeOfDay.fromDateTime(_end)),
                              );

                              if (time != null && mounted) {
                                setState(
                                  () => _end = DateTime(_end.year, _end.month, _end.day, time.hour, time.minute),
                                );
                              }
                            },
                      icon: const Icon(Icons.schedule),
                      label: Text(DateFormat.Hm().format(_end)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: Spacing.lg),
              LayoutBuilder(
                builder: (context, constraints) {
                  final enlarged = MediaQuery.textScalerOf(context).scale(16) > 24;

                  final width = enlarged
                      ? constraints.maxWidth
                      : ((constraints.maxWidth - Spacing.md) / 2).clamp(0, 220).toDouble();

                  return Wrap(
                    spacing: Spacing.md,
                    runSpacing: Spacing.md,
                    children: [
                      SizedBox(
                        width: width,
                        child: TextFormField(
                          controller: _minutes,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Minutes read'),
                          validator: _nonNegative,
                        ),
                      ),
                      SizedBox(
                        width: width,
                        child: TextFormField(
                          controller: _pages,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Pages read'),
                          validator: _nonNegative,
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: Spacing.md),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('I completed this book'),
                value: _finished,
                onChanged: _saving ? null : (value) => setState(() => _finished = value!),
              ),
              const SizedBox(height: Spacing.md),
              TextFormField(
                controller: _note,
                maxLength: 10000,
                maxLines: 3,
                textAlignVertical: TextAlignVertical.top,
                decoration: const InputDecoration(labelText: 'Note (optional)', alignLabelWithHint: true),
              ),

              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: Spacing.md),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
        ),
        footer: BottomSheetFormActions(
          onCancel: _saving ? null : () => Navigator.pop(context),
          onSave: _saving || books.isEmpty ? null : _save,
          saveLabel: _saving ? 'Saving…' : saveLabel,
          equalWidths: updating,
          visualDensity: updating ? Theme.of(context).visualDensity : VisualDensity.standard,
        ),
      ),
    );
  }

  Widget _dateControl({required String label, required Widget child}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(label, style: Theme.of(context).textTheme.bodySmall),
      const SizedBox(height: Spacing.sm),
      child,
    ],
  );

  Future<void> _save() async {
    if (!_form.currentState!.validate()) {
      return;
    }

    final book = widget.provider.store.getBook(_bookId!);

    if (book == null) {
      setState(() => _error = 'This book no longer exists.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      await widget.provider.logReading(
        book: book,
        end: _end.toUtc(),
        minutes: int.tryParse(_minutes.text) ?? 0,
        pages: int.tryParse(_pages.text) ?? 0,
        finished: _finished,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
        correcting: widget.correcting,
        repository: _repository,
      );

      if (mounted) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.toString();
        });
      }
    }
  }
}

/// Plain book context for entries whose book identity cannot be changed.
class _ReadingBookHeader extends StatelessWidget {
  const _ReadingBookHeader({required this.book, required this.fallbackTitle, this.removed = false, this.status});

  final Book? book;
  final String fallbackTitle;
  final bool removed;
  final Widget? status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final authors = book?.allAuthors.trim() ?? '';
    final cover = ExcludeSemantics(
      child: CoverImagePreview(
        bookId: book?.id,
        imageUrl: book?.coverUrl,
        mediaId: book?.coverMediaId,
        size: BookCoverSize.listThumbnail,
      ),
    );

    return Row(
      children: [
        if (removed)
          Tooltip(
            message: 'Removed from library',
            child: Stack(
              alignment: AlignmentDirectional.bottomEnd,
              children: [
                cover,
                DecoratedBox(
                  decoration: BoxDecoration(color: theme.colorScheme.surface, shape: BoxShape.circle),
                  child: Icon(Icons.remove_circle, size: IconSizes.medium, color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          )
        else
          cover,
        const SizedBox(width: Spacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(book?.title ?? fallbackTitle, style: theme.textTheme.titleLarge),
              const SizedBox(height: Spacing.xs),
              Text(
                authors.isEmpty ? 'Unknown author' : authors,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              if (status != null) ...[const SizedBox(height: Spacing.sm), status!],
            ],
          ),
        ),
      ],
    );
  }
}

/// Book titles and dates belong to groups; individual entries retain their audit actions.
class ReadingActivityTile extends StatelessWidget {
  const ReadingActivityTile({
    super.key,
    required this.activity,
    required this.provider,
    this.corrected = false,
    this.showBookTitle = true,
    this.contributionLabel,
    this.metricSummary,
  });

  final String? contributionLabel;
  final String? metricSummary;
  final ReadingActivity activity;
  final GoalsProvider provider;
  final bool corrected;
  final bool showBookTitle;

  @override
  Widget build(BuildContext context) {
    final summary = [
      if (activity.kind == 'completion')
        'Completed book'
      else if (activity.kind == 'reversal')
        'Correction'
      else ...[
        if (activity.seconds > 0)
          activity.seconds < 60 ? '${activity.seconds} sec' : '${activity.seconds ~/ 60} min'
        else if (activity.endTime.isAfter(activity.startTime))
          '<1 sec',
        if (activity.pages > 0) '${activity.pages} ${activity.pages == 1 ? 'page' : 'pages'}',
      ],
      if (corrected) 'Corrected',
    ].join(' · ');

    final time = DateFormat.Hm().format(activity.startTime.toLocal());
    final dailyReaderTotal =
        activity.source == 'reader' && activity.sessionId == null && activity.constituentIds.isNotEmpty;
    final entryLabel = metricSummary ?? (summary.isEmpty ? time : summary);

    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        switch (activity.kind == 'completion') {
          true => Icons.check_circle_outline,
          false when activity.source == 'reader' => Icons.auto_stories_outlined,
          false => Icons.edit_outlined,
        },
      ),
      dense: !showBookTitle,
      title: Text(
        showBookTitle ? activity.bookTitle : entryLabel,
        maxLines: showBookTitle ? 2 : null,
        overflow: showBookTitle ? TextOverflow.ellipsis : null,
      ),
      subtitle: switch (showBookTitle) {
        true => Text(
          [
            if (summary.isNotEmpty) summary,
            DateFormat.yMMMd().add_Hm().format(activity.startTime.toLocal()),
          ].join('\n'),
        ),
        false when contributionLabel == null => null,
        false => Text(contributionLabel!),
      },
      trailing: showBookTitle || dailyReaderTotal || summary.isEmpty
          ? null
          : Text(time, style: Theme.of(context).textTheme.bodySmall),
      isThreeLine: showBookTitle,
      onTap: () => showReadingActivityDetails(context, provider: provider, activity: activity, corrected: corrected),
    );
  }
}

Future<void> showReadingActivityDetails(
  BuildContext context, {
  required GoalsProvider provider,
  required ReadingActivity activity,
  required bool corrected,
  String? sessionPages,
}) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  useSafeArea: true,
  isScrollControlled: true,
  constraints: const BoxConstraints(maxWidth: 640),
  sheetAnimationStyle: AppMotion.animationStyle(context),
  builder: (sheetContext) =>
      _ActivityDetails(provider: provider, activity: activity, corrected: corrected, sessionPages: sessionPages),
);

class _ActivityDetails extends StatefulWidget {
  const _ActivityDetails({required this.provider, required this.activity, required this.corrected, this.sessionPages});
  final String? sessionPages;
  final GoalsProvider provider;
  final ReadingActivity activity;
  final bool corrected;

  @override
  State<_ActivityDetails> createState() => _ActivityDetailsState();
}

class _ActivityDetailsState extends State<_ActivityDetails> {
  late final TrackingRepository? _repository = widget.provider.store.trackingRepository;
  bool _saving = false;
  String? _error;

  @override
  Widget build(BuildContext context) {
    final activity = widget.activity;
    final store = widget.provider.store;
    final book = store.getBook(activity.bookId);
    final canDelete = !widget.corrected && activity.kind != 'reversal';
    final canCorrect = canDelete && activity.source == 'manual' && book != null;
    final compact =
        MediaQuery.sizeOf(context).width < Breakpoints.tablet || MediaQuery.textScalerOf(context).scale(16) > 20;

    return GoalControls(
      child: AppBottomSheet(
        title: 'Reading activity',
        canClose: !_saving,
        onClose: () => Navigator.pop(context),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _ReadingBookHeader(
              book: store.bookForHistory(activity.bookId),
              removed: book == null,
              fallbackTitle: activity.bookTitle,
              status: switch (activity.kind) {
                'completion' => _detailLine(context, Icons.check_circle_outline, 'Completed book'),
                'reversal' => _detailLine(context, Icons.undo, 'Entry undone'),
                _ => null,
              },
            ),
            const SizedBox(height: Spacing.lg),
            _facts(context),
            if (activity.note?.trim().isNotEmpty == true) ...[
              const SizedBox(height: Spacing.lg),
              Text('Note', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: Spacing.xs),
              Text(activity.note!),
            ],
            if (widget.corrected) ...[
              const SizedBox(height: Spacing.lg),
              _detailLine(context, Icons.history, 'This entry was corrected and no longer contributes.'),
            ],
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ),
        footer: Row(
          children: [
            Expanded(
              child: Wrap(
                spacing: Spacing.sm,
                children: [
                  if (canDelete)
                    TextButton.icon(
                      onPressed: _saving ? null : _deleteActivity,
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Delete activity'),
                    ),
                  if (canCorrect)
                    TextButton.icon(
                      onPressed: _saving ? null : () => _correct(book),
                      icon: const Icon(Icons.edit_outlined),
                      label: Text(compact ? 'Update' : 'Update activity'),
                    ),
                ],
              ),
            ),
            const SizedBox(width: Spacing.sm),
            FilledButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Done')),
          ],
        ),
      ),
    );
  }

  void _correct(Book book) {
    final parent = Navigator.of(context, rootNavigator: true).context;
    Navigator.pop(context);
    LogReadingSheet.show(parent, provider: widget.provider, book: book, correcting: widget.activity);
  }

  Widget _facts(BuildContext context) {
    final activity = widget.activity;
    final start = activity.startTime.toLocal();
    final end = activity.endTime.toLocal();
    final clock = DateFormat.Hm();
    final from = clock.format(start);
    final to = clock.format(end);
    final sameDay = DateUtils.isSameDay(start, end);
    final timestamp = DateFormat.yMMMd().add_Hm();
    final fields = [
      if (sameDay) ...[
        ('Date', DateFormat.yMMMd().format(start)),
        ('Time', from == to ? from : '$from – $to'),
      ] else ...[
        ('Started', timestamp.format(start)),
        ('Ended', timestamp.format(end)),
      ],
      if (activity.kind == 'reading') ...[
        ('Duration', _duration(activity)),
        ('Pages', widget.sessionPages ?? (activity.pages > 0 ? activity.pages.toString() : '—')),
      ],
    ];
    final theme = Theme.of(context);
    final label = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final value = theme.textTheme.titleMedium;
    final minWidth = MediaQuery.textScalerOf(context).scale(value!.fontSize!) * (sameDay ? 7 : 10);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth + Spacing.md;
        final columns = switch (width ~/ (minWidth + Spacing.md)) {
          >= 4 => fields.length,
          >= 2 => 2,
          _ => 1,
        };

        return Wrap(
          spacing: Spacing.md,
          runSpacing: Spacing.md,
          children: [
            for (final (name, text) in fields)
              SizedBox(
                width: width / columns - Spacing.md,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: label),
                    const SizedBox(height: Spacing.xs),
                    Text(text, style: value),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  String _duration(ReadingActivity activity) {
    final seconds = activity.seconds;
    if (seconds <= 0) {
      return activity.endTime.isAfter(activity.startTime) ? '<1 sec' : '—';
    }

    if (seconds < 60) {
      return '$seconds sec';
    }

    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final remainder = seconds % 60;
    return [if (hours > 0) '${hours}h', if (minutes > 0) '${minutes}m', if (remainder > 0) '${remainder}s'].join(' ');
  }

  Widget _detailLine(BuildContext context, IconData icon, String label) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: IconSizes.small, color: Theme.of(context).colorScheme.onSurfaceVariant),
      const SizedBox(width: Spacing.xs),
      Expanded(child: Text(label, style: Theme.of(context).textTheme.bodyMedium)),
    ],
  );

  Future<void> _deleteActivity() async {
    final confirmed = await showDialog<bool>(
      // Keep the Activity tab's taller GoalControls out of the confirmation dialog.
      context: Navigator.of(context, rootNavigator: true).context,
      animationStyle: AppMotion.animationStyle(context),
      builder: (context) => AlertDialog(
        title: const Text('Delete activity?'),
        content: const Text('This activity will no longer count toward your goals or statistics.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) {
      return;
    }

    setState(() => _saving = true);

    try {
      await widget.provider.reverseActivity(widget.activity, repository: _repository);

      if (mounted) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.toString();
        });
      }
    }
  }
}
