import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:papyrus/widgets/input/validated_text_form_field.dart';
import 'package:papyrus/themes/design_tokens.dart';

class FactorCode extends StatefulWidget {
  static const digits = 6;

  static bool rejected(String? code) => code == 'INVALID_AUTHENTICATOR_CODE' || code == 'INVALID_RECOVERY_CODE';

  final TextEditingController controller;
  final String? errorText;
  final ValueChanged<String>? onChanged;
  final bool allowRecovery;
  final bool autofocus;
  final ValueChanged<bool>? onModeChanged;
  final VoidCallback? onSubmit;

  const FactorCode({
    super.key,
    required this.controller,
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
  final _focus = FocusNode();

  @override
  void didUpdateWidget(covariant FactorCode oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (widget.errorText != null && widget.errorText != oldWidget.errorText) {
      focusInvalidField(_focus, context);
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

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
          focusNode: _focus,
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
              widget.onChanged?.call('');
              widget.onModeChanged?.call(_recovery);
              _focus.requestFocus();
            },
            child: Text(_recovery ? 'Use an authenticator code' : 'Use a recovery code'),
          ),
        ],
      ],
    );
  }
}
