import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/settings/settings_section.dart';
import 'package:provider/provider.dart';

class SecuritySection extends StatelessWidget {
  final bool isDesktop;
  final Widget deleteAccount;
  final SecurityStatus? status;

  const SecuritySection({super.key, required this.isDesktop, required this.deleteAccount, required this.status});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();

    final rows = [
      if (auth.isSignedIn)
        ..._securityRows(context)
      else
        SettingsRow(label: 'Sign in', onTap: () => context.push('/login')),
      deleteAccount,
    ];

    if (isDesktop) {
      return SettingsCard(title: 'Security', children: rows);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SettingsSectionHeader(title: 'Security', topPadding: 0),
        ...rows,
      ],
    );
  }

  List<Widget> _securityRows(BuildContext context) {
    final status = this.status;
    final count = status?.sessions.length;
    final available = status != null;

    void open(SecurityPage page) => context.push('/profile/account/${page.path}');

    return [
      if (status?.hasPassword == false)
        const SettingsRow(label: 'Password', value: 'Managed by Google', showChevron: false)
      else
        SettingsRow(
          label: SecurityPage.password.title,
          enabled: available,
          onTap: () => open(SecurityPage.password),
        ),
      SettingsRow(
        label: SecurityPage.factor.title,
        value: available ? (status.twoFactor ? 'On' : 'Off') : '—',
        enabled: available,
        onTap: () => open(SecurityPage.factor),
      ),
      SettingsRow(
        label: SecurityPage.sessions.title,
        value: available ? (count == 1 ? 'Only this session' : '$count sessions') : '—',
        enabled: available,
        onTap: () => open(SecurityPage.sessions),
      ),
    ];
  }
}
