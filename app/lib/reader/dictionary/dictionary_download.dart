import 'package:flutter/material.dart';
import 'package:papyrus/reader/dictionary/reader_dictionary.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';

/// The reader and Settings share the same download, even if the user leaves mid-transfer.
class DictionaryDownload extends StatefulWidget {
  const DictionaryDownload({super.key, required this.dictionary, required this.onInstalled});

  final ReaderDictionary dictionary;
  final VoidCallback onInstalled;

  @override
  State<DictionaryDownload> createState() => _DictionaryDownloadState();
}

class _DictionaryDownloadState extends State<DictionaryDownload> {
  static const _failureMessage = 'Download failed. Check your connection and free space, then retry.';

  bool _busy = false;
  bool _failed = false;

  Future<void> _download() async {
    if (_busy) {
      return;
    }

    if (_failed) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
    }

    setState(() {
      _busy = true;
      _failed = false;
    });

    try {
      await widget.dictionary.install();
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _busy = false;
        });

        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(_failureMessage)));
      }

      return;
    }

    if (mounted) {
      widget.onInstalled();
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = _failed ? 'Retry' : 'Download';
    final icon = _failed ? Icons.refresh : Icons.download_outlined;

    return DictionarySettingsRow(
      dictionary: widget.dictionary,
      trailing: IconButton(
        onPressed: _busy ? null : _download,
        icon: Icon(
          icon,
          semanticLabel: '$label ${widget.dictionary.language} dictionary',
        ),
      ),
    );
  }
}

class DictionarySettingsRow extends StatelessWidget {
  const DictionarySettingsRow({super.key, required this.dictionary, this.trailing});

  final ReaderDictionary dictionary;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => SettingsRow(
    label: dictionary.language,
    value: '${dictionary.source} (${dictionary.downloadSize})',
    // Keep wrapping identical while checking, downloading and managing a dictionary.
    trailing: SizedBox.square(
      dimension: TouchTargets.mobileRecommended,
      child: ValueListenableBuilder<double?>(
        valueListenable: dictionary.progress,
        child: trailing,
        builder: (context, progress, action) {
          if (progress == null) {
            return action ?? const SizedBox.shrink();
          }

          return _DownloadProgress(progress: progress, language: dictionary.language);
        },
      ),
    ),
  );
}

class _DownloadProgress extends StatelessWidget {
  const _DownloadProgress({required this.progress, required this.language});

  final double progress;
  final String language;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final percent = '${(progress * 100).floor()}%';
    final spinning = !AppMotion.disabled(context) && (progress == 0 || progress == 1);

    return Semantics(
      label: '${progress < 1 ? 'Downloading' : 'Installing'} $language dictionary',
      value: percent,
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.all(Spacing.xs),
          child: Stack(
            alignment: Alignment.center,
            fit: StackFit.expand,
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween(begin: progress, end: progress),
                duration: AppMotion.duration(context, AnimationDurations.quick),
                curve: Curves.easeOut,
                builder: (context, value, _) => AppCircularProgressIndicator(
                  value: spinning ? null : value,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  strokeWidth: 3,
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(Spacing.xs),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(percent, style: theme.textTheme.labelSmall?.copyWith(fontWeight: FontWeight.w600)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
