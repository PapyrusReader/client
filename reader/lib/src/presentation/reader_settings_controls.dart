import 'package:flutter/material.dart';

import '../domain/reader_capabilities.dart';
import '../domain/reader_preferences.dart';
import '../domain/reader_types.dart';

enum ReaderSettingsGroup { typography, behavior }

/// Shared by the reader panel and the host's default settings page.
final class ReaderSettingsControls extends StatelessWidget {
  const ReaderSettingsControls({
    super.key,
    required this.preferences,
    required this.capabilities,
    required this.fontFamilies,
    required this.onChanged,
    this.group,
    this.onPreview,
    this.enabled = true,
    this.isBusy = false,
    this.commandRevision = 0,
  });

  final ReaderPreferences preferences;
  final ReaderCapabilities capabilities;
  final List<String> fontFamilies;
  final ReaderSettingsGroup? group;
  final ValueChanged<ReaderPreferences> onChanged;
  final ValueChanged<ReaderPreferences>? onPreview;
  final bool enabled;
  final bool isBusy;
  final int commandRevision;

  Widget _toggle(String title, bool value, ValueChanged<bool> change) =>
      Builder(
        builder: (context) => Theme(
          data: Theme.of(context).copyWith(
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            hoverColor: Colors.transparent,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(vertical: 4),
              title: Text(title),
              value: value,
              overlayColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.pressed) ||
                    !states.contains(WidgetState.focused)) {
                  return Colors.transparent;
                }

                return null;
              }),
              onChanged: enabled ? change : null,
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final paginated = preferences.layoutMode == ReaderLayoutMode.paginated;
    final showMode =
        capabilities.supportsPagination || capabilities.supportsScrolling;
    final showAnimation = capabilities.supportsPageTurnAnimation && paginated;
    final showColumns =
        capabilities.supportsColumnMode &&
        (paginated || capabilities.supportsColumnsInScroll);
    final family = capabilities.supportsPublisherFonts
        ? preferences.fontFamily
        : preferences.baseFontFamily;
    final families = {...fontFamilies, ?family}
      ..removeAll(['system', ReaderPreferences.publisherFont]);
    final appearance = switch (preferences) {
      _ when preferences.followAppTheme => _PageAppearance.app,
      _ when preferences.brightness == Brightness.dark => _PageAppearance.night,
      _ when preferences.backgroundColor == const Color(0xfff4ecd8) =>
        _PageAppearance.sepia,
      _ when preferences.backgroundColor == const Color(0xffffffff) =>
        _PageAppearance.light,
      _ => null,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (group != ReaderSettingsGroup.behavior &&
            capabilities.supportsTextCustomization) ...[
          DropdownButtonFormField<String>(
            key: ValueKey(('reader-font', family)),
            initialValue: family ?? 'system',
            isExpanded: true,
            itemHeight: null,
            decoration: const InputDecoration(
              labelText: 'Typeface',
              border: OutlineInputBorder(),
            ),
            items: [
              if (capabilities.supportsPublisherFonts)
                const DropdownMenuItem(
                  value: ReaderPreferences.publisherFont,
                  child: Text('Default'),
                ),
              const DropdownMenuItem(value: 'system', child: Text('System')),
              for (final font in families)
                DropdownMenuItem(
                  value: font,
                  child: Text(switch (font) {
                    'serif' => 'Serif',
                    'sans-serif' => 'Sans serif',
                    'monospace' => 'Monospace',
                    _ => font,
                  }, style: TextStyle(fontFamily: font)),
                ),
            ],
            onChanged: enabled
                ? (value) => onChanged(
                    preferences.copyWith(
                      fontFamily: value == 'system' ? null : value,
                    ),
                  )
                : null,
          ),
          const SizedBox(height: 20),
          _SettingSlider(
            title: 'Font size',
            value: preferences.fontSize.clamp(8, 72),
            min: 8,
            max: 72,
            divisions: 64,
            enabled: enabled,
            isBusy: isBusy,
            commandRevision: commandRevision,
            onChanged: onChanged,
            onPreview: onPreview,
            change: (value) => preferences.copyWith(fontSize: value),
          ),
          _SettingSlider(
            title: 'Line height',
            value: preferences.lineHeight.clamp(1, 2.5),
            min: 1,
            max: 2.5,
            divisions: 30,
            formatValue: (value) =>
                value.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), ''),
            enabled: enabled,
            isBusy: isBusy,
            commandRevision: commandRevision,
            onChanged: onChanged,
            onPreview: onPreview,
            change: (value) =>
                preferences.copyWith(lineHeight: (value * 20).round() / 20),
          ),
          _SettingSlider(
            title: 'Margins',
            value: preferences.pageMargins.left.clamp(0, 64),
            min: 0,
            max: 64,
            divisions: 16,
            enabled: enabled,
            isBusy: isBusy,
            commandRevision: commandRevision,
            onChanged: onChanged,
            onPreview: onPreview,
            change: (value) =>
                preferences.copyWith(pageMargins: EdgeInsets.all(value)),
          ),
          if (group == null) const SizedBox(height: 12),
        ],
        if (group != ReaderSettingsGroup.typography) ...[
          if (showMode)
            DropdownButtonFormField<ReaderLayoutMode>(
              key: ValueKey(('reader-mode', preferences.layoutMode)),
              initialValue: preferences.layoutMode,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Reading mode',
                border: OutlineInputBorder(),
              ),
              items: [
                if (capabilities.supportsPagination)
                  const DropdownMenuItem(
                    value: ReaderLayoutMode.paginated,
                    child: Text('Paginated'),
                  ),
                if (capabilities.supportsScrolling)
                  const DropdownMenuItem(
                    value: ReaderLayoutMode.scroll,
                    child: Text('Continuous scroll'),
                  ),
              ],
              onChanged: enabled
                  ? (value) {
                      if (value != null) {
                        onChanged(preferences.copyWith(layoutMode: value));
                      }
                    }
                  : null,
            ),
          if (showColumns) ...[
            if (showMode) const SizedBox(height: 12),
            DropdownButtonFormField<ReaderColumnMode>(
              key: ValueKey(('reader-columns', preferences.columnMode)),
              initialValue: preferences.columnMode,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Columns',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(
                  value: ReaderColumnMode.automatic,
                  child: Text('Automatic'),
                ),
                DropdownMenuItem(
                  value: ReaderColumnMode.single,
                  child: Text('Single'),
                ),
                DropdownMenuItem(
                  value: ReaderColumnMode.double,
                  child: Text('Double'),
                ),
              ],
              onChanged: enabled
                  ? (value) {
                      if (value != null) {
                        onChanged(preferences.copyWith(columnMode: value));
                      }
                    }
                  : null,
            ),
          ],
          if (capabilities.supportsPageAppearance) ...[
            if (showMode || showColumns) const SizedBox(height: 12),
            DropdownButtonFormField<_PageAppearance>(
              key: ValueKey(('reader-appearance', appearance)),
              initialValue: appearance,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Page appearance',
                border: OutlineInputBorder(),
              ),
              hint: const Text('Custom'),
              items: [
                for (final preset in _PageAppearance.values)
                  DropdownMenuItem(value: preset, child: Text(preset.label)),
              ],
              onChanged: enabled
                  ? (value) {
                      if (value != null) {
                        onChanged(
                          preferences.copyWith(
                            followAppTheme: value == _PageAppearance.app,
                            backgroundColor: value.background ?? colors.surface,
                            foregroundColor:
                                value.foreground ?? colors.onSurface,
                            brightness: value.brightness ?? colors.brightness,
                          ),
                        );
                      }
                    }
                  : null,
            ),
          ],
          if (showAnimation)
            _toggle(
              'Page turn animation',
              preferences.pageTurnAnimation,
              (value) =>
                  onChanged(preferences.copyWith(pageTurnAnimation: value)),
            ),
          if (capabilities.supportsLinkHighlighting)
            _toggle(
              'Highlight links',
              preferences.highlightLinks,
              (value) => onChanged(preferences.copyWith(highlightLinks: value)),
            ),
        ],
      ],
    );
  }
}

