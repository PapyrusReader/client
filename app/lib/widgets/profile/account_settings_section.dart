import 'package:flutter/material.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/widgets/profile/account_profile_form.dart';
import 'package:papyrus/widgets/profile/security_section.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/profile/account_deletion_dialog.dart';
import 'package:papyrus/widgets/settings/settings_section.dart';
import 'package:provider/provider.dart';

/// Account settings section for ProfilePage.
class AccountSettingsSection extends StatelessWidget {
  final bool isDesktop;
  final bool showHeader;

  const AccountSettingsSection({super.key, this.isDesktop = false, this.showHeader = true});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final showSecurity = auth.isSignedIn || auth.hasOfflineAccount;

    final deleteAccount = SettingsDestructiveAction(
      label: 'Delete account',
      onTap: auth.isSignedIn || auth.isOfflineMode ? () => showAccountDeletionDialog(context) : null,
    );

    final profile = [
      AccountProfileForm(key: ValueKey((auth.serverKey, auth.user?.userId))),
      if (!showSecurity) deleteAccount,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!isDesktop && showHeader) const SettingsSectionHeader(title: 'Account', topPadding: 0),
        if (isDesktop) SettingsCard(children: profile) else ...profile,
        if (showSecurity) ...[
          const SizedBox(height: Spacing.lg),
          SecuritySection(isDesktop: isDesktop, deleteAccount: deleteAccount),
        ],
      ],
    );
  }
}
