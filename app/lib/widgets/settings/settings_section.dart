import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';

/// A section header for settings pages.
///
/// Provides consistent styling for section titles.
class SettingsSectionHeader extends StatelessWidget {
  /// Section title text.
  final String title;
  final double topPadding;

  static const contentGap = Spacing.sm;

  /// Creates a settings section header.
  const SettingsSectionHeader({
    super.key,
    required this.title,
    this.topPadding = Spacing.lg,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Padding(
      padding: EdgeInsets.only(top: topPadding, bottom: contentGap),
      child: Semantics(
        header: true,
        child: Text(
          title,
          style: textTheme.titleLarge?.copyWith(color: colorScheme.onSurface, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

/// A card container for settings sections on desktop.
class SettingsCard extends StatelessWidget {
  /// Card title.
  final String? title;

  /// Child widgets.
  final List<Widget> children;

  final double bottomPadding;

  /// Creates a settings card widget.
  const SettingsCard({super.key, this.title, required this.children, this.bottomPadding = Spacing.md});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border.all(color: colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      padding: EdgeInsets.fromLTRB(Spacing.md, Spacing.md, Spacing.md, bottomPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null) ...[
            Text(title!, style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: SettingsSectionHeader.contentGap),
          ],
          ...children,
        ],
      ),
    );
  }
}