final class _SettingSlider extends StatefulWidget {
  const _SettingSlider({
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    this.formatValue,
    required this.enabled,
    required this.isBusy,
    required this.commandRevision,
    required this.onChanged,
    required this.onPreview,
    required this.change,
  });

  final String title;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String Function(double)? formatValue;
  final bool enabled;
  final bool isBusy;
  final int commandRevision;
  final ValueChanged<ReaderPreferences> onChanged;
  final ValueChanged<ReaderPreferences>? onPreview;
  final ReaderPreferences Function(double) change;

  @override
  State<_SettingSlider> createState() => _SettingSliderState();
}

final class _SettingSliderState extends State<_SettingSlider> {
  late double _preview = widget.value;
  bool _interacting = false;

  @override
  void didUpdateWidget(_SettingSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    final commandSettled =
        oldWidget.commandRevision != widget.commandRevision && !widget.isBusy;
    if (!_interacting && (oldWidget.value != widget.value || commandSettled)) {
      _preview = widget.value;
    }
  }

  String get _previewLabel =>
      widget.formatValue?.call(_preview) ?? _preview.round().toString();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(widget.title)),
            Text(_previewLabel),
          ],
        ),
        SizedBox(
          height: kMinInteractiveDimension,
          child: Slider(
            padding: EdgeInsets.zero,
            value: _preview,
            min: widget.min,
            max: widget.max,
            divisions: widget.divisions,
            label: _previewLabel,
            onChangeStart: widget.enabled
                ? (_) => setState(() => _interacting = true)
                : null,
            onChanged: widget.enabled
                ? (value) {
                    setState(() => _preview = value);
                    widget.onPreview?.call(widget.change(value));
                  }
                : null,
            onChangeEnd: widget.enabled
                ? (value) {
                    setState(() {
                      _preview = value;
                      _interacting = false;
                    });
                    widget.onChanged(widget.change(value));
                  }
                : null,
          ),
        ),
      ],
    );
  }
}

enum _PageAppearance {
  app('Auto', null, null, null),
  light('Light', Color(0xffffffff), Color(0xff1b1b1b), Brightness.light),
  sepia('Sepia', Color(0xfff4ecd8), Color(0xff3d3527), Brightness.light),
  night('Night', Color(0xff151719), Color(0xffece7de), Brightness.dark);

  const _PageAppearance(
    this.label,
    this.background,
    this.foreground,
    this.brightness,
  );

  final String label;
  final Color? background;
  final Color? foreground;
  final Brightness? brightness;
}
