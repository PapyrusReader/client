import 'package:flutter/material.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/utils/navigation_utils.dart';
import 'package:provider/provider.dart';

const adminUsersPath = '/admin/users';
const adminStoragePath = '/admin/storage';

bool isAdminPath(String path) => path == adminUsersPath || path == adminStoragePath;

AppShellNavItem? administrationNavItem(BuildContext context) {
  final auth = context.watch<AuthProvider?>();
  final settings = context.watch<SyncSettingsProvider?>();

  if (settings == null || auth?.canAdminister(settings) != true) {
    return null;
  }

  return AppShellNavItem(
    path: '/admin',
    label: 'Administration',
    icon: Icons.admin_panel_settings_outlined,
    selectedIcon: Icons.admin_panel_settings,
    children: [
      const AppShellNavItem(
        path: adminUsersPath,
        label: 'Users',
        icon: Icons.people_outline,
        selectedIcon: Icons.people,
      ),
      if (settings.isOfficialServer)
        const AppShellNavItem(
          path: adminStoragePath,
          label: 'Storage',
          icon: Icons.storage_outlined,
          selectedIcon: Icons.storage,
        ),
    ],
  );
}
