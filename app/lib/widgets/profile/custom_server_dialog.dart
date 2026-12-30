import 'package:flutter/material.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/input/validated_text_form_field.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';

class CustomServerDialog extends StatefulWidget {
  final SyncSettingsProvider settings;
  final CustomSyncServer? server;

  const CustomServerDialog({super.key, required this.settings, this.server});

  @override
  State<CustomServerDialog> createState() => _CustomServerDialogState();
}

class _CustomServerDialogState extends State<CustomServerDialog> {
  bool get _upgrading => widget.server?.canConnect == false;
  late final _url = TextEditingController(
    text: _upgrading ? widget.server!.secureUri.toString() : widget.server?.url,
  );
  String? _error;
  String? _addressError;
  bool _saving = false;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
      _addressError = null;
    });

    try {
      final server = widget.server;
      if (server == null) {
        await widget.settings.addCustomServer(_url.text);
      } else {
        await widget.settings.updateCustomServer(server.id, _url.text);
      }

      if (mounted) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _saving = false;
        if (error is ServerAddressException && !_upgrading) {
          _addressError = error.message;
        } else {
          _error = error is SyncSettingsException ? error.message : 'Couldn’t save the server. Try again.';
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(Spacing.lg),
      title: Text(widget.server == null ? 'Add custom server' : 'Edit custom server'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FormError(_error),
            ValidatedTextFormField(
              controller: _url,
              autofocus: true,
              readOnly: _upgrading || _saving,
              decoration: InputDecoration(
                labelText: 'Server URL',
                helperText: _upgrading ? 'Sign in again to reconnect your library.' : null,
                helperMaxLines: 4,
              ),
              keyboardType: TextInputType.url,
              forceErrorText: _addressError,
              onChanged: (_) {
                if (_error != null || _addressError != null) {
                  setState(() {
                    _addressError = null;
                    _error = null;
                  });
                }
              },
              onFieldSubmitted: (_) => _save(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _saving ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
