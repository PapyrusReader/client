import 'package:flutter/material.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/config/page_history.dart';
import 'package:papyrus/widgets/input/validated_text_form_field.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/auth/factor_code.dart';
import 'package:papyrus/widgets/input/password_input.dart';
import 'package:provider/provider.dart';

class ChangePassword extends StatefulWidget {
  final AccountSecurity security;
  final bool twoFactor;

  const ChangePassword({super.key, required this.security, required this.twoFactor});

  @override
  State<ChangePassword> createState() => _ChangePasswordState();
}

class _ChangePasswordState extends State<ChangePassword> {
  final _form = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _new = TextEditingController();
  final _confirm = TextEditingController();
  final _code = TextEditingController();
  bool _busy = false;
  bool _forgot = false;
  bool _sent = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _new.dispose();
    _confirm.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_forgot && !validateAndFocusForm(_form.currentState!)) return;

    setState(() {
      _error = null;
      _busy = true;
    });

    try {
      if (_forgot) {
        final auth = context.read<AuthProvider>();
        final result = await auth.forgotPassword(auth.user!.email!);

        if (mounted) {
          setState(() {
            _sent = result != null;
            _error = auth.error;
          });
        }
        return;
      }

      await widget.security.changePassword((
        current: _current.text,
        password: _new.text,
        code: widget.twoFactor ? _code.text.trim() : null,
      ));

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          snackBarAnimationStyle: AppMotion.animationStyle(context),
          const SnackBar(content: Text('Password changed.')),
        );
        popAppPage(context);
      }
    } catch (error) {
      if (mounted) setState(() => _error = securityError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final email = context.read<AuthProvider>().user?.email;
    final label = _forgot ? 'Send reset link' : 'Change password';

    return Form(
      key: _form,
      child: AutofillGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_forgot)
              Text(_sent ? 'Check your email for a reset link.' : 'Send a password reset link to $email?')
            else ...[
              PasswordInput(controller: _current, labelText: 'Current password'),
              if (email != null)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _forgot = true;
                          _error = null;
                        }),
                  child: const Text('Forgot password?'),
                ),
              const SizedBox(height: Spacing.md),
              PasswordInput(
                controller: _new,
                labelText: 'New password',
                autofillHints: const [AutofillHints.newPassword],
                extraValidator: (value) => (value?.length ?? 0) < 8 ? 'Use at least 8 characters.' : null,
              ),
              const SizedBox(height: Spacing.md),
              PasswordInput(
                controller: _confirm,
                labelText: 'Confirm new password',
                autofillHints: const [AutofillHints.newPassword],
                extraValidator: (value) => value != _new.text ? 'Passwords don’t match.' : null,
                validationDependency: _new,
                onFieldSubmitted: widget.twoFactor ? null : (_) => _submit(),
              ),
              if (widget.twoFactor) ...[
                const SizedBox(height: Spacing.lg),
                FactorCode(controller: _code, onSubmit: _submit),
              ],
            ],
            if (_error != null) ...[
              const SizedBox(height: Spacing.md),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: Spacing.lg),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: Spacing.sm,
                children: [
                  TextButton(
                    onPressed: _busy ? null : () => popAppPage(context),
                    child: Text(_sent ? 'Done' : 'Cancel'),
                  ),
                  if (!_sent)
                    FilledButton(onPressed: _busy ? null : _submit, child: Text(_busy ? 'Please wait…' : label)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
