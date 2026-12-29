import 'package:flutter/material.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/platform/web_redirect.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/auth/factor_code.dart';
import 'package:papyrus/widgets/input/password_input.dart';
import 'package:papyrus/widgets/profile/authenticator_setup.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/profile/security_progress.dart';

class TwoFactorSettings extends StatefulWidget {
  final AccountSecurity security;
  final SecurityStatus status;
  final Uri uri;
  final VoidCallback onChanged;

  const TwoFactorSettings({
    super.key,
    required this.security,
    required this.status,
    required this.uri,
    required this.onChanged,
  });

  @override
  State<TwoFactorSettings> createState() => _TwoFactorSettingsState();
}

class _TwoFactorSettingsState extends State<TwoFactorSettings> {
  bool _connecting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final query = widget.uri.queryParameters;

    if (query.containsKey('code') || query.containsKey('error')) {
      clearBrowserQuery();
      if (!widget.status.twoFactor && !widget.status.hasPassword) _start(callback: widget.uri);
    }
  }

  Future<void> _start({Uri? callback}) async {
    if (widget.status.hasPassword) {
      await _open(_Step.password);
      return;
    }

    setState(() {
      _connecting = true;
      _error = null;
    });

    AuthenticatorSetup? setup;
    try {
      setup = await widget.security.googleSetup(callback);
    } catch (error) {
      if (mounted) setState(() => _error = securityError(error));
    } finally {
      if (mounted) setState(() => _connecting = false);
    }

    if (mounted && setup != null && ModalRoute.isCurrentOf(context) == true) {
      await _open(_Step.pair, setup: setup);
    }
  }

  Future<void> _open(_Step step, {AuthenticatorSetup? setup}) async {
    final message = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      animationStyle: AppMotion.animationStyle(context),
      builder: (_) => _FactorDialog(security: widget.security, status: widget.status, step: step, setup: setup),
    );

    if (!mounted) return;

    if (message != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        snackBarAnimationStyle: AppMotion.animationStyle(context),
        SnackBar(content: Text(message)),
      );
    }

    // A cancelled replacement may already have consumed a recovery code.
    if (message != null || widget.status.twoFactor) widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = widget.status.recoveryCodesLeft;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!widget.status.twoFactor) ...[
          SettingsRow(
            label: 'Authenticator app',
            value: 'Generate verification codes for signing in.',
            showChevron: false,
            trailing: Padding(
              padding: const EdgeInsets.only(left: Spacing.md),
              child: FilledButton(
                style:
                    FilledButton.styleFrom(
                      splashFactory: NoSplash.splashFactory,
                      disabledBackgroundColor: theme.colorScheme.primary,
                      disabledForegroundColor: theme.colorScheme.onPrimary,
                    ).copyWith(
                      elevation: const WidgetStatePropertyAll(0),
                      overlayColor: WidgetStateProperty.resolveWith(
                        (states) => states.contains(WidgetState.focused) ? null : Colors.transparent,
                      ),
                    ),
                onPressed: _connecting ? null : _start,
                child: _connecting
                    ? SecurityProgress(label: 'Set up', color: theme.colorScheme.onPrimary)
                    : const Text('Set up'),
              ),
            ),
          ),
          if (_error != null) Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
        ] else ...[
          const SettingsRow(label: 'Authenticator app', value: 'On', showChevron: false),
          SettingsRow(label: 'Change authenticator app', onTap: () => _open(_Step.replace)),
          SettingsRow(
            label: 'Get new recovery codes',
            value: count == 1 ? '1 unused code' : '$count unused codes',
            onTap: () => _open(_Step.regenerate),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
            onPressed: () => _open(_Step.disable),
            child: const Text('Turn off two-factor authentication'),
          ),
        ],
      ],
    );
  }
}

enum _Step { password, replace, pair, regenerate, save, disable }

class _FactorDialog extends StatefulWidget {
  final AccountSecurity security;
  final SecurityStatus status;
  final _Step step;
  final AuthenticatorSetup? setup;

  const _FactorDialog({required this.security, required this.status, required this.step, this.setup});

  @override
  State<_FactorDialog> createState() => _FactorDialogState();
}

