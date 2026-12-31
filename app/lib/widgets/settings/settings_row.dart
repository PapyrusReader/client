import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_motion_control.dart';

/// A row widget for displaying a setting with optional value and navigation.
///
/// Supports three variants:
/// - **Navigation**: Label + optional value + chevron
/// - **Toggle**: Label + switch
/// - **Value only**: Label + value (no interaction)
///
/// ## Example
///
/// ```dart
/// // Navigation row
/// SettingsRow(
///   label: 'Theme',
///   value: 'System default',
///   onTap: () => _showThemePicker(),
/// )
///
/// // Toggle row
/// SettingsToggleRow(
///   label: 'E-ink mode',
///   value: isEinkMode,
///   onChanged: (value) => _toggleEinkMode(value),
/// )
///
/// // Value only row
/// SettingsRow(
///   label: 'Version',
///   value: '1.0.0',
///   showChevron: false,
/// )
/// ```
class SettingsRow extends StatelessWidget {
  /// Primary label text.
  final String label;
  final TextStyle? labelStyle;

  /// Optional value text displayed below or to the right of label.
  final String? value;

  /// Optional widget displayed before the label and value content.
  final Widget? leading;

  /// Optional widget displayed after the label and value content.
  final Widget? trailing;

  /// Called when the row is tapped (for navigation rows).
  final VoidCallback? onTap;

  /// Whether to show the trailing chevron.
  final bool showChevron;
  final bool enabled;

  /// Keep the row visually stable when a background operation briefly disables it.
  final bool dimWhenDisabled;
  final EdgeInsetsGeometry padding;

  /// Creates a settings row widget.
  const SettingsRow({
    super.key,
    required this.label,
    this.labelStyle,
    this.value,
    this.leading,
    this.trailing,
    this.onTap,
    this.showChevron = true,
    this.enabled = true,
    this.dimWhenDisabled = true,
    this.padding = const EdgeInsets.all(Spacing.sm),
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final showsValueAsTrailing = value != null && !showChevron && trailing == null;

    return Semantics(
      enabled: enabled,
      child: Opacity(
        opacity: enabled || !dimWhenDisabled ? 1 : 0.38,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: enabled ? onTap : null,
            canRequestFocus: enabled,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: TouchTargets.mobileRecommended),
              child: Padding(
                padding: padding,
                child: Row(
                  children: [
                    if (leading != null) ...[leading!, const SizedBox(width: Spacing.md)],
                    Expanded(
                      child: _SettingsLabel(
                        label: label,
                        style: labelStyle,
                        description: showsValueAsTrailing ? null : value,
                      ),
                    ),
                    if (trailing != null)
                      trailing!
                    else if (showChevron && onTap != null)
                      Icon(Icons.chevron_right, color: colorScheme.onSurfaceVariant, size: IconSizes.medium)
                    else if (showsValueAsTrailing)
                      Expanded(
                        child: Text(
                          value!,
                          textAlign: TextAlign.end,
                          style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsLabel extends StatelessWidget {
  final String label;
  final TextStyle? style;
  final String? description;

  const _SettingsLabel({required this.label, this.style, this.description});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = Text(label, style: style ?? theme.textTheme.bodyLarge);

    if (description == null) return title;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        title,
        const SizedBox(height: 2),
        Text(description!, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      ],
    );
  }
}

/// A full-width action separated from the settings it affects.
class SettingsDestructiveAction extends StatelessWidget {
  const SettingsDestructiveAction({super.key, this.icon, required this.label, required this.onTap});

  final IconData? icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Column(
      children: [
        const Divider(height: Spacing.lg),
        Material(
          type: MaterialType.transparency,
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
            minLeadingWidth: IconSizes.listItem,
            minTileHeight: TouchTargets.mobileRecommended,
            leading: icon == null ? null : Icon(icon),
            iconColor: colors.error,
            textColor: colors.error,
            title: Text(label),
            enabled: onTap != null,
            onTap: onTap,
          ),
        ),
      ],
    );
  }
}

/// A toggle setting row with a switch.
class SettingsToggleRow extends StatelessWidget {
  /// Primary label text.
  final String label;

  final String? description;

  /// Current toggle value.
  final bool value;

  /// Called when the toggle value changes.
  final ValueChanged<bool>? onChanged;

  /// Creates a settings toggle row widget.
  const SettingsToggleRow({
    super.key,
    required this.label,
    required this.value,
    this.onChanged,
    this.description,
    EdgeInsetsGeometry? padding,
  }) : padding =
           padding ??
           (description == null
               ? const EdgeInsets.symmetric(horizontal: Spacing.sm, vertical: Spacing.xs)
               : const EdgeInsets.all(Spacing.sm));

  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    final enabled = onChanged != null;
    final toggle = enabled ? () => onChanged!(!value) : null;

    return MergeSemantics(
      child: Semantics(
        toggled: value,
        enabled: enabled,
        onTap: toggle,
        child: AppMotionControl(
          value: value,
          enabled: enabled,
          builder: (focusNode) => InkWell(
            hoverColor: Colors.transparent,
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            focusNode: focusNode,
            canRequestFocus: enabled,
            onTap: toggle,
            excludeFromSemantics: true,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: TouchTargets.mobileRecommended),
              child: Padding(
                padding: padding,
                child: Row(
                  children: [
                    Expanded(
                      child: _SettingsLabel(
                        label: label,
                        description: description,
                        style: enabled ? null : textTheme.bodyLarge?.copyWith(color: Theme.of(context).disabledColor),
                      ),
                    ),
                    if (description != null) const SizedBox(width: Spacing.sm),
                    ExcludeSemantics(
                      child: ExcludeFocus(
                        child: IgnorePointer(
                          child: Switch(value: value, onChanged: onChanged),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
