import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:papyrus/themes/design_tokens.dart';

class FactorCode extends StatefulWidget {
  static const digits = 6;

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String? errorText;
  final ValueChanged<String>? onChanged;
  final bool allowRecovery;
  final bool autofocus;
  final ValueChanged<bool>? onModeChanged;
  final VoidCallback? onSubmit;

  const FactorCode({
    super.key,
    required this.controller,
    this.focusNode,
    this.errorText,
    this.onChanged,
    this.allowRecovery = true,
    this.autofocus = false,
    this.onModeChanged,
    this.onSubmit,
  });

  @override
  State<FactorCode> createState() => _FactorCodeState();
}

class _FactorCodeState extends State<FactorCode> {
  bool _recovery = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: ValueKey(_recovery),
          controller: widget.controller,
          focusNode: widget.focusNode,
          onChanged: widget.onChanged,
          inputFormatters: widget.allowRecovery ? null : [FilteringTextInputFormatter.digitsOnly],
          maxLength: widget.allowRecovery ? null : FactorCode.digits,
          autofocus: widget.autofocus,
          keyboardType: _recovery ? TextInputType.text : TextInputType.number,
          autocorrect: false,
          enableSuggestions: false,
          autofillHints: _recovery ? null : const [AutofillHints.oneTimeCode],
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            labelText: _recovery ? 'Recovery code' : '${FactorCode.digits}-digit code',
            labelStyle: widget.errorText == null
                ? null
                : theme.inputDecorationTheme.labelStyle?.copyWith(color: theme.colorScheme.error),
            errorText: widget.errorText,
            counterText: '',
          ),
          onSubmitted: (_) => widget.onSubmit?.call(),
        ),
        if (widget.allowRecovery) ...[
          const SizedBox(height: Spacing.sm),
          TextButton(
            onPressed: () {
              widget.controller.clear();
              setState(() => _recovery = !_recovery);
              widget.onModeChanged?.call(_recovery);
            },
            child: Text(_recovery ? 'Use an authenticator code' : 'Use a recovery code'),
          ),
        ],
      ],
    );
  }
}
