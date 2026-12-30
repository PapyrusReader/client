import 'package:flutter/material.dart';

import '../domain/reader_history.dart';

final class ReaderHistoryControls {
  const ReaderHistoryControls({
    required this.history,
    required this.run,
    this.enabled = true,
  });

  final ReaderHistory history;
  final void Function(Future<void> Function()) run;
  final bool enabled;

  Widget back({bool inMenu = false}) => _action(
    Icons.undo,
    'Return to previous location',
    history.canReturn ? history.returnToPrevious : null,
    inMenu,
  );

  Widget forward({bool inMenu = false}) => _action(
    Icons.redo,
    'Go forward to next location',
    history.canGoForward ? history.goForward : null,
    inMenu,
  );

  Widget _action(
    IconData icon,
    String label,
    Future<void> Function()? command,
    bool inMenu,
  ) {
    final onPressed = enabled && command != null ? () => run(command) : null;

    if (inMenu) {
      return MenuItemButton(
        leadingIcon: Icon(icon),
        onPressed: onPressed,
        child: Text(label),
      );
    }

    return IconButton(tooltip: label, onPressed: onPressed, icon: Icon(icon));
  }
}

final class ReaderActionsMenu extends StatelessWidget {
  const ReaderActionsMenu({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    crossAxisUnconstrained: false,
    style: MenuStyle(
      maximumSize: WidgetStatePropertyAll(
        Size(MediaQuery.sizeOf(context).width - 16, double.infinity),
      ),
    ),
    menuChildren: children,
    builder: (context, controller, child) => IconButton(
      tooltip: 'More reader actions',
      icon: const Icon(Icons.more_vert),
      onPressed: () =>
          controller.isOpen ? controller.close() : controller.open(),
    ),
  );
}
