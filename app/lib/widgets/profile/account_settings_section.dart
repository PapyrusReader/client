import 'dart:async';

import 'package:flutter/material.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/providers/connectivity_provider.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/widgets/profile/account_profile_form.dart';
import 'package:papyrus/widgets/profile/security_section.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/profile/account_deletion_dialog.dart';
import 'package:papyrus/widgets/settings/settings_section.dart';
import 'package:provider/provider.dart';

/// Account settings section for ProfilePage.
class AccountSettingsSection extends StatefulWidget {
  final bool isDesktop;
  final bool showHeader;

  const AccountSettingsSection({super.key, this.isDesktop = false, this.showHeader = true});

  @override
  State<AccountSettingsSection> createState() => _AccountSettingsSectionState();
}

class _AccountSettingsSectionState extends State<AccountSettingsSection> {
  AccountSecurity? _security;
  Object? _error;
  bool _visible = false;
  int _request = 0;
  int? _recoveries;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final auth = context.watch<AuthProvider>();
    final security = auth.isSignedIn ? auth.security : null;
    final visible = ModalRoute.isCurrentOf(context) ?? true;
    final recoveries = context.watch<ConnectivityProvider?>()?.recoveries;
    final recovered = recoveries != _recoveries && _error != null && isServiceUnavailable(_error!);
    final changed = !identical(security, _security);
    final refresh = visible && (!_visible || changed || recovered);
    _visible = visible;
    _recoveries = recoveries;

    if (changed) {
      _request++;
      _security = security;
      _error = null;
    }

    if (security != null && refresh) {
      unawaited(_load(security));
    }
  }

  Future<void> _load(AccountSecurity security) async {
    final request = ++_request;
    Object? failure;

    try {
      await security.status();
    } catch (error) {
      failure = error;
    }

    if (mounted && request == _request) {
      setState(() => _error = failure);
    }
  }

  void _retry() {
    setState(() => _error = null);
    unawaited(_load(_security!));
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final isDesktop = widget.isDesktop;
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
        if (!isDesktop && widget.showHeader) const SettingsSectionHeader(title: 'Account', topPadding: 0),
        if (_error case final error?) ...[
          _AccountNotice(error: error, retry: _retry),
          const SizedBox(height: Spacing.md),
        ],
        if (isDesktop) SettingsCard(children: profile) else ...profile,
        if (showSecurity) ...[
          const SizedBox(height: Spacing.lg),
          SecuritySection(
            isDesktop: isDesktop,
            deleteAccount: deleteAccount,
            status: _error == null ? _security?.latestStatus : null,
          ),
        ],
      ],
    );
  }
}

class _AccountNotice extends StatelessWidget {
  const _AccountNotice({required this.error, required this.retry});

  final Object error;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final unavailable = isServiceUnavailable(error);

    return Material(
      color: colors.secondaryContainer,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: SettingsRow(
        label: unavailable ? 'Can’t reach your server.' : securityError(error),
        labelStyle: theme.textTheme.bodyMedium?.copyWith(color: colors.onSecondaryContainer),
        leading: Icon(
          unavailable ? Icons.cloud_off_outlined : Icons.error_outline,
          size: IconSizes.small,
          color: colors.onSecondaryContainer,
        ),
        showChevron: false,
        trailing: TextButton(onPressed: retry, child: const Text('Try again')),
      ),
    );
  }
}
