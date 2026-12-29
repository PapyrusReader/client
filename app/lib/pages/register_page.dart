import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/pages/auth/actions.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/utils/responsive.dart';
import 'package:papyrus/widgets/auth/auth_continue_button.dart';
import 'package:papyrus/widgets/auth/auth_page_layouts.dart';
import 'package:papyrus/widgets/auth/auth_switch_link.dart';
import 'package:papyrus/widgets/buttons/google_sign_in.dart';
import 'package:papyrus/widgets/input/email_input.dart';
import 'package:papyrus/widgets/input/name_input.dart';
import 'package:papyrus/widgets/input/password_input.dart';
import 'package:papyrus/widgets/input/validated_text_form_field.dart';
import 'package:provider/provider.dart';

class RegisterPage extends StatefulWidget {
  const RegisterPage({super.key});

  @override
  State<RegisterPage> createState() => _RegisterPageState();
}

class _RegisterPageState extends State<RegisterPage> {
  final _formKey = GlobalKey<FormState>();
  final _displayNameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _displayNameFocusNode = FocusNode();
  final _emailFocusNode = FocusNode();
  final _passwordFocusNode = FocusNode();
  final _confirmPasswordFocusNode = FocusNode();

  bool _isLoading = false;
  String? _error;
  String? _googleError;
  bool _edited = false;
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

