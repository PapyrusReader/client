import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:papyrus/reader/dictionary/dictionary_download.dart';
import 'package:papyrus/reader/dictionary/reader_dictionary.dart';
import 'package:papyrus/reader/dictionary/offline_dictionary.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

const _translation = MethodChannel('papyrus/translation');

Future<void> translateSelection(BuildContext context, String text) async {
  try {
    if (await _translation.invokeMethod<bool>('translate', text.trim()) == true) {
      return;
    }
  } on PlatformException {
    // The device could not launch the selected translator.
  } on MissingPluginException {
    // The host does not provide a translation handler.
  }

  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Install a compatible translation app to translate selected text.')),
    );
  }
}

final _word = RegExp(r"[\p{L}\p{M}]+(?:['’-][\p{L}\p{M}]+)*", unicode: true);

Future<void> defineSelection(
  BuildContext context,
  String text, {
  List<ReaderDictionary>? dictionaries,
  ReaderDictionary? initialDictionary,
  ValueChanged<ReaderDictionary>? onSelected,
}) async {
  final words = _word.allMatches(text).take(2).toList();

  if (words.length != 1 || words.first[0]!.length > 100) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select a single word to define.')));
    return;
  }

  await showModalBottomSheet<void>(
    context: context,
    sheetAnimationStyle: AppMotion.animationStyle(context),
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _DefinitionSheet(
      word: words.single[0]!.replaceAll('’', "'"),
      dictionaries: dictionaries ?? ReaderDictionary.available,
      initialDictionary: initialDictionary,
      onSelected: onSelected,
    ),
  );
}

const _dictionaryLoading = Row(
  mainAxisAlignment: MainAxisAlignment.center,
  children: [
    SizedBox.square(dimension: IconSizes.medium, child: AppCircularProgressIndicator(strokeWidth: 3)),
    SizedBox(width: Spacing.md),
    Flexible(child: Text('Loading dictionary...')),
  ],
);

class _DefinitionSheet extends StatefulWidget {
  const _DefinitionSheet({required this.word, required this.dictionaries, this.initialDictionary, this.onSelected});

  final String word;
  final List<ReaderDictionary> dictionaries;
  final ReaderDictionary? initialDictionary;
  final ValueChanged<ReaderDictionary>? onSelected;

  @override
  State<_DefinitionSheet> createState() => _DefinitionSheetState();
}

class _DefinitionSheetState extends State<_DefinitionSheet> {
  final _missing = <ReaderDictionary>{};
  final _results = <ReaderDictionary, List<Meaning>>{};
  final _loading = <ReaderDictionary>{};
  final _failed = <ReaderDictionary>{};
  ReaderDictionary? _selected;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final catalog = widget.dictionaries;

    if (catalog.isEmpty) {
      return;
    }

    final initial = widget.initialDictionary;
    final entry = catalog.contains(initial) ? initial : await ReaderDictionary.firstInstalled(catalog);

