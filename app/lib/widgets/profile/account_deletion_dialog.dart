import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/widgets/auth/factor_code.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/auth/auth_models.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/services/guest_account_deletion_service.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:provider/provider.dart';

Future<void> showAccountDeletionDialog(
  BuildContext context, {
  AccountDeletionAuthorization? authorization,
}) async {
  final auth = context.read<AuthProvider>();
  final router = GoRouter.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final animationStyle = AppMotion.animationStyle(context);
  final deleteGuest = authorization == null && auth.isOfflineMode && !auth.isSignedIn
      ? context.read<GuestAccountDeletionService>().delete
      : null;

  final message = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    animationStyle: animationStyle,
    builder: (_) => AccountDeletionDialog(
      auth: auth,
      authorization: authorization,
      deleteGuest: deleteGuest,
    ),
  );

  if (authorization != null && auth.pendingVerification != null) {
    router.go('/verification');
    return;
  }

  if (message == null) {
    return;
  }

  if (authorization != null) {
    router.goNamed('LIBRARY');
    return;
  }

  router.go('/login');

  messenger.showSnackBar(
    snackBarAnimationStyle: animationStyle,
    SnackBar(content: Text(message), duration: const Duration(seconds: 8)),
  );
}

class AccountDeletionDialog extends StatefulWidget {
  final AuthProvider auth;
  final AccountDeletionAuthorization? authorization;
  final Future<void> Function()? deleteGuest;

  const AccountDeletionDialog({
    super.key,
    required this.auth,
    this.authorization,
    this.deleteGuest,
  });

  @override
  State<AccountDeletionDialog> createState() => _AccountDeletionDialogState();
}

class _AccountDeletionDialogState extends State<AccountDeletionDialog> {
  String? _error;
  bool _busy = false;
  String? _codeError;
  final _factorCode = TextEditingController();

  @override
  void dispose() {
    _factorCode.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final authorization = widget.authorization;
    String? message;

    if (authorization != null) {
      if (await widget.auth.recoverAccount(
        authorization,
        code: authorization.twoFactor ? _factorCode.text.trim() : null,
      )) {
        message = 'Account kept.';
      }
    } else if (widget.deleteGuest != null) {
      await widget.deleteGuest!();
      message = 'Account deleted.';
    } else {
      final deadline = await widget.auth.deleteAccount();

      if (deadline != null) {
        message =
            'Account deletion scheduled for ${DateFormat.yMMMd().format(deadline.toLocal())}. '
            'Sign in before then to keep your account.';
      }
    }

    if (mounted) {
      Navigator.pop(context, message);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) {
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
      _codeError = null;
    });

    final submitted = _factorCode.text;
    try {
      await action();
    } catch (error) {
      if (mounted && submitted == _factorCode.text) {
        if (error is AuthApiException && FactorCode.rejected(error.code)) {
          _codeError = error.message;
        } else if (error is AuthApiException) {
          _error = error.message;
        } else if (widget.deleteGuest != null) {
          _error = 'Could not delete all local data. Please try again.';
        } else {
          _error = 'Unable to connect. Please try again.';
        }
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final authorization = widget.authorization;
    final recovering = authorization?.deletionPending ?? false;
    final deadline = authorization == null
        ? null
        : '${DateFormat.yMMMd().format(authorization.deletionDueAt.toLocal())} at '
              '${DateFormat.jm().format(authorization.deletionDueAt.toLocal())}';

    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.all(Spacing.lg),
        title: Text(recovering ? 'Keep your account?' : 'Delete account?'),
        content: SizedBox(
          width: 400,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (recovering)
                Text.rich(
                  TextSpan(
                    children: [
                      const TextSpan(text: 'Your account is scheduled for deletion on '),
                      TextSpan(
                        text: deadline,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const TextSpan(text: '. Keep your account to cancel deletion.'),
                    ],
                  ),
                )
              else if (widget.deleteGuest != null)
                const Text('This permanently deletes your library and reading data from this device.')
              else
                const Text(
                  'Your account, synced library and reading data will be permanently deleted after 30 days. '
                  'You’ll be signed out immediately. You can cancel deletion by signing in before then.',
                ),

              if (authorization?.twoFactor == true) ...[
                const SizedBox(height: Spacing.md),
                FactorCode(
                  controller: _factorCode,
                  errorText: _codeError,
                  onChanged: (_) {
                    if (_error != null || _codeError != null) {
                      setState(() {
                        _error = null;
                        _codeError = null;
                      });
                    }
                  },
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: Spacing.md),
                InlineError(_error!),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(recovering ? 'Not now' : 'Cancel'),
          ),
          FilledButton(
            onPressed: _busy ? null : () => _run(_submit),
            style: !recovering
                ? FilledButton.styleFrom(
                    backgroundColor: theme.colorScheme.error,
                    foregroundColor: theme.colorScheme.onError,
                  )
                : null,
            child: _busy
                ? const SizedBox.square(dimension: 20, child: AppCircularProgressIndicator(strokeWidth: 2))
                : Text(recovering ? 'Keep account' : 'Delete account'),
          ),
        ],
      ),
    );
  }
}
