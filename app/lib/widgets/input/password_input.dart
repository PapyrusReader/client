import 'package:flutter/material.dart';
import 'package:papyrus/widgets/input/validated_text_form_field.dart';

/// A reusable password input field with visibility toggle and validation.
class PasswordInput extends StatefulWidget {
  /// Label text displayed for the input field
  final String labelText;
  final String? errorText;
  final Listenable? validationDependency;
  final Iterable<String> autofillHints;

  /// Optional text controller for the input
  final TextEditingController? controller;

  /// Optional additional validation function
  final String? Function(String?)? extraValidator;

  /// Optional focus node for managing focus
  final FocusNode? focusNode;

  /// Callback when editing is complete
  final VoidCallback? onEditingComplete;

  /// Text input action for the keyboard
  final TextInputAction? textInputAction;

  /// Callback when the field is submitted
  final ValueChanged<String>? onFieldSubmitted;

  const PasswordInput({
    super.key,
    this.controller,
    this.errorText,
    this.extraValidator,
    required this.labelText,
    this.validationDependency,
    this.autofillHints = const [AutofillHints.password],
    this.focusNode,
    this.onEditingComplete,
    this.textInputAction,
    this.onFieldSubmitted,
  });

  @override
  State<PasswordInput> createState() => _PasswordInputState();
}

class _PasswordInputState extends State<PasswordInput> {
  bool _isTextHidden = true;

  void _toggleVisibility() {
    setState(() => _isTextHidden = !_isTextHidden);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return ValidatedTextFormField(
      decoration: InputDecoration(
        border: const OutlineInputBorder(),
        labelText: widget.labelText,
        suffixIcon: IconButton(
          tooltip: _isTextHidden ? 'Show password' : 'Hide password',
          onPressed: _toggleVisibility,
          icon: Icon(
            _isTextHidden ? Icons.visibility_outlined : Icons.visibility_off_outlined,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
      autofillHints: widget.autofillHints,
      obscureText: _isTextHidden,
      enableSuggestions: false,
      autocorrect: false,
      controller: widget.controller,
      forceErrorText: widget.errorText,
      focusNode: widget.focusNode,
      textInputAction: widget.textInputAction ?? TextInputAction.done,
      onEditingComplete: widget.onEditingComplete,
      onFieldSubmitted: widget.onFieldSubmitted,
      validator: _validate,
      validationDependency: widget.validationDependency,
    );
  }

  String? _validate(String? value) {
    if (value == null || value.isEmpty) {
      return 'This field is required';
    }

    if (widget.extraValidator != null) {
      return widget.extraValidator!.call(value);
    }

    return null;
  }
}
