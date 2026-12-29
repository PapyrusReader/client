import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/widgets/titled_divider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/widgets/buttons/google_auth_button.dart';
import 'package:papyrus/widgets/profile/account_deletion_dialog.dart';
import 'package:provider/provider.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';

/// A Google Sign-in button with loading state and error handling.
class GoogleSignInButton extends StatefulWidget {
  /// Button text
  final String title;

  /// Optional callback when sign-in is successful
  final VoidCallback? onSuccess;

  /// Optional callback when sign-in fails
  final VoidCallback? onError;

  final ValueChanged<String?>? onFeedback;
  final String? error;
  final double? dividerPadding;

  const GoogleSignInButton({
    super.key,
    required this.title,
    this.onSuccess,
    this.onError,
    this.onFeedback,
    this.error,
    this.dividerPadding,
  });

  @override
  State<GoogleSignInButton> createState() => _GoogleSignInButtonState();
}

class _GoogleSignInButtonState extends State<GoogleSignInButton> {
  bool _isSigningIn = false;
  String? _error;
  AuthProvider? _auth;

  @override
  void dispose() {
    if (_isSigningIn) {
      _auth?.cancelAuthentication(notify: false);
    }

    super.dispose();
  }

  Future<void> _handleSignIn() async {
    if (_isSigningIn) {
      return;
    }

    widget.onFeedback?.call(null);
    setState(() {
      _isSigningIn = true;
      _error = null;
    });

    try {
      final provider = Provider.of<AuthProvider>(context, listen: false);
      _auth = provider;
      final result = await provider.signInWithGoogle();

      if (!mounted) {
        return;
      }

      _isSigningIn = false;

      if (result) {
        widget.onSuccess?.call();
        context.goNamed('LIBRARY');
      } else {
        if (provider.needsFactor) {
          context.push('/login/two-factor');
          return;
        }

        if (provider.pendingVerification != null) {
          context.go('/verification');
          return;
        }

        final recovery = provider.takePendingRecovery();

        if (recovery != null) {
          setState(() => _isSigningIn = false);
          await showAccountDeletionDialog(context, authorization: recovery);
          return;
        }

        if (provider.error == null) {
          return;
        }

        widget.onError?.call();

        _error = provider.error;
      }
    } catch (error) {
      if (!mounted) {
        return;
      }

      widget.onError?.call();

      _error = 'Couldn’t sign in with Google. Try again.';
    } finally {
      if (mounted) {
        widget.onFeedback?.call(_error);
        setState(() => _isSigningIn = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = widget.onFeedback == null ? _error : widget.error;
    final padding = widget.dividerPadding;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null)
          Padding(
            padding: EdgeInsets.symmetric(vertical: padding ?? Spacing.sm),
            child: InlineError(error),
          )
        else if (padding != null)
          TitledDivider(title: 'Or continue with', verticalPadding: padding),
        GoogleAuthButton(
          title: widget.title,
          isLoading: _isSigningIn,
          onPressed: _isSigningIn ? null : _handleSignIn,
        ),
      ],
    );
  }
}
