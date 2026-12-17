import 'package:flutter/material.dart';
import 'package:papyrus/pages/profile_page.dart';
import 'package:papyrus/reader/dictionary/dictionary_download.dart';
import 'package:papyrus/reader/dictionary/reader_dictionary.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';

class DictionariesPage extends StatefulWidget {
  const DictionariesPage({super.key, this.dictionaries});

  final List<ReaderDictionary>? dictionaries;

  @override
  State<DictionariesPage> createState() => _DictionariesPageState();
}

class _DictionariesPageState extends State<DictionariesPage> {
  List<ReaderDictionary> get _catalog => widget.dictionaries ?? ReaderDictionary.available;
  final _installed = <ReaderDictionary, bool>{};
  final _failed = <ReaderDictionary>{};
  ReaderDictionary? _busy;

  @override
  void initState() {
    super.initState();
    for (final entry in _catalog) {
      final installed = entry.lastKnownInstalled;
      if (installed != null && entry.progress.value == null) {
        _installed[entry] = installed;
      } else {
        _check(entry);
      }
    }
  }

  Future<void> _check(ReaderDictionary entry) async {
    try {
      final installed = await entry.checkInstallation();
      if (mounted) setState(() => _installed[entry] = installed);
    } catch (_) {
      if (mounted) setState(() => _failed.add(entry));
    }
  }

  @override
  void dispose() {
    for (final entry in _catalog) {
      entry.release();
    }
    super.dispose();
  }

  Future<void> _remove(ReaderDictionary entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      animationStyle: AppMotion.animationStyle(context),
      builder: (context) => AlertDialog(
        title: Text('Remove ${entry.language} dictionary?'),
        content: Text(
          'This frees ${entry.downloadSize} on this device. You can download it again at any time.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _busy = entry);
    try {
      await entry.remove();
      if (mounted) setState(() => _installed[entry] = false);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Could not remove the dictionary. Try again.')));
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _license(ReaderDictionary entry) => showDialog<void>(
    context: context,
    animationStyle: AppMotion.animationStyle(context),
    builder: (context) => AlertDialog(
      title: Text('${entry.source} license'),
      scrollable: true,
      content: Text(entry.license),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    ),
  );

  Widget _row(ReaderDictionary entry) {
    final installed = _installed[entry];
    if (installed == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DictionarySettingsRow(
            dictionary: entry,
            trailing: _failed.contains(entry)
                ? IconButton(
                    tooltip: 'Retry checking ${entry.language} dictionary',
                    onPressed: () {
                      setState(() => _failed.remove(entry));
                      _check(entry);
                    },
                    icon: const Icon(Icons.refresh),
                  )
                : null,
          ),
          if (_failed.contains(entry))
            const Padding(
              padding: EdgeInsets.all(Spacing.sm),
              child: Text('Could not check downloads. Retry'),
            ),
        ],
      );
    }
    if (!installed) {
      return DictionaryDownload(
        key: ObjectKey(entry),
        dictionary: entry,
        onInstalled: () {
          entry.release();
          setState(() => _installed[entry] = true);
        },
      );
    }
    return DictionarySettingsRow(
      dictionary: entry,
      trailing: PopupMenuButton<String>(
        enabled: _busy != entry,
        tooltip: '',
        icon: Icon(Icons.more_vert, semanticLabel: '${entry.language} dictionary options'),
        popUpAnimationStyle: AppMotion.animationStyle(context),
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'license', child: Text('View license')),
          PopupMenuItem(value: 'remove', child: Text('Remove')),
        ],
        onSelected: (action) => action == 'license' ? _license(entry) : _remove(entry),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ProfilePage(
      section: ProfileSection.reading,
      detail: (
        title: 'Dictionaries',
        cardTitle: 'Downloads',
        rows: [for (final entry in _catalog) _row(entry)],
      ),
    );
  }
}
