import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/config/page_history.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/utils/responsive.dart';
import 'package:papyrus/widgets/auth/auth_continue_button.dart';
import 'package:papyrus/widgets/auth/auth_page_layouts.dart';
import 'package:papyrus/widgets/auth/factor_code.dart';
import 'package:provider/provider.dart';

class FactorLoginPage extends StatefulWidget {
  const FactorLoginPage({super.key});

  @override
  State<FactorLoginPage> createState() => _FactorLoginPageState();
}

class _FactorLoginPageState extends State<FactorLoginPage> {
  final _code = TextEditingController();
  late final _auth = context.read<AuthProvider>();
  bool _busy = false;
  bool _recovery = false;
  String? _error;
  String? _codeError;

  void _clearFeedback(String value) {
    if (_error != null || _codeError != null) {
      setState(() {
        _error = null;
        _codeError = null;
      });
    }
  }

  @override
  void dispose() {
    if (_auth.needsFactor) _auth.cancelAuthentication(notify: false);
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_auth.needsFactor) return;

    final submitted = _code.text.trim();
    final recovery = _recovery;
    if (submitted.isEmpty) {
      setState(() => _codeError = recovery ? 'Enter a recovery code.' : 'Enter your authenticator code.');
      return;
    }

    setState(() {
      _codeError = null;
      _busy = true;
      _error = null;
    });
    final success = await _auth.verifyLogin(submitted);
    if (!mounted) return;

    if (success) {
      context.goNamed('LIBRARY');
      return;
    }

    if (!_auth.needsFactor) {
      // The router returns to sign-in when the challenge expires.
      return;
    }

    setState(() {
      _busy = false;
      if (_code.text.trim() != submitted || _recovery != recovery) {
        return;
      }

      if (FactorCode.rejected(_auth.errorCode)) {
        _codeError = _auth.error;
      } else {
        _error = _auth.error ?? 'Couldn’t verify the code. Try again.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final desktop = Responsive.isDesktop(context);
    final compact = MediaQuery.sizeOf(context).width < MediaQuery.textScalerOf(context).scale(240);
    final heading = compact ? 'Verify sign-in' : 'Two-factor authentication';
    final subtitle = _recovery ? 'Enter an unused recovery code.' : 'Enter the code from your authenticator app.';
    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        FactorCode(
          errorText: _codeError,
          onChanged: _clearFeedback,
          controller: _code,
          autofocus: true,
          onSubmit: _submit,
          onModeChanged: (recovery) => setState(() => _recovery = recovery),
        ),
        if (_error != null) ...[const SizedBox(height: Spacing.sm), InlineError(_error!)],
        const SizedBox(height: Spacing.md),
        AuthContinueButton(isLoading: _busy, onPressed: _submit, isDesktop: desktop, retryAt: _auth.retryAt),
      ],
    );
    final footer = [
      const SizedBox(height: Spacing.md),
      Center(
        child: TextButton(onPressed: _busy ? null : () => popAppPage(context), child: const Text('Back')),
      ),
    ];

    return PopScope(
      canPop: !_busy,
      child: desktop
          ? DesktopAuthLayout(heading: heading, subtitle: subtitle, form: form, footer: footer)
          : MobileAuthLayout(heading: heading, subtitle: subtitle, form: form, footer: footer),
    );
  }
}
