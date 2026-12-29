import 'package:flutter/material.dart';

/// Defers new errors until blur or submit, but clears resolved errors while editing.
class ValidatedTextFormField extends StatefulWidget {
  final InputDecoration decoration;
  final FormFieldValidator<String>? validator;
  final ValueChanged<String>? onChanged;
  final bool enabled;
  final bool autofocus;
  final bool readOnly;
  final int maxLines;
  final int? minLines;
  final int? maxLength;
  final String? forceErrorText;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final TextCapitalization textCapitalization;
  final VoidCallback? onEditingComplete;
  final ValueChanged<String>? onFieldSubmitted;
  final Iterable<String>? autofillHints;
  final bool obscureText;
  final bool autocorrect;
  final bool enableSuggestions;
  final Listenable? validationDependency;

  const ValidatedTextFormField({
    super.key,
    required this.decoration,
    this.validator,
    this.onChanged,
    this.enabled = true,
    this.autofocus = false,
    this.readOnly = false,
    this.maxLines = 1,
    this.minLines,
    this.maxLength,
    this.forceErrorText,
    this.controller,
    this.focusNode,
    this.keyboardType,
    this.textInputAction,
    this.textCapitalization = TextCapitalization.none,
    this.onEditingComplete,
    this.onFieldSubmitted,
    this.autofillHints,
    this.obscureText = false,
    this.autocorrect = true,
    this.enableSuggestions = true,
    this.validationDependency,
  });

  @override
  State<ValidatedTextFormField> createState() => _ValidatedTextFormFieldState();
}

class _ValidatedTextFormFieldState extends State<ValidatedTextFormField> {
  final _fieldKey = GlobalKey<FormFieldState<String>>();
  late TextEditingController _controller;
  late FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _controller = widget.controller ?? TextEditingController();
    _focusNode = widget.focusNode ?? FocusNode();
    _controller.addListener(_clearResolvedError);
    widget.validationDependency?.addListener(_clearResolvedError);
  }

  @override
  void didUpdateWidget(covariant ValidatedTextFormField oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.controller != widget.controller) {
      final value = _controller.value;
      _controller.removeListener(_clearResolvedError);

      if (oldWidget.controller == null) {
        final controller = _controller;
        // The descendant field still uses the old controller until its update finishes.
        WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
      }

      _controller = widget.controller ?? TextEditingController.fromValue(value);
      _controller.addListener(_clearResolvedError);
    }

    if (oldWidget.focusNode != widget.focusNode) {
      if (oldWidget.focusNode == null) {
        final focusNode = _focusNode;
        WidgetsBinding.instance.addPostFrameCallback((_) => focusNode.dispose());
      }

      _focusNode = widget.focusNode ?? FocusNode();
    }

    if (widget.forceErrorText != null && widget.forceErrorText != oldWidget.forceErrorText) {
      focusInvalidField(_focusNode, context);
    }

    if (oldWidget.validationDependency != widget.validationDependency) {
      oldWidget.validationDependency?.removeListener(_clearResolvedError);
      widget.validationDependency?.addListener(_clearResolvedError);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_clearResolvedError);
    widget.validationDependency?.removeListener(_clearResolvedError);

    if (widget.controller == null) {
      _controller.dispose();
    }

    if (widget.focusNode == null) {
      _focusNode.dispose();
    }

    super.dispose();
  }

  void _clearResolvedError() {
    if (_fieldKey.currentState?.hasError != true) {
      return;
    }

    // Wait for TextFormField to receive controller/autofill changes first.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }

      final field = _fieldKey.currentState;

      if (field != null && field.hasError && field.isValid) {
        field.validate();
      }
    });
  }

  void _handleFocusChange(bool hasFocus) {
    if (!hasFocus && _controller.text.trim().isNotEmpty) {
      _fieldKey.currentState?.validate();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onFocusChange: _handleFocusChange,
      child: TextFormField(
        key: _fieldKey,
        controller: _controller,
        focusNode: _focusNode,
        decoration: widget.decoration,
        validator: widget.validator,
        enabled: widget.enabled,
        autofocus: widget.autofocus,
        readOnly: widget.readOnly,
        onChanged: widget.onChanged,
        maxLines: widget.maxLines,
        minLines: widget.minLines,
        maxLength: widget.maxLength,
        forceErrorText: widget.forceErrorText,
        autovalidateMode: AutovalidateMode.disabled,
        keyboardType: widget.keyboardType,
        textInputAction: widget.textInputAction,
        textCapitalization: widget.textCapitalization,
        onEditingComplete: widget.onEditingComplete,
        onFieldSubmitted: widget.onFieldSubmitted,
        autofillHints: widget.autofillHints,
        obscureText: widget.obscureText,
        autocorrect: widget.autocorrect,
        enableSuggestions: widget.enableSuggestions,
      ),
    );
  }
}

bool validateAndFocusForm(FormState form) {
  final invalidFields = form.validateGranularly();

  if (invalidFields.isEmpty) {
    return true;
  }

  final firstField = invalidFields.first;
  final field = firstField.context.findAncestorStateOfType<_ValidatedTextFormFieldState>();
  focusInvalidField(field?._focusNode, firstField.context);
  return false;
}

void focusInvalidField(FocusNode? node, BuildContext context) {
  node?.requestFocus();

  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (context.mounted) {
      Scrollable.ensureVisible(context, alignment: 0.1);
    }
  });
}
