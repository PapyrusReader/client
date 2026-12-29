import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/settings/settings_section.dart';
import 'package:provider/provider.dart';

class SecuritySection extends StatelessWidget {
  final bool isDesktop;
  const SecuritySection({super.key, required this.isDesktop});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();

    if (!auth.isSignedIn && !auth.hasOfflineAccount) return const SizedBox.shrink();

    final rows = auth.isSignedIn
        ? _SecurityRows(key: ValueKey((auth.serverKey, auth.user!.userId)))
        : SettingsRow(label: 'Sign in', onTap: () => context.push('/login'));

    if (isDesktop) {
      return Padding(
        padding: const EdgeInsets.only(bottom: Spacing.lg),
        child: SettingsCard(title: 'Security', children: [rows]),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SettingsSectionHeader(
          title: 'Security',
          padding: EdgeInsets.only(bottom: Spacing.md),
        ),
        rows,
        const SizedBox(height: Spacing.lg),
      ],
    );
  }
}

class _SecurityRows extends StatefulWidget {
  const _SecurityRows({super.key});

  @override
  State<_SecurityRows> createState() => _SecurityRowsState();
}

class _SecurityRowsState extends State<_SecurityRows> {
  Future<SecurityStatus>? _status;
  bool _visible = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.isCurrentOf(context) ?? true;

    if (current && !_visible) {
      _status = context.read<AuthProvider>().security.status();
    }

    _visible = current;
  }

  void _reload() {
    setState(() {
      _status = context.read<AuthProvider>().security.status();
    });
  }

  void _open(SecurityPage page) {
    context.push('/profile/account/${page.path}');
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _status,
      builder: (context, snapshot) {
        final loading = snapshot.connectionState != ConnectionState.done;
        final status = snapshot.data ?? context.read<AuthProvider>().security.latestStatus;
        final count = status?.sessions.length;
        final available = status != null;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (status?.hasPassword == false)
              const SettingsRow(label: 'Password', value: 'Managed by Google', showChevron: false)
            else
              SettingsRow(
                label: SecurityPage.password.title,
                enabled: available,
                onTap: () => _open(SecurityPage.password),
              ),
            SettingsRow(
              label: SecurityPage.factor.title,
              value: available ? (status.twoFactor ? 'On' : 'Off') : '—',
              enabled: available,
              onTap: () => _open(SecurityPage.factor),
            ),
            SettingsRow(
              label: SecurityPage.sessions.title,
              value: available ? (count == 1 ? 'Only this session' : '$count sessions') : '—',
              enabled: available,
              onTap: () => _open(SecurityPage.sessions),
            ),
            if (snapshot.hasError && !loading) ...[
              InlineError(
                securityError(snapshot.error!),
                action: TextButton(onPressed: _reload, child: const Text('Try again')),
              ),
            ],
          ],
        );
      },
    );
  }
}
