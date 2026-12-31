import 'dart:async';

import 'package:flutter/material.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:provider/provider.dart';

class AccountEmail extends StatefulWidget {
  final String? email;
  final bool canVerify;

  const AccountEmail({super.key, required this.email, required this.canVerify});

  @override
  State<AccountEmail> createState() => _AccountEmailState();
}

class _AccountEmailState extends State<AccountEmail> {
  AppLifecycleListener? _lifecycle;
  Timer? _retryTimer;
  bool _sending = false;
  String? _message;
  String? _error;

  @override
  void initState() {
    super.initState();

    if (!widget.canVerify) {
      return;
    }

    final auth = context.read<AuthProvider>();
    _lifecycle = AppLifecycleListener(onResume: auth.checkEmailVerification);
    unawaited(auth.checkEmailVerification());
    _scheduleRetry(auth);
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }

  void _scheduleRetry(AuthProvider auth) {
    _retryTimer?.cancel();
    final now = DateTime.now();
    final deadlines = [auth.resendAt, auth.retryAt].whereType<DateTime>().where((time) => time.isAfter(now)).toList()
      ..sort();

    if (deadlines.isNotEmpty) {
      _retryTimer = Timer(deadlines.last.difference(now), () => setState(() {}));
    }
  }

  Future<void> _send() async {
    final auth = context.read<AuthProvider>();
    setState(() {
      _sending = true;
      _message = null;
      _error = null;
    });
    final message = await auth.resendVerification(widget.email!);

    if (!mounted) {
      return;
    }

    setState(() {
      _sending = false;
      _error = message == null ? auth.error : null;
      _message = message == null ? null : 'Check your inbox for the verification link.';
      _scheduleRetry(auth);
    });
  }

  @override
  Widget build(BuildContext context) {
    final waiting = _retryTimer?.isActive == true;
    final feedback = _message ?? (waiting ? 'You can request another email shortly.' : null);

    final theme = Theme.of(context);
    final supportingStyle = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final email = widget.email;

    final address = SelectableText(
      email == null || email.isEmpty ? 'No email provided' : email,
      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );

    if (!widget.canVerify) return address;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            spacing: Spacing.md,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Email · Unverified', style: supportingStyle),
                  const SizedBox(height: Spacing.xs),
                  address,
                ],
              ),

              if (!waiting)
                TextButton(
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(TouchTargets.mobileRecommended, TouchTargets.mobileRecommended),
                  ),
                  onPressed: _sending ? null : _send,
                  child: Text(_sending ? 'Sending…' : 'Send verification link'),
                ),
            ],
          ),
        ),

        if (_error != null)
          InlineError(_error!)
        else if (feedback != null) ...[
          const SizedBox(height: Spacing.xs),
          Semantics(liveRegion: true, child: Text(feedback, style: supportingStyle)),
        ],
      ],
    );
  }
}
