import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../domain/reader_document.dart';
import '../domain/pdf_reader_tools.dart';
import 'reader_history_controls.dart';
import 'reader_pdf_controls.dart';
import 'reader_theme_data.dart';

final class ReaderCommandError extends StatelessWidget {
  const ReaderCommandError({
    super.key,
    required this.message,
    required this.theme,
    required this.onDismiss,
    this.onRetry,
  });

  final String message;
  final ReaderThemeData theme;
  final VoidCallback onDismiss;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const ValueKey('reader-command-error'),
      color: theme.errorColor,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 16),
        child: Row(
          children: [
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color:
                      ThemeData.estimateBrightnessForColor(theme.errorColor) ==
                          Brightness.dark
                      ? Colors.white
                      : Colors.black,
                ),
              ),
            ),
            if (onRetry != null)
              TextButton(onPressed: onRetry, child: const Text('Try again')),
            IconButton(
              tooltip: 'Dismiss reader error',
              onPressed: onDismiss,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

double readerToolbarHeight(
  BuildContext context,
  ReaderThemeData theme,
  bool isWide,
) {
  final textScale = MediaQuery.textScalerOf(context).scale(1);
  return math.max(
    isWide ? theme.wideToolbarHeight : theme.compactToolbarHeight,
    theme.minimumTargetSize + math.max(8, (textScale - 1) * 12),
  );
}

/// Shows loading content with Back in the default reader toolbar's leading slot.
final class ReaderOpeningView extends StatelessWidget {
  const ReaderOpeningView({
    super.key,
    required this.child,
    this.onBack,
    this.theme,
  });

  final Widget child;
  final VoidCallback? onBack;
  final ReaderThemeData? theme;

  @override
  Widget build(BuildContext context) {
    final back = onBack;
    if (back == null) return child;

    final readerTheme = theme ?? ReaderThemeData.fromTheme(Theme.of(context));
    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        fit: StackFit.expand,
        children: [
          child,
          PositionedDirectional(
            top: 0,
            start: 0,
            child: ReaderToolbarBackButton(
              onPressed: back,
              theme: readerTheme,
              height: readerToolbarHeight(
                context,
                readerTheme,
                constraints.maxWidth >= readerTheme.compactBreakpoint,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

final class ReaderToolbarBackButton extends StatelessWidget {
  const ReaderToolbarBackButton({
    required this.onPressed,
    required this.height,
    required this.theme,
    super.key,
  });

  final VoidCallback onPressed;
  final double height;
  final ReaderThemeData theme;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: AppBarTheme.of(context).leadingWidth ?? kToolbarHeight,
    height: height,
    child: Center(
      child: SizedBox.square(
        dimension: theme.minimumTargetSize,
        child: BackButton(color: theme.onChromeColor, onPressed: onPressed),
      ),
    ),
  );
}

final class ReaderToolbar extends StatelessWidget {
  const ReaderToolbar({
    super.key,
    required this.document,
    required this.onBack,
    required this.onTableOfContents,
    required this.onSettings,
    required this.tocFocusNode,
    required this.settingsFocusNode,
    required this.theme,
    required this.isWide,
    this.actions = const [],
    this.pdfTools,
    this.history,
    this.onSearch,
    this.compactPdf = false,
  });

  final ReaderDocument document;
  final VoidCallback? onBack;
  final VoidCallback onTableOfContents;
  final VoidCallback onSettings;
  final FocusNode tocFocusNode;
  final FocusNode settingsFocusNode;
  final ReaderThemeData theme;
  final bool isWide;
  final List<Widget> actions;
  final PdfReaderTools? pdfTools;
  final ReaderHistoryControls? history;
  final VoidCallback? onSearch;
  final bool compactPdf;

  @override
  Widget build(BuildContext context) {
    final height = readerToolbarHeight(context, theme, isWide);
    final back = onBack;
    final leading = back == null
        ? null
        : ReaderToolbarBackButton(
            onPressed: back,
            height: height,
            theme: theme,
          );
    if (pdfTools case final tools?) {
      return SizedBox(
        height: height,
        child: ReaderPdfControls(
          tools: tools,
          compact: compactPdf,
          leading: leading,
          onSearch: onSearch!,
          actions: [
            ...actions,
            if (compactPdf) ...[
              MenuItemButton(
                leadingIcon: const Icon(Icons.format_list_bulleted_rounded),
                onPressed: onTableOfContents,
                child: const Text('Table of contents'),
              ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.text_fields_rounded),
                onPressed: onSettings,
                child: const Text('Reading settings'),
              ),
            ] else ...[
              ReaderIconButton(
                focusNode: tocFocusNode,
                icon: Icons.format_list_bulleted_rounded,
                tooltip: 'Table of contents',
                onPressed: onTableOfContents,
                theme: theme,
              ),
              ReaderIconButton(
                focusNode: settingsFocusNode,
                icon: Icons.text_fields_rounded,
                tooltip: 'Reading settings',
                onPressed: onSettings,
                theme: theme,
              ),
            ],
          ],
        ),
      );
    }

    return SizedBox(
      height: height,
      child: AppBar(
        primary: false,
        automaticallyImplyLeading: false,
        toolbarHeight: height,
        backgroundColor: theme.chromeColor,
        foregroundColor: theme.onChromeColor,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: leading,
        actions: [
          if (history case final controls?)
            if (isWide) ...[
              controls.back(),
              controls.forward(),
            ] else
              ReaderActionsMenu(
                children: [
                  controls.back(inMenu: true),
                  controls.forward(inMenu: true),
                ],
              ),
          ...actions,
          ReaderIconButton(
            key: const ValueKey('reader-toc-button'),
            focusNode: tocFocusNode,
            icon: Icons.format_list_bulleted_rounded,
            tooltip: 'Table of contents',
            onPressed: onTableOfContents,
            theme: theme,
          ),
          ReaderIconButton(
            key: const ValueKey('reader-settings-button'),
            focusNode: settingsFocusNode,
            icon: Icons.text_fields_rounded,
            tooltip: 'Reading settings',
            onPressed: onSettings,
            theme: theme,
          ),
        ],
      ),
    );
  }
}

final class ReaderIconButton extends StatelessWidget {
  const ReaderIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    required this.theme,
    this.focusNode,
    super.key,
  });

  final IconData icon;
  final String? tooltip;
  final VoidCallback? onPressed;
  final ReaderThemeData theme;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      focusNode: focusNode,
      constraints: BoxConstraints.tightFor(
        width: theme.minimumTargetSize,
        height: theme.minimumTargetSize,
      ),
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon),
    );
  }
}

