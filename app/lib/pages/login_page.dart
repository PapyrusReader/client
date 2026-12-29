import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/pages/auth/actions.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/utils/responsive.dart';
import 'package:papyrus/widgets/auth/auth_continue_button.dart';
import 'package:papyrus/widgets/profile/account_deletion_dialog.dart';
import 'package:papyrus/widgets/auth/auth_page_layouts.dart';
import 'package:papyrus/widgets/auth/auth_switch_link.dart';
import 'package:papyrus/widgets/buttons/google_sign_in.dart';
import 'package:papyrus/widgets/input/email_input.dart';
import 'package:papyrus/widgets/input/password_input.dart';
import 'package:papyrus/widgets/input/validated_text_form_field.dart';
import 'package:papyrus/widgets/titled_divider.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/themes/app_motion.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _emailFocusNode = FocusNode();
  final _passwordFocusNode = FocusNode();

  bool _isLoading = false;
  AuthProvider? _auth;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _auth = context.read<AuthProvider?>();
  }

  @override
  void dispose() {
    if (_isLoading) {
      _auth?.cancelAuthentication(notify: false);
    }

    _emailController.dispose();
    _passwordController.dispose();
    _emailFocusNode.dispose();
    _passwordFocusNode.dispose();
    super.dispose();
  }

  Future<void> _handleLogin() async {
    if (_isLoading) {
      return;
    }

    if (!validateAndFocusForm(_formKey.currentState!)) {
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() => _isLoading = true);
    ScaffoldMessenger.of(context).hideCurrentSnackBar();

    try {
      final success = await context.read<AuthProvider>().login(
        email: _emailController.text.trim(),
        password: _passwordController.text,
      );

      if (!mounted) {
        return;
      }

      if (!success) {
        if (context.read<AuthProvider>().needsFactor) {
          _passwordController.clear();
          _isLoading = false;
          context.push('/login/two-factor');
          return;
        }

        if (context.read<AuthProvider>().pendingVerification != null) {
          _passwordController.clear();
          _isLoading = false;
          context.go('/verification');
          return;
        }

        final recovery = context.read<AuthProvider>().takePendingRecovery();

        if (recovery != null) {
          _passwordController.clear();
          setState(() => _isLoading = false);
          await showAccountDeletionDialog(context, authorization: recovery);
          return;
        }

        _showErrorSnackBar(context.read<AuthProvider>().error ?? 'Incorrect email or password.');
        return;
      }

      _isLoading = false;
      context.goNamed('LIBRARY');
    } catch (error) {
      if (!mounted) {
        return;
      }

      _showErrorSnackBar('An error occurred. Please try again.');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _showErrorSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      snackBarAnimationStyle: AppMotion.animationStyle(context),
      SnackBar(
        duration: const Duration(seconds: 5),
        content: Text(message, style: TextStyle(color: Theme.of(context).colorScheme.onError)),
        backgroundColor: Theme.of(context).colorScheme.error,
      ),
    );
  }

  List<Widget> _buildFooter({bool isDesktop = false}) {
    return [
      TitledDivider(title: 'Or continue with', verticalPadding: isDesktop ? Spacing.lg : Spacing.md),
      const GoogleSignInButton(title: 'Sign in with Google'),
      SizedBox(height: isDesktop ? Spacing.md : Spacing.xs),
      if (isDesktop) ..._buildBottomActions(),
    ];
  }

  List<Widget> _buildBottomActions() {
    return [
      AuthSwitchLink(
        promptText: "Don't have an account?",
        actionText: 'Sign up',
        onPressed: () => navigateToRegister(context),
      ),
      AuthSwitchLink(
        promptText: "No internet?",
        actionText: 'Continue offline',
        onPressed: () => navigateToOffline(context),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return ResponsiveBuilder(
      mobile: (context) => MobileAuthLayout(
        heading: 'Welcome back',
        subtitle: 'Sign in to your account to continue',
        form: _LoginForm(
          formKey: _formKey,
          emailController: _emailController,
          passwordController: _passwordController,
          emailFocusNode: _emailFocusNode,
          passwordFocusNode: _passwordFocusNode,
          isLoading: _isLoading,
          onLogin: _handleLogin,
          isDesktop: false,
        ),
        footer: _buildFooter(),
        bottomActions: _buildBottomActions(),
      ),
      desktop: (context) => DesktopAuthLayout(
        heading: 'Welcome back',
        subtitle: 'Sign in to your account to continue',
        form: _LoginForm(
          formKey: _formKey,
          emailController: _emailController,
          passwordController: _passwordController,
          emailFocusNode: _emailFocusNode,
          passwordFocusNode: _passwordFocusNode,
          isLoading: _isLoading,
          onLogin: _handleLogin,
          isDesktop: true,
        ),
        footer: _buildFooter(isDesktop: true),
      ),
    );
  }
}

class _LoginForm extends StatelessWidget {
  final GlobalKey<FormState> formKey;
  final TextEditingController emailController;
  final TextEditingController passwordController;
  final FocusNode emailFocusNode;
  final FocusNode passwordFocusNode;
  final bool isLoading;
  final VoidCallback onLogin;
  final bool isDesktop;

  const _LoginForm({
    required this.formKey,
    required this.emailController,
    required this.passwordController,
    required this.emailFocusNode,
    required this.passwordFocusNode,
    required this.isLoading,
    required this.onLogin,
    required this.isDesktop,
  });

  @override
  Widget build(BuildContext context) {
    return AutofillGroup(
      child: Form(
        key: formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            EmailInput(
              labelText: 'Email address',
              controller: emailController,
              focusNode: emailFocusNode,
              textInputAction: TextInputAction.next,
              onEditingComplete: () => passwordFocusNode.requestFocus(),
            ),
            const SizedBox(height: Spacing.md),
            PasswordInput(
              labelText: 'Password',
              controller: passwordController,
              focusNode: passwordFocusNode,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => onLogin(),
            ),
            const SizedBox(height: Spacing.sm),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () {
                  context.push('/forgot-password');
                },
                style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.primary),
                child: const Text('Forgot password?', style: TextStyle(fontWeight: FontWeight.w500)),
              ),
            ),
            const SizedBox(height: Spacing.sm),
            AuthContinueButton(
              retryAt: context.watch<AuthProvider?>()?.retryAt,
              isLoading: isLoading,
              onPressed: onLogin,
              isDesktop: isDesktop,
            ),
          ],
        ),
      ),
    );
  }
}
