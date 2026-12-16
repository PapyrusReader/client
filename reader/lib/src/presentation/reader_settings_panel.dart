import 'package:flutter/material.dart';

import '../domain/reader_capabilities.dart';
import '../domain/reader_preferences.dart';
import '../domain/reader_snapshot.dart';
import 'reader_panel_header.dart';
import 'reader_theme_data.dart';
import 'reader_settings_controls.dart';

final class ReaderSettingsPanel extends StatelessWidget {
  const ReaderSettingsPanel({
    super.key,
    this.showHeader = true,
    this.scrollController,
    required this.fontFamilies,
    required this.snapshot,
    required this.close,
    required this.theme,
    required this.enabled,
    required this.isBusy,
    required this.commandRevision,
    required this.onUpdatePreferences,
  });

  final bool showHeader;
  final ScrollController? scrollController;
  final List<String> fontFamilies;
  final ReaderSnapshot snapshot;
  final VoidCallback close;
  final ReaderThemeData theme;
  final bool enabled;
  final bool isBusy;
  final int commandRevision;
  final ValueChanged<ReaderPreferences> onUpdatePreferences;

  @override
  Widget build(BuildContext context) {
    final capabilities = snapshot.capabilities ?? const ReaderCapabilities();
    final preferences = snapshot.preferences;
    final content = ListView(
      controller: scrollController,
      shrinkWrap: !showHeader,
      padding: EdgeInsets.all(theme.panelPadding),
      children: [
        ReaderSettingsControls(
          preferences: preferences,
          capabilities: capabilities,
          fontFamilies: fontFamilies,
          enabled: enabled,
          isBusy: isBusy,
          commandRevision: commandRevision,
          onChanged: onUpdatePreferences,
        ),
      ],
    );

    final accessibleContent = Semantics(
      container: true,
      explicitChildNodes: true,
      child: content,
    );

    if (!showHeader) return accessibleContent;
    return Column(
      children: [
        ReaderPanelHeader(
          title: 'Reading settings',
          close: close,
          theme: theme,
        ),
        Expanded(child: accessibleContent),
      ],
    );
  }
}
