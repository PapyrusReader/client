import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/config/page_history.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/themes/app_motion.dart';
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
  final _fieldKey = GlobalKey();
  late final _auth = context.read<AuthProvider>();
  bool _busy = false;
  bool _recovery = false;
  String? _error;

  @override
  void dispose() {
    if (_auth.needsFactor) _auth.cancelAuthentication(notify: false);
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_auth.needsFactor) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    final success = await _auth.verifyLogin(_code.text.trim());
    if (!mounted) return;

    if (success) {
      context.goNamed('LIBRARY');
      return;
    }

    if (!_auth.needsFactor) {
      ScaffoldMessenger.of(context).showSnackBar(
        snackBarAnimationStyle: AppMotion.animationStyle(context),
        const SnackBar(content: Text('Sign-in expired. Start again.')),
      );
      return;
    }

    _code.clear();
    setState(() {
      _busy = false;
      _error = _auth.error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final desktop = Responsive.isDesktop(context);
    const heading = 'Two-factor authentication';
    final subtitle = _recovery ? 'Enter an unused recovery code.' : 'Enter the code from your authenticator app.';
    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        FactorCode(
          key: _fieldKey,
          controller: _code,
          autofocus: true,
          onSubmit: _submit,
          onModeChanged: (recovery) => setState(() {
            _recovery = recovery;
            _error = null;
          }),
        ),
        if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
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
