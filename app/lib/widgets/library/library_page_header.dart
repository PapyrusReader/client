import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_page_bar.dart';

/// Matches collection content and filter rows to the toolbar's page margins.
double libraryPageHorizontalPadding(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= Breakpoints.desktopSmall ? Spacing.lg : AppPageToolbar.padding.left;

/// Shared title placement for top-level Library collection pages.
class LibraryCollectionHeader extends StatelessWidget {
  const LibraryCollectionHeader({super.key, required this.title, this.onMenuPressed, this.actions = const []});

  final String title;
  final VoidCallback? onMenuPressed;
  final List<Widget> actions;

  static TextStyle? titleStyle(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall ? text.titleLarge : text.headlineSmall;
  }

  @override
  Widget build(BuildContext context) {
    final mobile = MediaQuery.sizeOf(context).width < Breakpoints.desktopSmall;
    final heading = Text(
      title,
      style: titleStyle(context),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    if (mobile) {
      final openMenu = onMenuPressed;

      if (openMenu == null) {
        return AppPageToolbar(content: heading, actions: actions);
      }

      return LibraryMobileToolbar(search: heading, onMenuPressed: openMenu, actions: actions);
    }

    return Padding(
      padding: const EdgeInsets.only(top: Spacing.lg, left: Spacing.lg, right: Spacing.lg),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        child: LibraryToolbar(
          search: Align(alignment: Alignment.centerLeft, heightFactor: 1, child: heading),
          actions: actions,
        ),
      ),
    );
  }
}

/// Page identity and contextual actions for nested Library routes.
class LibraryPageHeader extends StatelessWidget {
  const LibraryPageHeader({
    super.key,
    required this.title,
    this.leading,
    this.actions = const [],
    this.compact = false,
    this.dividerKey,
    this.section,
    this.titleStyle,
    this.titleMaxLines = 2,
  });

  final String title;
  final Widget? leading;
  final List<Widget> actions;
  final bool compact;
  final Key? dividerKey;
  final String? section;
  final TextStyle? titleStyle;
  final int titleMaxLines;

  Widget _title(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final current = section;
    final style = titleStyle ?? (compact ? text.titleLarge : text.headlineSmall?.copyWith(fontWeight: FontWeight.w600));

    if (current == null) {
      return Text(title, style: style, maxLines: titleMaxLines, overflow: TextOverflow.ellipsis);
    }

    final parent = Text(
      title,
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final label = Text(
      current,
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    if (compact && MediaQuery.textScalerOf(context).scale(1) > 1.4) {
      return Tooltip(message: '$title / $current', child: label);
    }

    return LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.4),
            child: parent,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
            child: Text('/', style: style),
          ),
          Expanded(child: label),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return AppPageToolbar(
        leading: leading,
        content: _title(context),
        actions: actions,
      );
    }

    final heading = Row(
      children: [
        if (leading != null) ...[leading!, const SizedBox(width: Spacing.sm)],
        Expanded(
          child: Semantics(
            header: true,
            child: _title(context),
          ),
        ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: ComponentSizes.appBarHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Spacing.md, vertical: Spacing.sm),
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (actions.isEmpty) {
                  return heading;
                }

                final actionGroup = Wrap(
                  spacing: Spacing.xs,
                  runSpacing: Spacing.sm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                );

                if (constraints.maxWidth < Breakpoints.tablet || MediaQuery.textScalerOf(context).scale(1) > 1.4) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      heading,
                      const SizedBox(height: Spacing.sm),
                      Align(alignment: Alignment.centerRight, child: actionGroup),
                    ],
                  );
                }

                return Row(
                  children: [
                    Expanded(child: heading),
                    const SizedBox(width: Spacing.md),
                    actionGroup,
                  ],
                );
              },
            ),
          ),
        ),
        Divider(key: dividerKey, height: 1),
      ],
    );
  }
}

/// Mobile navigation, search and actions in one row.
class LibraryMobileToolbar extends StatelessWidget {
  const LibraryMobileToolbar({
    super.key,
    required this.onMenuPressed,
    this.leading,
    this.search,
    this.actions = const [],
  });

  final VoidCallback onMenuPressed;
  final Widget? leading;
  final Widget? search;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => AppPageToolbar(
    leading:
        leading ??
        IconButton(
          icon: const Icon(Icons.menu),
          onPressed: onMenuPressed,
          tooltip: 'Library sections',
        ),
    content: search,
    actions: actions,
  );
}

/// A compact desktop toolbar; the sidebar supplies the collection's name.
class LibraryToolbar extends StatelessWidget {
  const LibraryToolbar({super.key, this.leading, this.search, this.actions = const []});

  final Widget? leading;
  final Widget? search;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    if (leading == null && actions.isEmpty) {
      return search ?? const SizedBox.shrink();
    }

    final actionGroup = Wrap(
      spacing: Spacing.sm,
      runSpacing: Spacing.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: actions,
    );

    if (leading == null && search == null) {
      return Align(alignment: Alignment.centerRight, child: actionGroup);
    }

    return LayoutBuilder(
      builder: (context, constraints) => _LibraryToolbarScope(
        compactActions: constraints.maxWidth < Breakpoints.tablet || MediaQuery.textScalerOf(context).scale(1) > 1.4,
        child: Row(
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: Spacing.sm)],
            Expanded(child: search ?? const SizedBox.shrink()),
            if (actions.isNotEmpty) ...[const SizedBox(width: Spacing.md), actionGroup],
          ],
        ),
      ),
    );
  }
}

class _LibraryToolbarScope extends InheritedWidget {
  const _LibraryToolbarScope({required this.compactActions, required super.child});

  final bool compactActions;

  @override
  bool updateShouldNotify(_LibraryToolbarScope oldWidget) => compactActions != oldWidget.compactActions;
}

/// The primary creation action shared by Library collection toolbars.
class LibraryAddButton extends StatelessWidget {
  const LibraryAddButton({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final compact = context.dependOnInheritedWidgetOfExactType<_LibraryToolbarScope>()?.compactActions ?? false;

    final style = FilledButton.styleFrom(
      minimumSize: const Size(0, TouchTargets.desktopRecommended),
      padding: EdgeInsets.symmetric(horizontal: compact ? Spacing.sm : Spacing.md, vertical: Spacing.sm),
      visualDensity: VisualDensity.standard,
    );

    if (compact) {
      return Tooltip(
        message: label,
        child: FilledButton(
          onPressed: onPressed,
          style: style,
          child: Icon(Icons.add, size: IconSizes.medium, semanticLabel: label),
        ),
      );
    }

    return FilledButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.add, size: IconSizes.medium),
      label: Text(label),
      style: style,
    );
  }
}
