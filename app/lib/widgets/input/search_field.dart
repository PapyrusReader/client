import 'dart:async';

import 'package:flutter/material.dart';
import 'package:papyrus/themes/design_tokens.dart';

/// Keeps edits local to the field until typing pauses. Clear and submit are immediate.
class SearchField extends StatefulWidget {
  const SearchField({
    super.key,
    required this.controller,
    required this.hintText,
    this.labelText,
    this.onChanged,
    this.onClear,
    this.focusNode,
    this.autofocus = false,
    this.leading,
    this.trailing,
    this.submitTooltip,
    this.submitAtStart = false,
    this.isSearching = false,
  });

  static const debounce = Duration(milliseconds: 350);

  final TextEditingController controller;
  final String hintText;
  final String? labelText;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onClear;
  final FocusNode? focusNode;
  final bool autofocus;
  final Widget? leading;
  final Widget? trailing;
  final String? submitTooltip;
  final bool submitAtStart;
  final bool isSearching;

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  final _focus = FocusNode();
  Timer? _timer;
  String? _deferred;

  FocusNode get _focusNode => widget.focusNode ?? _focus;

  @override
  void didUpdateWidget(SearchField oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.controller != oldWidget.controller) {
      _timer?.cancel();
      _deferred = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    if (ModalRoute.isCurrentOf(context) != false && _deferred != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _deferred == widget.controller.text && ModalRoute.isCurrentOf(context) != false) {
          _submit();
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _focus.dispose();
    super.dispose();
  }

  void _changed(String value) {
    _timer?.cancel();
    _deferred = null;

    if (value.isEmpty) {
      _submit();
      return;
    }

    _timer = Timer(SearchField.debounce, () {
      if (value != widget.controller.text) {
        return;
      }

      if (ModalRoute.isCurrentOf(context) == false) {
        _deferred = value;
      } else {
        _submit();
      }
    });
  }

  void _submit() {
    _timer?.cancel();
    _deferred = null;
    final query = widget.controller.text.trim();

    if (query.isEmpty && widget.onClear != null) {
      widget.onClear!();
    } else {
      widget.onChanged?.call(query);
    }
  }

  void _clear() {
    widget.controller.clear();
    if (!_focusNode.hasFocus) {
      _focusNode.requestFocus();
    }

    _submit();
  }

  @override
  Widget build(BuildContext context) {
    final height = Theme.of(context).materialTapTargetSize == MaterialTapTargetSize.padded
        ? TouchTargets.mobileRecommended
        : TouchTargets.desktopRecommended;

    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: widget.controller,
        builder: (context, value, _) {
          final submit = widget.submitTooltip == null
              ? null
              : IconButton(
                  tooltip: widget.submitTooltip,
                  icon: Icon(
                    widget.submitAtStart ? Icons.search : Icons.arrow_forward,
                    size: 20,
                    semanticLabel: widget.submitTooltip,
                  ),
                  onPressed: widget.isSearching || value.text.trim().isEmpty ? null : _submit,
                );

          final actions = [
            if (value.text.isNotEmpty)
              IconButton(tooltip: 'Clear search', icon: const Icon(Icons.clear, size: 20), onPressed: _clear),
            ?widget.trailing,
            if (!widget.submitAtStart) ?submit,
          ];

          return TextField(
            controller: widget.controller,
            focusNode: _focusNode,
            autofocus: widget.autofocus,
            selectAllOnFocus: false,
            onChanged: _changed,
            onSubmitted: (_) => _submit(),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              labelText: widget.labelText,
              hintText: widget.hintText,
              prefixIcon: widget.submitAtStart ? submit : widget.leading ?? const Icon(Icons.search, size: 20),
              suffixIcon: actions.isEmpty ? null : Row(mainAxisSize: MainAxisSize.min, children: actions),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
              contentPadding: const EdgeInsets.symmetric(horizontal: Spacing.md, vertical: Spacing.sm),
              isDense: true,
            ),
          );
        },
      ),
    );
  }
}
