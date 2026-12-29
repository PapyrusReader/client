import 'package:flutter/material.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/pages/profile_page.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/widgets/profile/active_sessions.dart';
import 'package:papyrus/widgets/profile/change_password.dart';
import 'package:papyrus/widgets/profile/two_factor_settings.dart';
import 'package:papyrus/widgets/profile/security_progress.dart';
import 'package:provider/provider.dart';

class AccountSecurityPage extends StatefulWidget {
  final SecurityPage page;
  final Uri uri;

  const AccountSecurityPage({super.key, required this.page, required this.uri});

  @override
  State<AccountSecurityPage> createState() => _AccountSecurityPageState();
}

class _AccountSecurityPageState extends State<AccountSecurityPage> {
  final _contentKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final page = widget.page;
    final auth = context.watch<AuthProvider>();

    final content = auth.isSignedIn
        ? KeyedSubtree(
            key: _contentKey,
            child: _SecurityContent(
              key: ValueKey((auth.serverKey, auth.user!.userId, page)),
              page: page,
              uri: widget.uri,
            ),
          )
        : const Text('Sign in to manage account security.');

    return ProfilePage(section: ProfileSection.account, detail: (title: page.title, cardTitle: null, rows: [content]));
  }
}

class _SecurityContent extends StatefulWidget {
  final SecurityPage page;
  final Uri uri;

  const _SecurityContent({super.key, required this.page, required this.uri});

  @override
  State<_SecurityContent> createState() => _SecurityContentState();
}

class _SecurityContentState extends State<_SecurityContent> {
  late final _security = context.read<AuthProvider>().security;
  late Future<SecurityStatus> _status = _security.status();

  Future<SecurityStatus> _reload() {
    setState(() {
      _status = _security.status();
    });
    return _status;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _status,
      initialData: _security.latestStatus,
      builder: (context, snapshot) {
        if (!snapshot.hasData && snapshot.connectionState != ConnectionState.done) {
          return const SecurityProgress();
        }

        final status = snapshot.data;

        if (status == null) {
          return Column(
            children: [
              Text(securityError(snapshot.error!)),
              TextButton(
                onPressed: _reload,
                child: const Text('Try again'),
              ),
            ],
          );
        }

        return switch (widget.page) {
          SecurityPage.password when !status.hasPassword => const Text('Password managed by Google'),
          SecurityPage.password => ChangePassword(security: _security, twoFactor: status.twoFactor),
          SecurityPage.factor => TwoFactorSettings(
            security: _security,
            status: status,
            uri: widget.uri,
            onChanged: _reload,
          ),
          SecurityPage.sessions => ActiveSessions(security: _security, sessions: status.sessions, onChanged: _reload),
        };
      },
    );
  }
}
