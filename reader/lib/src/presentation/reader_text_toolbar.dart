import 'package:flutter/material.dart';

import '../domain/reader_selection.dart';
import 'reader_interaction_scope.dart';

/// Positions actions against the actual glyphs rather than a secondary-click anchor.
final class ReaderTextToolbar extends StatelessWidget {
  const ReaderTextToolbar({
    required this.bounds,
    required this.items,
    this.overflowItems = const [],
    super.key,
  });

  factory ReaderTextToolbar.selection({
    required Rect bounds,
    required ReaderInteractionScope? interactions,
    required void Function(ValueChanged<ReaderSelection>) invoke,
    required List<ContextMenuButtonItem> standardActions,
  }) {
    final primary = <ContextMenuButtonItem>[];
    final more = <ContextMenuButtonItem>[];
    for (final (label, action) in [
      ('Annotate', interactions?.onAnnotate),
      ('Define', interactions?.onDefine),
      ('Translate', interactions?.onTranslate),
    ]) {
      if (action != null) {
        primary.add(
          ContextMenuButtonItem(label: label, onPressed: () => invoke(action)),
        );
      }
    }
    final note = interactions?.onNote;
    if (note != null) {
      more.add(
        ContextMenuButtonItem(label: 'Add note', onPressed: () => invoke(note)),
      );
    }

    // Android also offers a custom action for every installed text processor.
    // Keep the system callbacks for these standard actions only.
    for (final type in [
      ContextMenuButtonType.copy,
      ContextMenuButtonType.share,
      ContextMenuButtonType.selectAll,
    ]) {
      final item = standardActions
          .where((item) => item.type == type)
          .firstOrNull;
      if (item != null && item.onPressed != null) more.add(item);
    }
    final separate =
        interactions?.onDefine != null || interactions?.onTranslate != null;
    return ReaderTextToolbar(
      bounds: bounds,
      items: separate ? primary : [...primary, ...more],
      overflowItems: separate ? more : const [],
    );
  }

  final Rect bounds;
  final List<ContextMenuButtonItem> items;

  final List<ContextMenuButtonItem> overflowItems;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    if (overflowItems.isEmpty) {
      return TextSelectionToolbar(
        anchorAbove: bounds.topCenter,
        anchorBelow: bounds.bottomCenter,
        children: _buttons(context, items),
      );
    }

    final padding = MediaQuery.paddingOf(context) + const EdgeInsets.all(8);
    final origin = Offset(padding.left, padding.top);
    return Padding(
      padding: padding,
      child: CustomSingleChildLayout(
        delegate: _ToolbarLayout(
          anchorAbove: bounds.topCenter - origin - const Offset(0, 8),
          anchorBelow:
              bounds.bottomCenter -
              origin +
              const Offset(
                0,
                TextSelectionToolbar.kToolbarContentDistanceBelow,
              ),
        ),
        child: _SelectionActions(toolbar: this),
      ),
    );
  }

  List<Widget> _buttons(
    BuildContext context,
    List<ContextMenuButtonItem> actions,
  ) => [
    for (var index = 0; index < actions.length; index++)
      TextSelectionToolbarTextButton(
        padding: TextSelectionToolbarTextButton.getPadding(
          index,
          actions.length,
        ),
        onPressed: actions[index].onPressed,
        child: Text(
          AdaptiveTextSelectionToolbar.getButtonLabel(context, actions[index]),
        ),
      ),
  ];
}

// A selection can fill the viewport, leaving no space above or below it.
class _ToolbarLayout extends TextSelectionToolbarLayoutDelegate {
  _ToolbarLayout({required super.anchorAbove, required super.anchorBelow});

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final position = super.getPositionForChild(size, childSize);
    return Offset(
      position.dx,
      position.dy.clamp(0.0, size.height - childSize.height).toDouble(),
    );
  }
}

// Swap actions in place so the overflow stays in the selection's tap region.
class _SelectionActions extends StatefulWidget {
  const _SelectionActions({required this.toolbar});
  final ReaderTextToolbar toolbar;

  @override
  State<_SelectionActions> createState() => _SelectionActionsState();
}

class _SelectionActionsState extends State<_SelectionActions> {
  bool _more = false;

  @override
  Widget build(BuildContext context) {
    final labels = MaterialLocalizations.of(context);
    final toolbar = widget.toolbar;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      elevation: 3,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (_more)
            IconButton(
              tooltip: labels.backButtonTooltip,
              icon: const Icon(Icons.arrow_back),
              onPressed: () => setState(() => _more = false),
            ),
          ...toolbar._buttons(
            context,
            _more ? toolbar.overflowItems : toolbar.items,
          ),
          if (!_more)
            IconButton(
              tooltip: labels.moreButtonTooltip,
              icon: const Icon(Icons.more_vert),
              onPressed: () => setState(() => _more = true),
            ),
        ],
      ),
    );
  }
}
