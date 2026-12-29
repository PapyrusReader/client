import 'dart:async';

import 'package:flutter/material.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/folders/watched_folders.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/powersync/storage_sync_controller.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/book_storage_status_controller.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/services/book_import_service_stub.dart'
    if (dart.library.js_interop) 'package:papyrus/services/book_import_service.dart';
import 'package:papyrus/themes/app_motion.dart';
import 'package:papyrus/themes/design_tokens.dart';
import 'package:papyrus/utils/text_utils.dart';
import 'package:papyrus/widgets/library/acquisition_status_text.dart' show formatBytes;
import 'package:papyrus/widgets/profile/file_storage_usage.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/settings/settings_section.dart';
import 'package:papyrus/widgets/shared/app_bottom_sheet.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:provider/provider.dart';

/// Storage and synchronization settings section.
///
/// Supports both mobile ListView presentation and desktop card layout.
class StorageSyncSettingsSection extends StatefulWidget {
  final bool isDesktop;
  final bool showHeader;

  const StorageSyncSettingsSection({super.key, this.isDesktop = false, this.showHeader = true});

  @override
  State<StorageSyncSettingsSection> createState() => _StorageSyncSettingsSectionState();
}

class _StorageSyncSettingsSectionState extends State<StorageSyncSettingsSection> {
  static const _desktopRowHeight = Spacing.xl;

  bool _requestingSync = false;
  bool _clearingCache = false;
  int _storageRevision = 0;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<DataStore>();
    final books = store.books;
    final controller = _storageSyncController(context, books);

    if (controller.isGuest) {
      final summary = store.isLoaded && store.libraryLoadError == null
          ? _librarySummary(books, controller.fileStorageUsedBytes)
          : null;

      return _buildLocalLibrary(context, summary, canClear: controller.canClearGuestLibrary);
    }

