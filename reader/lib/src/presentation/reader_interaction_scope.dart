import 'package:flutter/widgets.dart';
import '../domain/reader_selection.dart';

/// Routes viewport boundary gestures through the shell's command queue.
final class ReaderInteractionScope extends InheritedWidget {
  const ReaderInteractionScope({
    required this.onTurn,
    this.confirmNavigation,
    this.guardedScroll,
    required this.onSelectionChanged,
    required this.suppressTap,
    this.onAnnotate,
    this.onDefine,
    this.onTranslate,
    this.onNote,
    this.onEditHighlight,
    this.onRemoveHighlight,
    this.highlights = const [],
    required super.child,
    super.key,
  });

  final ValueChanged<int> onTurn;
  final Future<bool> Function()? confirmNavigation;
  final ValueChanged<Future<void> Function()>? guardedScroll;
  final ValueChanged<bool> onSelectionChanged;
  final VoidCallback suppressTap;
  final ValueChanged<ReaderSelection>? onAnnotate;
  final ValueChanged<ReaderSelection>? onDefine;
  final ValueChanged<ReaderSelection>? onTranslate;
  final ValueChanged<ReaderSelection>? onNote;
  final ValueChanged<ReaderHighlight>? onEditHighlight;
  final ValueChanged<ReaderHighlight>? onRemoveHighlight;
  final List<ReaderHighlight> highlights;

  /// While waiting for permission, gestures must go through the shell
  /// before the viewport can move independently.
  ValueChanged<int>? get guardedTurn =>
      confirmNavigation == null ? null : onTurn;

  static ReaderInteractionScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReaderInteractionScope>();

  @override
  bool updateShouldNotify(ReaderInteractionScope oldWidget) =>
      onTurn != oldWidget.onTurn ||
      confirmNavigation != oldWidget.confirmNavigation ||
      guardedScroll != oldWidget.guardedScroll ||
      highlights != oldWidget.highlights ||
      onAnnotate != oldWidget.onAnnotate ||
      onDefine != oldWidget.onDefine ||
      onTranslate != oldWidget.onTranslate ||
      onNote != oldWidget.onNote ||
      onEditHighlight != oldWidget.onEditHighlight ||
      onRemoveHighlight != oldWidget.onRemoveHighlight;
}