final class ReaderProgressControls extends StatelessWidget {
  const ReaderProgressControls({
    super.key,
    required this.progress,
    required this.onProgressChangeStart,
    required this.onProgressChanged,
    required this.onProgressChangeEnd,
    required this.onPrevious,
    required this.onNext,
    required this.enabled,
    required this.theme,
    this.locationLabel,
  });

  final double progress;
  final ValueChanged<double> onProgressChangeStart;
  final ValueChanged<double> onProgressChanged;
  final ValueChanged<double> onProgressChangeEnd;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final bool enabled;
  final ReaderThemeData theme;
  final String? locationLabel;

  @override
  Widget build(BuildContext context) {
    final normalized = progress.clamp(0.0, 1.0);
    final percent = (normalized * 100).round();

    final controls = Row(
      children: [
        ReaderIconButton(
          icon: Icons.chevron_left_rounded,
          tooltip: 'Previous',
          onPressed: enabled ? onPrevious : null,
          theme: theme,
        ),
        Expanded(
          child: Semantics(
            container: true,
            label: 'Reading progress',
            value: '$percent percent',
            slider: true,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: theme.progressColor,
                thumbColor: theme.handleColor,
              ),
              child: Slider(
                value: normalized,
                onChangeStart: enabled ? onProgressChangeStart : null,
                onChanged: enabled ? onProgressChanged : null,
                onChangeEnd: enabled ? onProgressChangeEnd : null,
              ),
            ),
          ),
        ),
        SizedBox(
          width: 64,
          child: Text(
            '$percent%',
            key: const ValueKey('reader-progress-label'),
            textAlign: TextAlign.center,
            maxLines: 1,
            semanticsLabel: '$percent percent read',
          ),
        ),
        ReaderIconButton(
          icon: Icons.chevron_right_rounded,
          tooltip: 'Next',
          onPressed: enabled ? onNext : null,
          theme: theme,
        ),
      ],
    );

    return ColoredBox(
      color: theme.chromeColor,
      child: IconTheme(
        data: IconThemeData(color: theme.onChromeColor),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: theme.onChromeColor),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: locationLabel == null
                ? controls
                : Stack(
                    children: [
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            locationLabel!,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(color: theme.onChromeColor),
                          ),
                          // Keep the label 11 pixels above the track while the
                          // controls retain their full-height touch targets.
                          SizedBox(height: theme.minimumTargetSize / 2 + 11),
                        ],
                      ),
                      PositionedDirectional(
                        start: 0,
                        end: 0,
                        bottom: 0,
                        child: controls,
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