    return widget.isDesktop ? _buildDesktopContent(context, controller) : _buildMobileSection(context, controller);
  }

  String _librarySummary(List<Book> books, int bytes) {
    final count = '${books.length} ${maybePluralize(books.length, 'book')}';

    if (bytes == 0 || books.any((book) => !book.isPhysical && book.fileSize == null)) {
      return count;
    }

    return '$count · ${formatBytes(bytes)} of book files';
  }

  Widget _buildLocalLibrary(BuildContext context, String? summary, {required bool canClear}) {
    final colors = Theme.of(context).colorScheme;

    final rows = [
      SettingsRow(
        leading: Icon(Icons.library_books_outlined, color: colors.primary),
        label: 'Stored only on this device',
        value: summary,
      ),

      SettingsRow(
        leading: Icon(Icons.cloud_off_outlined, color: colors.onSurfaceVariant),
        label: 'Backups unavailable',
        value: 'Keep copies of your books outside Papyrus.',
      ),

      const Divider(height: Spacing.lg),

      Material(
        type: MaterialType.transparency,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
          minLeadingWidth: IconSizes.listItem,
          minTileHeight: TouchTargets.mobileRecommended,
          leading: const Icon(Icons.delete_outline),
          iconColor: colors.error,
          textColor: colors.error,
          title: const Text('Clear local library'),
          enabled: canClear,
          onTap: canClear ? () => _confirmClearLocalLibrary(context) : null,
        ),
      ),
    ];

    if (widget.isDesktop) {
      return SettingsCard(title: 'Library storage', children: rows);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showHeader) const SettingsSectionHeader(title: 'Storage'),
        ...rows,
      ],
    );
  }

  Widget _fileStorageUsage(StorageSyncController controller) {
    return FileStorageUsage(
      key: ValueKey((
        controller.isAuthenticated,
        controller.syncSettings.activeProfileKey,
        controller.authProvider.user?.userId,
        _storageRevision,
      )),
      controller: controller,
      isDesktop: widget.isDesktop,
    );
  }

  Widget _buildMobileSection(BuildContext context, StorageSyncController controller) {
    final clearAction = _clearAction(controller);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showHeader) const SettingsSectionHeader(title: 'Storage'),
        SettingsRow(
          label: 'Active server',
          value: controller.dataSyncLabel,
          onTap: () => _showManageSyncServersSheet(context),
        ),
        SettingsRow(label: 'Status', value: controller.statusLabel),
        SettingsRow(
          label: 'Last sync',
          value: controller.lastSyncLabel,
          trailing: _syncButton(controller),
        ),
        _fileStorageUsage(controller),
        if (controller.hasFailedMediaUploads)
          SettingsRow(
            label: 'Media uploads',
            value: controller.failedMediaUploadLabel,
            onTap: () => _retryFailedMediaUploads(context),
          ),
        SettingsRow(label: 'Manage servers', onTap: () => _showManageSyncServersSheet(context)),
        if (controller.canReconnect)
          SettingsRow(label: 'Reconnect', enabled: !_syncBusy(controller), onTap: () => _requestSync(controller)),
        if (controller.canClearAuthenticatedCache)
          SettingsRow(
            label: 'Clear local data',
            enabled: clearAction != null,
            onTap: clearAction,
          ),
      ],
    );
  }

  Widget _buildDesktopContent(BuildContext context, StorageSyncController controller) {
    final theme = Theme.of(context);
    final notice = controller.syncNotice;
    final usage = switch (controller.fileStorageFraction) {
      null => 'Quota unavailable',
      > 0 && < 0.01 => '<1% used',
      > 0.99 && < 1 => '>99% used',
      final fraction => '${(fraction * 100).round()}% used',
    };

    TableRow infoRow(String label, String value, {String? detail, Widget? action}) {
      final text = SelectableText(value, style: theme.textTheme.bodyMedium);

      return TableRow(
        children: [
          Container(
            constraints: const BoxConstraints(minHeight: _desktopRowHeight),
            alignment: AlignmentDirectional.centerStart,
            padding: const EdgeInsetsDirectional.only(top: Spacing.xs, bottom: Spacing.xs, end: Spacing.md),
            child: Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
          if (action != null)
            Row(
              children: [
                Flexible(child: text),
                action,
              ],
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Spacing.xs),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  text,
                  if (detail != null)
                    Text(detail, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
        ],
      );
    }

    return Column(
      children: [
        SettingsCard(
          key: const Key('profile-data-sync-card'),
          title: 'Data sync',
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
              child: Table(
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                columnWidths: const {0: IntrinsicColumnWidth()},
                children: [
                  infoRow('Active server', controller.dataSyncLabel),
                  infoRow('Status', controller.statusLabel, detail: notice),
                  if (controller.hasFailedMediaUploads) infoRow('Media uploads', controller.failedMediaUploadLabel),
                  infoRow('Last sync', controller.lastSyncLabel, action: _syncButton(controller)),
                  infoRow('File storage', usage),
                ],
              ),
            ),

            _fileStorageUsage(controller),
            Padding(
              padding: const EdgeInsets.fromLTRB(Spacing.sm, Spacing.xs, Spacing.sm, 0),
              child: OutlinedButtonTheme(
                data: OutlinedButtonThemeData(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, ComponentSizes.buttonHeightMobile),
                    padding: const EdgeInsets.symmetric(horizontal: Spacing.md, vertical: Spacing.sm),
                  ).merge(Theme.of(context).outlinedButtonTheme.style),
                ),
                child: Wrap(
                  spacing: Spacing.sm,
                  runSpacing: Spacing.sm,
                  alignment: WrapAlignment.start,
                  children: [
                    if (controller.canReconnect)
                      OutlinedButton.icon(
                        onPressed: _syncBusy(controller) ? null : () => _requestSync(controller),
                        icon: const Icon(Icons.sync, size: IconSizes.small),
                        label: const Text('Reconnect'),
                      ),
                    OutlinedButton.icon(
                      onPressed: () => _showManageSyncServersSheet(context),
                      icon: const Icon(Icons.dns_outlined, size: IconSizes.small),
                      label: const Text('Manage servers'),
                    ),
                    if (controller.hasFailedMediaUploads)
                      OutlinedButton.icon(
                        onPressed: () => _retryFailedMediaUploads(context),
                        icon: const Icon(Icons.refresh, size: IconSizes.small),
                        label: const Text('Retry uploads'),
                      ),
                    if (controller.canClearAuthenticatedCache)
                      OutlinedButton.icon(
                        onPressed: _clearAction(controller),
                        icon: const Icon(Icons.cleaning_services_outlined, size: IconSizes.small),
                        label: const Text('Clear local data'),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  StorageSyncController _storageSyncController(BuildContext context, List<Book> books) {
    return StorageSyncController(
      authProvider: context.watch<AuthProvider>(),
      powerSyncService: context.read<PapyrusPowerSyncService>(),
      syncSettings: context.watch<SyncSettingsProvider>(),
      syncState: context.watch<SyncState>(),
      fileStorageUsedBytes: books.fold<int>(0, (total, book) => total + (book.fileSize ?? 0)),
      mediaStorageUsage: context.watch<MediaUploadQueue>().storageUsage,
      failedMediaUploadCount: _failedMediaUploadCount(context.watch<MediaUploadQueue>()),
    );
  }

  int _failedMediaUploadCount(MediaUploadQueue queue) {
    return queue.pendingTasks.where((task) => task.status == MediaUploadTaskStatus.failed).length;
  }

  void _showManageSyncServersSheet(BuildContext context) {
    showModalBottomSheet(
      sheetAnimationStyle: AppMotion.animationStyle(context),
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => AppBottomSheet(
        header: Text('Sync servers', style: Theme.of(sheetContext).textTheme.titleMedium),
        contentPadding: EdgeInsets.zero,
        body: Consumer<SyncSettingsProvider>(
          builder: (context, settings, _) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: Icon(
                    settings.activeServerId == SyncSettingsProvider.officialServerId
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                  ),
                  title: const Text('Official server'),
                  subtitle: const Text('Papyrus-hosted data sync and file storage'),
                  onTap: () {
                    settings.selectServer(SyncSettingsProvider.officialServerId);
                    Navigator.pop(sheetContext);
                  },
                ),
                for (final server in settings.customServers)
                  ListTile(
                    leading: Icon(
                      settings.activeServerId == server.id ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    ),
                    title: Text(server.label),
                    subtitle: Text(server.canConnect ? server.url : 'Edit this server to use HTTPS'),
                    onTap: server.canConnect
                        ? () {
                            settings.selectServer(server.id);
                            Navigator.pop(sheetContext);
                          }
                        : null,
                    trailing: PopupMenuButton<String>(
                      popUpAnimationStyle: AppMotion.animationStyle(context),
                      onSelected: (value) {
                        if (value == 'edit') {
                          Navigator.pop(sheetContext);
                          unawaited(_showCustomServerDialog(context, server: server));
                        } else if (value == 'remove') {
                          settings.removeCustomServer(server.id);
                        }
                      },
                      itemBuilder: (context) => const [
                        PopupMenuItem(value: 'edit', child: Text('Edit')),
                        PopupMenuItem(value: 'remove', child: Text('Remove')),
                      ],
                    ),
                  ),
                ListTile(
                  leading: const Icon(Icons.add),
                  title: const Text('Add custom server'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    unawaited(_showCustomServerDialog(context));
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _showCustomServerDialog(BuildContext context, {CustomSyncServer? server}) async {
    final settings = context.read<SyncSettingsProvider>();
    final upgrading = server != null && !server.canConnect;
    final urlController = TextEditingController(text: upgrading ? server.secureUri.toString() : server?.url ?? '');
    final messenger = ScaffoldMessenger.of(context);
    final snackBarAnimationStyle = AppMotion.animationStyle(context);

    try {
      await showDialog<void>(
        animationStyle: AppMotion.animationStyle(context),
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(server == null ? 'Add custom server' : 'Edit custom server'),
          content: TextField(
            controller: urlController,
            readOnly: upgrading,
            decoration: InputDecoration(
              labelText: 'Server URL',
              helperText: upgrading ? 'Sign in again to reconnect your library.' : null,
              helperMaxLines: 2,
            ),
            keyboardType: TextInputType.url,
            autofocus: true,
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                try {
                  if (server == null) {
                    await settings.addCustomServer(urlController.text);
                  } else {
                    await settings.updateCustomServer(server.id, urlController.text);
                  }

                  if (dialogContext.mounted) {
                    Navigator.pop(dialogContext);
                  }
                } catch (error) {
                  messenger.showSnackBar(
                    snackBarAnimationStyle: snackBarAnimationStyle,
                    SnackBar(content: Text('Could not save server: $error')),
                  );
                }
              },
              child: const Text('Save'),
            ),
          ],
        ),
      );
    } finally {
      urlController.dispose();
    }
  }

  bool _syncBusy(StorageSyncController controller) {
    final sync = controller.syncState;
    return _requestingSync || sync.connecting || sync.uploading || sync.downloading;
  }

  Widget? _syncButton(StorageSyncController controller) {
    if (!controller.canReconnect) {
      return null;
    }

    final busy = _syncBusy(controller);
    return Material(
      type: MaterialType.transparency,
      child: SizedBox(
        width: widget.isDesktop ? TouchTargets.desktopMin : TouchTargets.mobileRecommended,
        height: widget.isDesktop ? _desktopRowHeight : TouchTargets.mobileRecommended,
        child: IconButton(
          tooltip: busy ? 'Sync in progress' : 'Sync now',
          padding: EdgeInsets.zero,
          color: Theme.of(context).colorScheme.primary,
          onPressed: busy ? null : () => _requestSync(controller),
          icon: busy
              ? const SizedBox.square(dimension: IconSizes.small, child: AppCircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.sync, size: IconSizes.action),
        ),
      ),
    );
  }

  Future<void> _requestSync(StorageSyncController controller) async {
    if (_syncBusy(controller) || !controller.canReconnect) {
      return;
    }

    setState(() => _requestingSync = true);

    try {
      await controller.reconnect();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          snackBarAnimationStyle: AppMotion.animationStyle(context),
          SnackBar(content: Text('Could not start sync: $error')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _requestingSync = false);
      }
    }
  }

  Future<void> _retryFailedMediaUploads(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final snackBarAnimationStyle = AppMotion.animationStyle(context);
    await context.read<MediaUploadQueue>().retryFailed();

    messenger.showSnackBar(
      snackBarAnimationStyle: snackBarAnimationStyle,
      const SnackBar(content: Text('Media uploads will retry on the next sync.')),
    );
  }

  Future<void> _confirmClearLocalLibrary(BuildContext context) async {
    final confirmed = await _confirmStorageAction(
      context,
      title: 'Clear local library?',
      message: 'You can’t undo this. Papyrus will delete all books, notes and reading data in this library.',
      actionLabel: 'Clear library',
      destructive: true,
    );

    if (!confirmed || !context.mounted) {
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    final snackBarAnimationStyle = AppMotion.animationStyle(context);

    try {
      final files = context.read<BookImportService>();
      final folders = context.read<WatchedFolders?>();
      final database = context.read<PapyrusPowerSyncService>();
      await folders?.suspend();

      try {
        await database.clearGuestLibrary(
          deleteFiles: (books) async {
            for (final book in books) {
              await files.deleteBookFile(book.id);
            }

            await files.clearCoverFiles(MediaStorageScope.localGuest);
            await folders?.clear();
          },
        );
      } finally {
        folders?.resume();
      }

      messenger.showSnackBar(
        snackBarAnimationStyle: snackBarAnimationStyle,
        const SnackBar(content: Text('Local library cleared.')),
      );
    } catch (error) {
      messenger.showSnackBar(
        snackBarAnimationStyle: snackBarAnimationStyle,
        SnackBar(content: Text('Could not clear local library: $error')),
      );
    }
  }

  VoidCallback? _clearAction(StorageSyncController controller) {
    final uploads = context.watch<MediaUploadQueue>();
    final scope = uploads.activeScope;
    if (_clearingCache || scope == null || !controller.matchesAccount(scope)) {
      return null;
    }

    return () => _confirmClearAuthenticatedCache(controller, uploads, scope);
  }

  Future<void> _confirmClearAuthenticatedCache(
    StorageSyncController controller,
    MediaUploadQueue uploads,
    MediaStorageScope scope,
  ) async {
    void checkAccount() {
      if (uploads.activeScope != scope || !controller.matchesAccount(scope)) {
        throw StateError('The active library changed. Reopen Storage and try again.');
      }
      if (uploads.pendingTasks.isNotEmpty) {
        throw StateError('Finish pending uploads before clearing local data.');
      }
    }

    final confirmed = await _confirmStorageAction(
      context,
      title: 'Clear local data?',
      message: 'This removes downloaded books from this device. Books will be downloaded again when you open them.',
      actionLabel: 'Clear',
    );

    if (!confirmed || !mounted || _clearingCache) {
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    final snackBarAnimationStyle = AppMotion.animationStyle(context);
    final statuses = context.read<BookStorageStatusController?>();
    Set<String>? affectedBooks;
    setState(() => _clearingCache = true);

    try {
      checkAccount();
      final powerSyncService = context.read<PapyrusPowerSyncService>();
      final importService = context.read<BookImportService>();
      final folders = context.read<WatchedFolders?>();
      await folders?.suspend();

      try {
        await powerSyncService.clearAuthenticatedCache(
          scope: scope,
          deleteFiles: (ids) async {
            checkAccount();
            affectedBooks = ids;
            await importService.clearCachedBookFiles(ids);
            checkAccount();
            await importService.clearCachedCovers(scope);
            checkAccount();
          },
        );
      } finally {
        folders?.resume();
      }
    } catch (error) {
      messenger.showSnackBar(
        snackBarAnimationStyle: snackBarAnimationStyle,
        SnackBar(content: Text('Could not clear local data: ${error is StateError ? error.message : error}')),
      );
    } finally {
      if (affectedBooks case final ids?) {
        statuses?.invalidateBooks(ids);
      }
      if (mounted) {
        setState(() {
          _clearingCache = false;
          if (affectedBooks != null) {
            _storageRevision++;
          }
        });
      }
    }
  }

  Future<bool> _confirmStorageAction(
    BuildContext context, {
    required String title,
    required String message,
    required String actionLabel,
    bool destructive = false,
  }) async {
    return await showDialog<bool>(
          animationStyle: AppMotion.animationStyle(context),
          context: context,
          builder: (dialogContext) => AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.all(Spacing.lg),
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                style: destructive
                    ? FilledButton.styleFrom(
                        backgroundColor: Theme.of(context).colorScheme.error,
                        foregroundColor: Theme.of(context).colorScheme.onError,
                      )
                    : null,
                child: Text(actionLabel),
              ),
            ],
          ),
        ) ??
        false;
  }
}
