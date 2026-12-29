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
    if (isDesktop) {
      return _buildDesktop(context);
    }

    return _buildMobile(context);
  }

  Widget _buildMobile(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showHeader)
          const SettingsSectionHeader(
            title: 'Account',
            padding: EdgeInsets.only(bottom: Spacing.md),
          ),
        _buildProfileForm(context),
        const SizedBox(height: Spacing.lg),
        const SecuritySection(isDesktop: false),
        SettingsRow(
          label: 'Delete account',
          enabled: context.watch<AuthProvider>().isSignedIn || context.watch<AuthProvider>().isOfflineMode,
          onTap: () => showAccountDeletionDialog(context),
        ),
      ],
    );
  }

  Widget _buildDesktop(BuildContext context) {
    final auth = context.watch<AuthProvider>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsCard(children: [_buildProfileForm(context)]),
        const SizedBox(height: Spacing.lg),
        const SecuritySection(isDesktop: true),
        SettingsCard(
          title: 'Danger zone',
          children: [
            SettingsRow(
              label: 'Delete account',
              enabled: auth.isSignedIn || auth.isOfflineMode,
              onTap: () => showAccountDeletionDialog(context),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildProfileForm(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    return AccountProfileForm(key: ValueKey(auth.user?.userId ?? 'guest'));
  }
}
