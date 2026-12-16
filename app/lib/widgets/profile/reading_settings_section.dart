import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/reader/dictionary/reader_dictionary.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/profile/profile_picker_sheet.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/settings/settings_section.dart';
import 'package:provider/provider.dart';

/// Reading preferences settings section for ProfilePage.
class ReadingSettingsSection extends StatelessWidget {
  final bool isDesktop;

  const ReadingSettingsSection({super.key, this.isDesktop = false});

  static String capitalize(String s) {
    if (s.isEmpty) {
      return s;
    }

    return s[0].toUpperCase() + s.substring(1);
  }

  @override
  Widget build(BuildContext context) {
    if (isDesktop) {
      return _buildDesktop(context);
    }

    return _buildMobile(context);
  }

  Widget _buildMobile(BuildContext context) {
    final prefs = context.watch<PreferencesProvider>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SettingsSectionHeader(title: 'Reader preferences'),
        SettingsRow(label: 'Default font', value: prefs.defaultFont, onTap: () => _showFontPicker(context)),
        SettingsRow(
          label: 'Line spacing',
          value: capitalize(prefs.lineSpacing),
          onTap: () => _showLineSpacingPicker(context),
        ),
        SettingsRow(
          label: 'Reading mode',
          value: capitalize(prefs.readingMode),
          onTap: () => _showReadingModePicker(context),
        ),
        SettingsToggleRow(
          label: 'Page turn animation',
          value: prefs.pageTurnAnimation,
          onChanged: (value) => prefs.pageTurnAnimation = value,
        ),
        const _DictionariesRow(),
        const SettingsSectionHeader(title: 'Statistics'),
        const _ResetStatisticsRow(),
      ],
    );
  }

  Widget _buildDesktop(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final prefs = context.watch<PreferencesProvider>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsCard(
          title: 'Typography',
          children: [
            _buildDropdownField(
              context,
              label: 'Default font',
              value: prefs.defaultFont,
              options: const [
                'Georgia',
                'Literata',
                'Bookerly',
                'Merriweather',
                'Noto Serif',
                'Atkinson Hyperlegible',
                'Open Dyslexic',
              ],
              onChanged: (value) => prefs.defaultFont = value,
            ),
            const SizedBox(height: Spacing.lg),
            Text('Default font size', style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant)),
            Row(
              children: [
                Expanded(
                  child: Slider(
                    value: prefs.defaultFontSize.clamp(8, 72),
                    min: 8,
                    max: 72,
                    divisions: 64,
                    onChanged: (value) => prefs.defaultFontSize = value,
                  ),
                ),
                SizedBox(width: 48, child: Text('${prefs.defaultFontSize.toInt()}px', style: textTheme.bodyMedium)),
              ],
            ),
            const SizedBox(height: Spacing.md),
            _buildSegmentedField<String>(
              context,
              label: 'Line spacing',
              value: prefs.lineSpacing,
              options: const {'compact': 'Compact', 'normal': 'Normal', 'relaxed': 'Relaxed'},
              onChanged: (value) => prefs.lineSpacing = value,
            ),
            const SizedBox(height: Spacing.md),
            _buildSegmentedField<String>(
              context,
              label: 'Margins',
              value: prefs.margins,
              options: const {'small': 'Small', 'medium': 'Medium', 'large': 'Large'},
              onChanged: (value) => prefs.margins = value,
            ),
          ],
        ),
        const SizedBox(height: Spacing.lg),
        SettingsCard(
          title: 'Behavior',
          children: [
            _buildSegmentedField<String>(
              context,
              label: 'Reading mode',
              value: prefs.readingMode,
              options: const {'paginated': 'Paginated', 'scroll': 'Continuous scroll'},
              onChanged: (value) => prefs.readingMode = value,
            ),
            const SizedBox(height: Spacing.md),
            SettingsToggleRow(
              label: 'Page turn animation',
              value: prefs.pageTurnAnimation,
              onChanged: (value) => prefs.pageTurnAnimation = value,
            ),
            const _DictionariesRow(),
          ],
        ),
        const SizedBox(height: Spacing.lg),
        const SettingsCard(title: 'Statistics', children: [_ResetStatisticsRow()]),
      ],
    );
  }

  Widget _buildDropdownField(
    BuildContext context, {
    required String label,
    required String value,
    required List<String> options,
    Map<String, String>? labels,
    required ValueChanged<String> onChanged,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant)),
        const SizedBox(height: Spacing.sm),
        DropdownMenu<String>(
          initialSelection: value,
          expandedInsets: EdgeInsets.zero,
          dropdownMenuEntries: options.map((option) {
            final displayLabel = labels?[option] ?? option;
            return DropdownMenuEntry(value: option, label: displayLabel);
          }).toList(),
          onSelected: (selected) {
            if (selected != null) {
              onChanged(selected);
            }
          },
        ),
      ],
    );
  }

  Widget _buildSegmentedField<T>(
    BuildContext context, {
    required String label,
    required T value,
    required Map<T, String> options,
    required ValueChanged<T> onChanged,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant)),
        const SizedBox(height: Spacing.sm),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<T>(
            segments: options.entries.map((entry) {
              return ButtonSegment<T>(value: entry.key, label: Text(entry.value));
            }).toList(),
            selected: {value},
            onSelectionChanged: (selected) {
              onChanged(selected.first);
            },
            showSelectedIcon: false,
          ),
        ),
      ],
    );
  }

  void _showFontPicker(BuildContext context) {
    final prefs = context.read<PreferencesProvider>();

    showProfilePickerSheet(
      context,
      title: 'Font',
      items: const [
        ('Georgia', 'Georgia'),
        ('Literata', 'Literata'),
        ('Bookerly', 'Bookerly'),
        ('Merriweather', 'Merriweather'),
        ('Noto Serif', 'Noto Serif'),
        ('Atkinson Hyperlegible', 'Atkinson Hyperlegible'),
        ('Open Dyslexic', 'Open Dyslexic'),
      ],
      selected: prefs.defaultFont,
      onSelected: (value) => prefs.defaultFont = value,
    );
  }

  void _showLineSpacingPicker(BuildContext context) {
    final prefs = context.read<PreferencesProvider>();

    showProfilePickerSheet(
      context,
      title: 'Line spacing',
      items: const [('Compact', 'compact'), ('Normal', 'normal'), ('Relaxed', 'relaxed')],
      selected: prefs.lineSpacing,
      onSelected: (value) => prefs.lineSpacing = value,
    );
  }

  void _showReadingModePicker(BuildContext context) {
    final prefs = context.read<PreferencesProvider>();

    showProfilePickerSheet(
      context,
      title: 'Reading mode',
      items: const [('Paginated', 'paginated'), ('Continuous scroll', 'scroll')],
      selected: prefs.readingMode,
      onSelected: (value) => prefs.readingMode = value,
    );
  }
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
  Widget build(BuildContext context) => Theme(
    data: Theme.of(context).copyWith(splashFactory: NoSplash.splashFactory, highlightColor: Colors.transparent),
    child: SettingsRow(
      label: 'Dictionaries',
      onTap: () => context.push('/profile/reading/dictionaries'),
    ),
  );
}

class _ResetStatisticsRow extends StatelessWidget {
  const _ResetStatisticsRow();

  @override
  Widget build(BuildContext context) => SettingsRow(
    label: 'Reset',
    onTap: () => _confirm(context),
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

      await store.commitTracking(statisticsResetAt: DateTime.now().toUtc());

      if (context.mounted && store.isBookRepositoryCurrent(scope)) {
        messenger.showSnackBar(const SnackBar(content: Text('Reading statistics reset.')));
      }
    } catch (_) {
      if (context.mounted) {
        messenger.showSnackBar(const SnackBar(content: Text('Could not reset reading statistics. Try again.')));
      }
    }
  }
}
