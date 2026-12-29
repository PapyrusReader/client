import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/widgets/input/validated_text_form_field.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:papyrus/acquisition/acquisition_models.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/acquisition/guarded_bottom_sheet_route.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:papyrus/widgets/shared/app_motion_control.dart';

typedef AcquisitionEndpointTestCallback =
    Future<void> Function({
      required AcquisitionEndpointKind kind,
      required Uri baseUrl,
      String? apiKey,
      String? username,
      String? password,
    });

typedef AcquisitionEndpointSaveCallback =
    Future<void> Function({
      required String name,
      required AcquisitionEndpointKind kind,
      required Uri baseUrl,
      required bool enabled,
      String? downloadRoot,
      String? apiKey,
      String? username,
      String? password,
    });

Future<bool?> showAcquisitionEndpointEditor({
  required BuildContext context,
  required List<AcquisitionEndpointKind> endpointKinds,
  required AcquisitionEndpointTestCallback onTest,
  required AcquisitionEndpointSaveCallback onSave,
  AcquisitionEndpoint? endpoint,
  AcquisitionEndpointKind? initialKind,
}) async {
  final busy = ValueNotifier(false);
  final editorKey = GlobalKey();

  final editor = AcquisitionEndpointEditor(
    key: editorKey,
    endpoint: endpoint,
    endpointKinds: endpointKinds,
    initialKind: initialKind,
    onTest: onTest,
    onSave: onSave,
    onBusyChanged: (value) => busy.value = value,
  );

  try {
    return await showGuardedModalBottomSheet<bool>(
      context: context,
      busy: busy,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.bottomSheet)),
      ),
      builder: (sheetContext) {
        final viewInsets = MediaQuery.viewInsetsOf(sheetContext);
        final availableHeight = MediaQuery.sizeOf(sheetContext).height - viewInsets.bottom;
        final maxEditorHeight = math.max(0.0, availableHeight * .92);

        return AnimatedPadding(
          key: ValueKey(AppMotion.disabled(sheetContext)),
          duration: AppMotion.duration(sheetContext, const Duration(milliseconds: 150)),
          curve: Curves.easeOut,
          padding: EdgeInsets.only(bottom: viewInsets.bottom),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxEditorHeight),
            child: KeyedSubtree(key: const Key('acquisition-endpoint-sheet'), child: editor),
          ),
        );
      },
    );
  } finally {
    busy.dispose();
  }
}

class AcquisitionEndpointEditor extends StatefulWidget {
  const AcquisitionEndpointEditor({
    required this.endpointKinds,
    required this.onTest,
    required this.onSave,
    required this.onBusyChanged,
    this.endpoint,
    this.initialKind,
    super.key,
  });

  final AcquisitionEndpoint? endpoint;
  final List<AcquisitionEndpointKind> endpointKinds;
  final AcquisitionEndpointKind? initialKind;
  final AcquisitionEndpointTestCallback onTest;
  final AcquisitionEndpointSaveCallback onSave;
  final ValueChanged<bool> onBusyChanged;

  @override
  State<AcquisitionEndpointEditor> createState() => _AcquisitionEndpointEditorState();
}

class _AcquisitionEndpointEditorState extends State<AcquisitionEndpointEditor> {
  final _formKey = GlobalKey<FormState>();
  final _urlFocus = FocusNode();
  String? _urlError;
  late final TextEditingController _nameController;
  late final TextEditingController _urlController;
  late final TextEditingController _downloadRootController;
  final _apiKeyController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  late AcquisitionEndpointKind _kind;
  late bool _enabled;
  bool _showApiKey = false;
  bool _showPassword = false;
  bool _testing = false;
  bool _saving = false;
  String? _message;
  bool _messageIsError = false;

  bool get _busy => _testing || _saving;

  bool get _usesApiKey => _kind.isIndexer || _kind.isArr;

  bool get _usesUsername {
    return _kind == AcquisitionEndpointKind.qbittorrent || _kind == AcquisitionEndpointKind.transmission;
  }

  bool get _usesPassword => _usesUsername || _kind == AcquisitionEndpointKind.deluge;