    _displayNameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _displayNameFocusNode.dispose();
    _emailFocusNode.dispose();
    _passwordFocusNode.dispose();
    _confirmPasswordFocusNode.dispose();
    super.dispose();
  }

  Future<void> _handleRegister() async {
    if (_isLoading) {
      return;
    }

    if (!validateAndFocusForm(_formKey.currentState!)) {
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _isLoading = true;
      _error = null;
      _googleError = null;
      _edited = false;
    });

    try {
      final success = await context.read<AuthProvider>().register(
        email: _emailController.text.trim(),
        password: _passwordController.text,
        displayName: _displayNameController.text.trim(),
      );

      if (!mounted) {
        return;
      }

      if (!success) {
        _showError(context.read<AuthProvider>().error ?? 'Registration failed. Please try again.');
        return;
      }

      _passwordController.clear();
      _confirmPasswordController.clear();
      _isLoading = false;
      context.go('/verification');
    } catch (error) {
      if (!mounted) {
        return;
      }

      _showError('Couldn’t create your account. Try again.');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _showError(String message) {
    if (!_edited) {
      setState(() => _error = message);
    }
  }

  void _clearError() {
    _edited = true;
    if (_error != null || _googleError != null) {
      setState(() {
        _error = null;
        _googleError = null;
      });
    }
  }

  String? _validateConfirmPassword(String? value) {
    if (value != _passwordController.text) {
      return 'Passwords do not match';
    }

    return null;
  }

  String? _validatePasswordStrength(String? value) {
    if (value != null && value.length < 8) {
      return 'Minimum 8 characters';
    }

    return null;
  }

  List<Widget> _buildFooter({bool isDesktop = false}) {
    return [
      GoogleSignInButton(
        dividerPadding: isDesktop ? Spacing.lg : Spacing.md,
        error: _googleError,
        title: 'Sign up with Google',
        onFeedback: (message) => setState(() {
          _error = null;
          _googleError = message;
        }),
      ),
      SizedBox(height: isDesktop ? Spacing.md : Spacing.xs),
      if (isDesktop) ..._buildBottomActions(),
    ];
  }

  List<Widget> _buildBottomActions() {
    return [
      AuthSwitchLink(
        promptText: 'Already have an account?',
        actionText: 'Sign in',
        onPressed: () => navigateToLogin(context),
      ),
      AuthSwitchLink(
        promptText: 'No internet?',
        actionText: 'Continue offline',
        onPressed: () => navigateToOffline(context),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return ResponsiveBuilder(
      mobile: (context) => MobileAuthLayout(
        heading: 'Create an account',
        subtitle: 'Sign up for a new account to get started',
        form: _RegisterForm(
          formKey: _formKey,
          displayNameController: _displayNameController,
          emailController: _emailController,
          passwordController: _passwordController,
          confirmPasswordController: _confirmPasswordController,
          displayNameFocusNode: _displayNameFocusNode,
          emailFocusNode: _emailFocusNode,
          passwordFocusNode: _passwordFocusNode,
          confirmPasswordFocusNode: _confirmPasswordFocusNode,
          error: _error,
          onChanged: _clearError,
          isLoading: _isLoading,
          onRegister: _handleRegister,
          isDesktop: false,
          validatePasswordStrength: _validatePasswordStrength,
          validateConfirmPassword: _validateConfirmPassword,
        ),
        footer: _buildFooter(),
        bottomActions: _buildBottomActions(),
      ),
      desktop: (context) => DesktopAuthLayout(
        heading: 'Create an account',
        subtitle: 'Sign up for a new account to get started',
        form: _RegisterForm(
          formKey: _formKey,
          displayNameController: _displayNameController,
          emailController: _emailController,
          passwordController: _passwordController,
          confirmPasswordController: _confirmPasswordController,
          displayNameFocusNode: _displayNameFocusNode,
          emailFocusNode: _emailFocusNode,
          passwordFocusNode: _passwordFocusNode,
          confirmPasswordFocusNode: _confirmPasswordFocusNode,
          error: _error,
          onChanged: _clearError,
          isLoading: _isLoading,
          onRegister: _handleRegister,
          isDesktop: true,
          validatePasswordStrength: _validatePasswordStrength,
          validateConfirmPassword: _validateConfirmPassword,
        ),
        footer: _buildFooter(isDesktop: true),
      ),
    );
  }
}

class _RegisterForm extends StatelessWidget {
  final GlobalKey<FormState> formKey;
  final TextEditingController displayNameController;
  final TextEditingController emailController;
  final TextEditingController passwordController;
  final TextEditingController confirmPasswordController;
  final FocusNode displayNameFocusNode;
  final FocusNode emailFocusNode;
  final FocusNode passwordFocusNode;
  final FocusNode confirmPasswordFocusNode;
  final String? error;
  final VoidCallback onChanged;
  final bool isLoading;
  final VoidCallback onRegister;
  final bool isDesktop;
  final String? Function(String?) validatePasswordStrength;
  final String? Function(String?) validateConfirmPassword;

  const _RegisterForm({
    required this.formKey,
    required this.displayNameController,
    required this.emailController,
    required this.passwordController,
    required this.confirmPasswordController,
    required this.displayNameFocusNode,
    required this.emailFocusNode,
    required this.passwordFocusNode,
    required this.confirmPasswordFocusNode,
    required this.error,
    required this.onChanged,
    required this.isLoading,
    required this.onRegister,
    required this.isDesktop,
    required this.validatePasswordStrength,
    required this.validateConfirmPassword,
  });

  @override
  Widget build(BuildContext context) {
    return AutofillGroup(
      child: Form(
        key: formKey,
        onChanged: onChanged,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            NameInput(
              labelText: 'Display name',
              controller: displayNameController,
              focusNode: displayNameFocusNode,
              textInputAction: TextInputAction.next,
              onEditingComplete: () => emailFocusNode.requestFocus(),
            ),
            const SizedBox(height: Spacing.md),
            EmailInput(
              labelText: 'Email address',
              controller: emailController,
              focusNode: emailFocusNode,
              textInputAction: TextInputAction.next,
              onEditingComplete: () => passwordFocusNode.requestFocus(),
            ),
            const SizedBox(height: Spacing.md),
            PasswordInput(
              autofillHints: const [AutofillHints.newPassword],
              labelText: 'Password',
              controller: passwordController,
              focusNode: passwordFocusNode,
              textInputAction: TextInputAction.next,
              onEditingComplete: () => confirmPasswordFocusNode.requestFocus(),
              extraValidator: validatePasswordStrength,
            ),
            const SizedBox(height: Spacing.md),
            PasswordInput(
              autofillHints: const [AutofillHints.newPassword],
              labelText: 'Confirm password',
              controller: confirmPasswordController,
              focusNode: confirmPasswordFocusNode,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => onRegister(),
              extraValidator: validateConfirmPassword,
              validationDependency: passwordController,
            ),
            const SizedBox(height: Spacing.lg),
            if (error != null) ...[
              InlineError(error!),
              const SizedBox(height: Spacing.md),
            ],
            AuthContinueButton(
              retryAt: context.watch<AuthProvider?>()?.retryAt,
              isLoading: isLoading,
              onPressed: onRegister,
              isDesktop: isDesktop,
            ),
          ],
        ),
      ),
    );
  }
}
