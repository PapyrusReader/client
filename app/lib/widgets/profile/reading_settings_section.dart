import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/reader/dictionary/reader_dictionary.dart';
import 'package:papyrus/reader/reading_defaults.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/profile/reading_preview.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/settings/settings_section.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:provider/provider.dart';

class ReadingSettingsSection extends StatefulWidget {
  final bool isDesktop;

  const ReadingSettingsSection({super.key, this.isDesktop = false});

  @override
  State<ReadingSettingsSection> createState() => _ReadingSettingsSectionState();
}

class _ReadingSettingsSectionState extends State<ReadingSettingsSection> {
  ReadingGroup _group = ReadingGroup.books;
  ReaderPreferences? _preview;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<PreferencesProvider>();
    final theme = Theme.of(context);
    final format = _group.sampleFormat;
    final preferences = store.readerPreferences(format, theme.colorScheme);
    final capabilities = ReaderCapabilities.forFormat(format);

    // Both groups start with an outlined field whose label extends above its border.
    Widget controls(ReaderSettingsGroup group) => Padding(
      padding: const EdgeInsets.only(top: Spacing.sm),
      child: ReaderSettingsControls(
        key: ValueKey((_group, group)),
        group: group,
        preferences: preferences,
        capabilities: capabilities,
        fontFamilies: readingFonts,
        onPreview: (value) => setState(() => _preview = value),
        onChanged: (value) {
          setState(() => _preview = null);
          store.saveReaderPreferences(format, value);
        },
      ),
    );

    Widget section(
      String title,
      List<Widget> children, {
      double bottomPadding = Spacing.md,
      double mobileTopPadding = Spacing.lg,
    }) {
      if (widget.isDesktop) {
        return Padding(
          padding: const EdgeInsets.only(top: Spacing.lg),
          child: SettingsCard(title: title, bottomPadding: bottomPadding, children: children),
        );
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsSectionHeader(title: title, topPadding: mobileTopPadding),
          ...children,
        ],
      );
    }

    final preview = [
      _FormatSelector(
        group: _group,
        onChanged: (group) => setState(() {
          _group = group;
          _preview = null;
        }),
      ),
      const SizedBox(height: Spacing.sm),
      Text(_group.description, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      const SizedBox(height: Spacing.md),
      ReadingPreview(
        format: format,
        preferences: _preview ?? preferences,
        isDesktop: widget.isDesktop,
      ),
    ];

    // The last slider's touch target supplies part of the gap below Typography.
    const sliderInset = Spacing.sm + Spacing.xs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.isDesktop) SettingsCard(children: preview) else ...preview,
        if (capabilities.supportsTextCustomization)
          section('Typography', [controls(ReaderSettingsGroup.typography)], bottomPadding: Spacing.md - sliderInset),
        section(
          'Behavior',
          [controls(ReaderSettingsGroup.behavior)],
          mobileTopPadding: capabilities.supportsTextCustomization ? Spacing.lg - sliderInset : Spacing.lg,
        ),
        section('Other', const [_DictionariesRow(), _ResetStatisticsRow()]),
      ],
    );
  }
}

class _FormatSelector extends StatelessWidget {
  const _FormatSelector({required this.group, required this.onChanged});

  final ReadingGroup group;
  final ValueChanged<ReadingGroup> onChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 300 * MediaQuery.textScalerOf(context).scale(1)) {
        return DropdownButtonFormField<ReadingGroup>(
          key: ValueKey(group),
          initialValue: group,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Format', border: OutlineInputBorder()),
          items: [
            for (final option in ReadingGroup.values) DropdownMenuItem(value: option, child: Text(option.label)),
          ],
          onChanged: (value) {
            if (value != null) {
              onChanged(value);
            }
          },
        );
      }

      return SizedBox(
        width: double.infinity,
        child: SegmentedButton<ReadingGroup>(
          showSelectedIcon: false,
          segments: [
            for (final option in ReadingGroup.values) ButtonSegment(value: option, label: Text(option.label)),
          ],
          selected: {group},
          onSelectionChanged: (selection) => onChanged(selection.single),
        ),
      );
    },
  );
}

class _DictionariesRow extends StatefulWidget {
  const _DictionariesRow();

  @override
  State<_DictionariesRow> createState() => _DictionariesRowState();
}

class _DictionariesRowState extends State<_DictionariesRow> {
  @override
  void initState() {
    super.initState();
    for (final entry in ReaderDictionary.available) {
      entry.checkInstallation().ignore();
    }
  }

  @override
  Widget build(BuildContext context) => SettingsRow(
    label: 'Dictionaries',
    onTap: () => context.push('/profile/reading/dictionaries'),
  );
}

class _ResetStatisticsRow extends StatefulWidget {
  const _ResetStatisticsRow();

  @override
  State<_ResetStatisticsRow> createState() => _ResetStatisticsRowState();
}

class _ResetStatisticsRowState extends State<_ResetStatisticsRow> {
  bool _failed = false;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SettingsRow(label: 'Reset statistics', onTap: () => _confirm(context)),
      if (_failed) const InlineError('Could not reset reading statistics. Try again.'),
    ],
  );

  Future<void> _confirm(BuildContext context) async {
    final store = context.read<DataStore>();
    final messenger = ScaffoldMessenger.of(context);

    try {
      final scope = store.requireBookRepository();
      final signedIn = context.read<AuthProvider?>()?.user != null;

      final confirmed = await showDialog<bool>(
        animationStyle: AppMotion.animationStyle(context),
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Reset reading statistics?'),
          content: Text(
            'Reading time, pages, sessions, streaks, activity history, and goal progress will start over. '
            'This also clears saved details and covers for books removed from your library.'
            "${signedIn ? ' This applies across your synced devices.' : ''}",
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Reset statistics')),
          ],
        ),
      );

      if (confirmed != true || !context.mounted || !store.isBookRepositoryCurrent(scope)) {
        return;
      }

      setState(() => _failed = false);
      await store.commitTracking(statisticsResetAt: DateTime.now().toUtc());

      if (context.mounted && store.isBookRepositoryCurrent(scope)) {
        messenger.showSnackBar(const SnackBar(content: Text('Reading statistics reset.')));
      }
    } catch (_) {
      if (context.mounted) {
        setState(() => _failed = true);
      }
    }
  }
}