  bool get _usesDownloadRoot => _kind == AcquisitionEndpointKind.qbittorrent;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.endpoint?.name ?? '');
    _urlController = TextEditingController(text: widget.endpoint?.baseUrl.toString() ?? '');
    _downloadRootController = TextEditingController(text: widget.endpoint?.downloadRoot ?? '');
    _kind = widget.endpoint?.kind ?? widget.initialKind ?? widget.endpointKinds.first;
    _enabled = widget.endpoint?.enabled ?? true;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _urlFocus.dispose();
    _urlController.dispose();
    _downloadRootController.dispose();
    _apiKeyController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      child: AppBottomSheet(
        avoidKeyboard: false,
        headerKey: const Key('acquisition-editor-header'),
        title: widget.endpoint == null ? 'Add integration' : 'Edit integration',
        onClose: () => Navigator.pop(context, false),
        canClose: !_busy,
        scrollable: false,
        contentPadding: EdgeInsets.zero,
        footer: BottomSheetFormActions(
          saveButtonKey: const Key('acquisition-save'),
          onCancel: _busy ? null : () => Navigator.pop(context, false),
          onSave: _busy ? null : _save,
        ),
        body: SingleChildScrollView(
          key: const Key('acquisition-editor-body'),
          padding: const EdgeInsets.symmetric(horizontal: Spacing.lg, vertical: Spacing.md),
          child: Form(
            key: _formKey,
            onChanged: () {
              if (_message != null) {
                setState(() => _message = null);
              }
            },
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FormError(_messageIsError ? _message : null),
                _SectionHeading(label: 'Integration'),
                const SizedBox(height: Spacing.formFieldSpacing),
                ValidatedTextFormField(
                  key: const Key('acquisition-name'),
                  controller: _nameController,
                  enabled: !_busy,
                  decoration: const InputDecoration(labelText: 'Name'),
                  textInputAction: TextInputAction.next,
                  validator: (value) => value == null || value.trim().isEmpty ? 'Enter a name' : null,
                ),
                const SizedBox(height: Spacing.formFieldSpacing),
                DropdownButtonFormField<AcquisitionEndpointKind>(
                  key: const Key('acquisition-type'),
                  initialValue: _kind,
                  items: widget.endpointKinds
                      .map((kind) => DropdownMenuItem(value: kind, child: Text(kind.label)))
                      .toList(),
                  onChanged: widget.endpoint == null && !_busy
                      ? (kind) => setState(() {
                          _kind = kind ?? _kind;
                          _message = null;
                        })
                      : null,
                  decoration: const InputDecoration(labelText: 'Type'),
                ),
                const SizedBox(height: Spacing.lg),
                _SectionHeading(label: 'Connection'),
                const SizedBox(height: Spacing.formFieldSpacing),
                ValidatedTextFormField(
                  key: const Key('acquisition-url'),
                  controller: _urlController,
                  focusNode: _urlFocus,
                  validator: _validateUrl,
                  forceErrorText: _urlError,
                  enabled: !_busy,
                  decoration: const InputDecoration(labelText: 'Server URL'),
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.next,
                  onChanged: (_) {
                    if (_urlError != null) {
                      setState(() => _urlError = null);
                    }
                  },
                ),
                if (_usesApiKey) ...[
                  const SizedBox(height: Spacing.formFieldSpacing),
                  TextFormField(
                    key: const Key('acquisition-api-key'),
                    controller: _apiKeyController,
                    enabled: !_busy,
                    obscureText: !_showApiKey,
                    decoration: InputDecoration(
                      labelText: 'API key',
                      suffixIcon: IconButton(
                        tooltip: _showApiKey ? 'Hide API key' : 'Show API key',
                        onPressed: _busy ? null : () => setState(() => _showApiKey = !_showApiKey),
                        icon: Icon(_showApiKey ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      ),
                    ),
                  ),
                ],
                if (_usesUsername) ...[
                  const SizedBox(height: Spacing.formFieldSpacing),
                  TextFormField(
                    key: const Key('acquisition-username'),
                    controller: _usernameController,
                    enabled: !_busy,
                    decoration: const InputDecoration(labelText: 'Username'),
                    textInputAction: TextInputAction.next,
                  ),
                ],
                if (_usesPassword) ...[
                  const SizedBox(height: Spacing.formFieldSpacing),
                  TextFormField(
                    key: const Key('acquisition-password'),
                    controller: _passwordController,
                    enabled: !_busy,
                    obscureText: !_showPassword,
                    decoration: InputDecoration(
                      labelText: 'Password',
                      suffixIcon: IconButton(
                        tooltip: _showPassword ? 'Hide password' : 'Show password',
                        onPressed: _busy ? null : () => setState(() => _showPassword = !_showPassword),
                        icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      ),
                    ),
                  ),
                ],
                if (_usesDownloadRoot) ...[
                  const SizedBox(height: Spacing.formFieldSpacing),
                  ValidatedTextFormField(
                    key: const Key('acquisition-download-root'),
                    controller: _downloadRootController,
                    enabled: !_busy,
                    decoration: const InputDecoration(
                      labelText: 'Download root',
                      helperText: 'The qBittorrent path for downloads, such as /downloads.',
                    ),
                    textInputAction: TextInputAction.next,
                    validator: (value) {
                      return value == null || value.trim().isEmpty ? 'Enter the download root' : null;
                    },
                  ),
                ],
                if (widget.endpoint != null) ...[
                  const SizedBox(height: Spacing.formFieldSpacing),
                  AppMotionControl(
                    value: _enabled,
                    enabled: !_busy,
                    builder: (focusNode) => SwitchListTile(
                      hoverColor: Colors.transparent,
                      focusNode: focusNode,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Enabled'),
                      value: _enabled,
                      onChanged: _busy
                          ? null
                          : (enabled) => setState(() {
                              _enabled = enabled;
                              _message = null;
                            }),
                    ),
                  ),
                ],
                const SizedBox(height: Spacing.formFieldSpacing),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: OutlinedButton.icon(
                    key: const Key('acquisition-test-connection'),
                    onPressed: _busy ? null : _testConnection,
                    icon: _testing
                        ? const SizedBox.square(dimension: 18, child: AppCircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.cable_outlined),
                    label: const Text('Test connection'),
                  ),
                ),
                if (_message != null && !_messageIsError) ...[
                  const SizedBox(height: Spacing.sm),
                  Semantics(liveRegion: true, child: Text(_message!)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _testConnection() async {
    final error = _validateUrl(_urlController.text);

    if (error != null) {
      setState(() => _urlError = error);
      focusInvalidField(_urlFocus, _urlFocus.context!);
      return;
    }

    final baseUrl = Uri.parse(_urlController.text.trim());

    setState(() {
      _testing = true;
      _message = null;
    });

    widget.onBusyChanged(_busy);

    try {
      await widget.onTest(
        kind: _kind,
        baseUrl: baseUrl,
        apiKey: _usesApiKey ? _optional(_apiKeyController.text) : null,
        username: _usesUsername ? _optional(_usernameController.text) : null,
        password: _usesPassword ? _optional(_passwordController.text) : null,
      );

      if (!mounted) {
        return;
      }

      setState(() {
        _message = 'Connection successful.';
        _messageIsError = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _message = error is AuthApiException ? error.message : 'Could not connect to this integration.';
        _messageIsError = true;
      });
    } finally {
      if (mounted) {
        setState(() => _testing = false);
        widget.onBusyChanged(_busy);
      }
    }
  }

  Future<void> _save() async {
    if (!validateAndFocusForm(_formKey.currentState!)) {
      return;
    }

    var saved = false;

    setState(() {
      _saving = true;
      _message = null;
    });

    widget.onBusyChanged(_busy);

    try {
      await widget.onSave(
        name: _nameController.text.trim(),
        kind: _kind,
        baseUrl: Uri.parse(_urlController.text.trim()),
        enabled: _enabled,
        downloadRoot: _usesDownloadRoot ? _optional(_downloadRootController.text) : null,
        apiKey: _usesApiKey ? _optional(_apiKeyController.text) : null,
        username: _usesUsername ? _optional(_usernameController.text) : null,
        password: _usesPassword ? _optional(_passwordController.text) : null,
      );

      if (!mounted) {
        return;
      }

      Navigator.pop(context, true);
      saved = true;
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _message = error is AuthApiException ? error.message : 'Could not save this integration.';
        _messageIsError = true;
      });
    } finally {
      if (mounted && _saving && !saved) {
        setState(() => _saving = false);
        widget.onBusyChanged(_busy);
      }
    }
  }

  String? _validateUrl(String? value) {
    final uri = Uri.tryParse(value?.trim() ?? '');

    if (uri == null || !uri.hasScheme || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      return 'Enter a valid server URL';
    }

    return null;
  }

  String? _optional(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Theme.of(context).colorScheme.primary),
    );
  }
}