    if (mounted) {
      _select(entry ?? catalog.firstWhere((item) => item.progress.value != null, orElse: () => catalog.first));
    }
  }

  void _select(ReaderDictionary entry) {
    if (_selected != entry) {
      _selected?.release();
      widget.onSelected?.call(entry);
      setState(() => _selected = entry);
    }

    _lookup(entry);
  }

  Future<void> _lookup(ReaderDictionary entry) async {
    // Cache only the senses for this word. A late result belongs to its
    // own tab and cannot replace the dictionary the reader switched to.
    if (_results.containsKey(entry) || !_loading.add(entry)) {
      return;
    }

    setState(() => _failed.remove(entry));

    try {
      final installed = await entry.checkInstallation();

      if (!mounted || _selected != entry) {
        return;
      }

      if (!installed) {
        setState(() => _missing.add(entry));
        return;
      }

      setState(() => _missing.remove(entry));
      final meanings = await entry.lookup(widget.word);

      if (mounted) {
        setState(() => _results[entry] = meanings);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _failed.add(entry));
      }
    } finally {
      _loading.remove(entry);
    }
  }

  Widget _definition(ReaderDictionary entry, ScrollController? controller) {
    final meanings = _results[entry];

    if (meanings != null) {
      return _Meanings(key: ObjectKey(entry), dictionary: entry, meanings: meanings, controller: controller);
    }

    return SingleChildScrollView(
      controller: controller,
      child: _failed.contains(entry)
          ? Column(
              children: [
                Text('Could not open the ${entry.language} dictionary.'),
                TextButton(onPressed: () => _lookup(entry), child: const Text('Retry')),
              ],
            )
          : _dictionaryLoading,
    );
  }

  Widget _dictionaryTabs(BuildContext context, ReaderDictionary selected) {
    final tabs = widget.dictionaries;

    return DefaultTabController(
      length: tabs.length,
      initialIndex: tabs.indexOf(selected),
      animationDuration: AppMotion.duration(context, kTabScrollDuration),
      child: TabBar(
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        dividerHeight: 0,
        labelPadding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
        onTap: (index) => _select(tabs[index]),
        tabs: [
          for (final entry in tabs)
            Tab(
              text: tabs.any((other) => other != entry && other.language == entry.language)
                  ? entry.source
                  : entry.language,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selected = _selected;
    final download =
        selected != null &&
        !_failed.contains(selected) &&
        (_missing.contains(selected) || selected.progress.value != null);

    return AppBottomSheet(
      // Settings rows already inset their labels by Spacing.sm.
      contentPadding: EdgeInsets.symmetric(
        horizontal: download ? Spacing.lg - Spacing.sm : Spacing.lg,
        vertical: Spacing.lg,
      ),
      header: Row(
        children: [
          Expanded(
            child: Text(widget.word, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600)),
          ),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close, semanticLabel: 'Close'),
          ),
        ],
      ),
      body: switch (selected) {
        null when widget.dictionaries.isEmpty => const Text('No dictionaries are available.'),
        null => _dictionaryLoading,
        _ when download => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
              child: Text('No ${selected.language} dictionary is installed.', style: theme.textTheme.bodyLarge),
            ),
            const SizedBox(height: Spacing.sm),
            DictionaryDownload(
              key: ObjectKey(selected),
              dictionary: selected,
              onInstalled: () => _lookup(selected),
            ),
          ],
        ),
        _ => null,
      },
      scrollBodyBuilder: selected == null || download ? null : (_, controller) => _definition(selected, controller),
      footer: selected == null ? null : _dictionaryTabs(context, selected),
    );
  }
}

class _Meanings extends StatelessWidget {
  const _Meanings({super.key, required this.dictionary, required this.meanings, required this.controller});

  final ReaderDictionary dictionary;
  final List<Meaning> meanings;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final secondary = theme.colorScheme.onSurfaceVariant;
    final groups = <String, List<Meaning>>{};

    for (final meaning in meanings) {
      (groups[meaning.part] ??= []).add(meaning);
    }

    return ListView(
      controller: controller,
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      children: [
        if (meanings.isEmpty) Text('No ${dictionary.language} definition found for this word.'),

        for (final group in groups.entries) ...[
          if (group.key.isNotEmpty)
            Text(group.key, style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.primary)),

          for (final (index, meaning) in group.value.indexed)
            Padding(
              padding: const EdgeInsets.only(top: Spacing.sm, bottom: Spacing.sm),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (group.value.length > 1)
                    SizedBox(
                      width: MediaQuery.textScalerOf(context).scale(32),
                      child: Text('${index + 1}.', style: theme.textTheme.bodyLarge?.copyWith(color: secondary)),
                    ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(meaning.definition, style: theme.textTheme.bodyLarge),

                        if (meaning.example case final example?) ...[
                          const SizedBox(height: Spacing.xs),
                          Text(
                            example,
                            style: theme.textTheme.bodyMedium?.copyWith(fontStyle: FontStyle.italic, color: secondary),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: Spacing.md),
        ],
      ],
    );
  }
}