class _FactorDialogState extends State<_FactorDialog> {
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _codeFocus = FocusNode();
  String? _codeError;
  late _Step _step = widget.step;
  late AuthenticatorSetup? _setup = widget.setup;
  RecoveryCodes? _codes;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (_step == _Step.replace && widget.status.canReplaceAfterRecovery) _submit();
  }

  @override
  void dispose() {
    _password.dispose();
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  void _move(_Step step) {
    if (!mounted) return;
    _password.clear();
    _code.clear();

    setState(() {
      _step = step;
      _error = null;
    });
  }

  void _finish(String message) {
    if (!mounted) return;

    Navigator.pop(context, message);
  }

  void _showCodeError(String message) {
    setState(() {
      _error = null;
      _codeError = message;
    });
    _codeFocus.requestFocus();
  }

  Future<void> _submit() async {
    if (_busy) return;

    final submitted = _code.text;
    if (_step == _Step.pair && submitted.length != FactorCode.digits) {
      _showCodeError('Enter all ${FactorCode.digits} digits.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
      _codeError = null;
    });

    try {
      await _advance();
    } catch (error) {
      if (!mounted) return;
      if (_step == _Step.pair && error is AuthApiException && error.code == 'INVALID_AUTHENTICATOR_CODE') {
        if (_code.text == submitted) {
          _code.clear();
          _showCodeError(error.message);
        }
        return;
      }

      if (_step != _Step.pair) _code.clear();
      setState(() => _error = securityError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _advance() async {
    final api = widget.security;
    final code = _code.text.trim();

    switch (_step) {
      case _Step.password:
        _setup = await api.start(SetupMethod.password, _password.text);
        _move(_Step.pair);
      case _Step.replace:
        _setup = await api.start(
          SetupMethod.authenticator,
          widget.status.canReplaceAfterRecovery && code.isEmpty ? null : code,
        );
        _move(_Step.pair);
      case _Step.pair:
        _codes = await api.verify(_setup!, code);

        if (_codes == null) {
          _finish('Authenticator changed.');
        } else {
          _setup = null;
          _move(_Step.save);
        }
      case _Step.regenerate:
        _codes = await api.regenerate(code);
        _move(_Step.save);
      case _Step.save:
        await api.confirm(_codes!);
        _finish(widget.status.twoFactor ? 'Recovery codes replaced.' : 'Two-factor authentication turned on.');
      case _Step.disable:
        await api.disable(code);
        _finish('Two-factor authentication turned off.');
    }
  }

  String get _title => switch (_step) {
    _Step.password => 'Confirm your password',
    _Step.pair => 'Link authenticator app',
    _Step.save => 'Save recovery codes',
    _Step.replace => 'Change authenticator app',
    _Step.regenerate => 'Get new recovery codes',
    _Step.disable => 'Turn off two-factor authentication?',
  };

  List<Widget> _fields() {
    switch (_step) {
      case _Step.password:
        return [
          PasswordInput(controller: _password, labelText: 'Current password', onFieldSubmitted: (_) => _submit()),
        ];
      case _Step.save:
        return [SaveRecoveryCodes(codes: _codes!.codes)];
      case _Step.pair:
        return [
          AuthenticatorPairing(setup: _setup!),
          FactorCode(
            controller: _code,
            focusNode: _codeFocus,
            allowRecovery: false,
            errorText: _codeError,
            onChanged: (_) {
              if (_codeError != null) setState(() => _codeError = null);
            },
            onSubmit: _submit,
          ),
        ];
      case _Step.disable:
      case _Step.regenerate:
      case _Step.replace:
        return [
          Text(switch (_step) {
            _Step.disable => 'Your recovery codes will stop working.',
            _Step.regenerate => 'Your old recovery codes will stop working when you save the new set.',
            _ => 'Enter a code from your current authenticator app.',
          }),
          const SizedBox(height: Spacing.lg),
          FactorCode(controller: _code, onSubmit: _submit),
        ];
    }
  }

  String get _action => switch (_step) {
    _Step.pair => widget.status.twoFactor ? 'Verify and replace' : 'Verify code',
    _Step.save => widget.status.twoFactor ? 'Replace old codes' : 'I’ve saved my codes',
    _Step.disable => 'Turn off',
    _ => 'Continue',
  };

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.all(Spacing.md),
        title: Text(_title),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: Spacing.sm),
              ..._fields(),
              if (_error != null) ...[
                const SizedBox(height: Spacing.md),
                Text(_error!, style: TextStyle(color: colors.error)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: _busy ? null : _submit,
            style: _step == _Step.disable
                ? FilledButton.styleFrom(backgroundColor: colors.error, foregroundColor: colors.onError)
                : null,
            child: Text(_busy ? 'Please wait…' : _action),
          ),
        ],
      ),
    );
  }
}
