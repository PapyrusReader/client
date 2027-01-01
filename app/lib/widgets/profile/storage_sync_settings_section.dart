import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/services/library_backup.dart';
import 'package:papyrus/widgets/shared/error_feedback.dart';
import 'package:papyrus/widgets/profile/custom_server_dialog.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/folders/watched_folders.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/powersync/storage_sync_controller.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/connectivity_provider.dart';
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

enum _BackupStage { waiting, checking, restoring, exporting, saving }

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
  String? _requestingSyncProfile;
  String? _failedSyncProfile;
  bool _clearLibraryFailed = false;
  _BackupStage? _backupStage;
  final _backupProgress = ValueNotifier<double?>(null);
  String? _backupError;
  ({MediaStorageScope scope, String message})? _cacheError;

  Widget? _cacheFeedback(StorageSyncController controller) {
    final error = _cacheError;
    return error != null && controller.matchesAccount(error.scope) ? InlineError(error.message) : null;
  }

  bool _clearingCache = false;
  int _storageRevision = 0;

  @override
  void dispose() {
    _backupProgress.dispose();
    super.dispose();
  }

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

    return _buildDataSync(context, controller);
  }

  String _librarySummary(List<Book> books, int bytes) {
    if (books.any((book) => !book.isPhysical && book.fileSize == null)) {
      return 'Device usage unavailable';
    }

    return '${formatBytes(bytes)} on this device';
  }

  Widget _buildLocalLibrary(BuildContext context, String? summary, {required bool canClear}) {
    final idle = _backupStage == null;
    final ready = canClear && summary != null && idle && context.read<AuthProvider>().isOfflineMode;

    final rows = [
      SettingsRow(label: 'File storage', value: summary),
      ..._backupRows(ready),

      _clearLocalData(canClear && idle ? () => _confirmClearLocalLibrary(context) : null),
      if (_clearLibraryFailed) const InlineError('Could not clear local data. Try again.'),
    ];

    return _storageSection(rows);
  }

  List<Widget> _backupRows(bool ready, {MediaStorageScope? account}) => [
    for (final restore in [false, true]) _backupRow(restore: restore, ready: ready, account: account),
    if (_backupError case final error?) InlineError(error),
  ];

  Widget _backupRow({required bool restore, required bool ready, required MediaStorageScope? account}) {
    final status = switch ((restore, _backupStage)) {
      (false, _BackupStage.exporting) => 'Exporting backup…',
      (false, _BackupStage.saving) => 'Saving backup…',
      (true, _BackupStage.checking) => 'Checking backup…',
      (true, _BackupStage.restoring) => 'Restoring backup…',
      _ => null,
    };

    return SettingsRow(
      label: status ?? (restore ? 'Restore backup' : 'Export backup'),
      value: restore
          ? 'Replace your library with a Papyrus backup.'
          : 'Save your books and reading data in an unencrypted ZIP file.',
      enabled: ready,
      dimWhenDisabled: status == null,
      onTap: () => _runBackup(restore: restore, account: account),
      trailing: status == null ? null : _backupIndicator(status),
    );
  }

  Widget _backupIndicator(String status) {
    return SizedBox.square(
      dimension: IconSizes.medium,
      child: Padding(
        padding: const EdgeInsets.all(Spacing.xs),
        child: ValueListenableBuilder<double?>(
          valueListenable: _backupProgress,
          builder: (context, progress, _) => AppCircularProgressIndicator(
            value: progress,
            strokeWidth: 2,
            backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
            semanticsLabel: status,
          ),
        ),
      ),
    );
  }

  Widget _storageSection(List<Widget> rows, {Key? key}) {
    if (widget.isDesktop) {
      return SettingsCard(key: key, children: rows);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showHeader) const SettingsSectionHeader(title: 'Storage'),
        ...rows,
      ],
    );
  }

  Widget _clearLocalData(VoidCallback? onTap) => SettingsDestructiveAction(label: 'Clear local data', onTap: onTap);

  Widget _buildDataSync(BuildContext context, StorageSyncController controller) {
    final issue = context.watch<ConnectivityProvider?>()?.issue;
    final notice = issue?.message ?? controller.syncNotice;
    final profile = controller.syncSettings.activeProfileKey;
    final scope = context.watch<MediaUploadQueue>().activeScope;

    final rows = <Widget>[
      SettingsRow(
        label: 'Status',
        value: _requestingSyncProfile == profile ? 'Reconnecting…' : issue?.label ?? controller.statusLabel,
      ),
      if (notice != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Spacing.sm),
          child: Text(notice, style: Theme.of(context).textTheme.bodySmall),
        ),
      SettingsRow(label: 'Last sync', value: controller.lastSyncLabel),
      SettingsRow(label: 'File storage', value: controller.fileStorageUsageLabel),
      FileStorageUsage(
        key: ValueKey((controller.isAuthenticated, profile, controller.authProvider.user?.userId, _storageRevision)),
        controller: controller,
      ),
      SettingsRow(
        label: 'Active server',
        enabled: _backupStage == null,
        value: controller.dataSyncLabel,
        onTap: () => _showSyncServersSheet(context),
      ),
      if (controller.hasFailedMediaUploads)
        SettingsRow(
          label: 'Retry uploads',
          value: controller.failedMediaUploadLabel,
          onTap: () => _retryFailedMediaUploads(context),
        ),
      if (controller.canReconnect) _reconnectRow(controller),
      if (_failedSyncProfile == profile)
        const InlineError('Could not start sync. Check your connection and try again.'),
      if (controller.isAuthenticated && scope != null && controller.matchesAccount(scope))
        ..._backupRows(_backupStage == null && !_clearingCache, account: scope),
      if (controller.canClearAuthenticatedCache) _clearLocalData(_clearAction(controller)),
      ?_cacheFeedback(controller),
    ];

    return _storageSection(rows, key: const Key('profile-data-sync-card'));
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

  void _showSyncServersSheet(BuildContext context) {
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
    await showDialog<void>(
      animationStyle: AppMotion.animationStyle(context),
      context: context,
      builder: (_) => CustomServerDialog(settings: settings, server: server),
    );
  }

  bool _syncBusy(StorageSyncController controller) {
    final sync = controller.syncState;
    return _requestingSyncProfile != null || sync.connecting || sync.uploading || sync.downloading;
  }

  Widget _reconnectRow(StorageSyncController controller) {
    final busy = _syncBusy(controller);

    return Tooltip(
      message: busy ? 'Sync in progress' : 'Sync now',
      child: SettingsRow(
        label: 'Reconnect',
        enabled: !busy,
        dimWhenDisabled: false,
        onTap: () => _requestSync(controller),
      ),
    );
  }

  Future<void> _requestSync(StorageSyncController controller) async {
    if (_syncBusy(controller) || !controller.canReconnect) {
      return;
    }

    final profile = controller.syncSettings.activeProfileKey;
    setState(() {
      _requestingSyncProfile = profile;
      _failedSyncProfile = null;
    });

    try {
      final connectivity = context.read<ConnectivityProvider?>();

      await Future.wait([
        if (connectivity != null) connectivity.check(refreshServices: true),
        if (!controller.syncState.connected ||
            connectivity?.issue == null ||
            connectivity?.issue == ConnectionIssue.sync)
          controller.reconnect(),
      ]);
    } catch (_) {
      if (mounted) {
        setState(() => _failedSyncProfile = profile);
      }
    } finally {
      if (mounted) {
        setState(() => _requestingSyncProfile = null);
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

  Future<Uint8List?> _transferAccountBackup(
    MediaStorageScope account,
    Uint8List? archive,
    bool Function() current,
  ) async {
    final auth = context.read<AuthProvider>();
    final files = context.read<BookImportService>();
    final uploads = context.read<MediaUploadQueue>();
    final database = context.read<PapyrusPowerSyncService>();
    void checkUploads() {
      if (!current()) throw StateError('The active library changed.');
      if (uploads.pendingTasks.isNotEmpty) {
        throw const BackupFailure('Finish uploading your books and covers before backing up or restoring.');
      }
    }

    if (archive == null) {
      await database.checkAccountBackup(account);
      checkUploads();
      final bytes = await auth.exportBackup(account);
      if (!current()) return null;
      await VerifiedBackup.open(bytes, files);
      return bytes;
    }

    await database.restoreAccountBackup(
      scope: account,
      replace: (attempt) {
        checkUploads();
        return auth.restoreBackup(account, archive, attempt);
      },
    );

    if (current()) {
      setState(() => _storageRevision++);
      // Usage is informational and can refresh after the restore completes.
      uploads.refreshUsage(auth.fetchMediaUsage).ignore();
    }
    return null;
  }

  Future<void> _runBackup({required bool restore, required MediaStorageScope? account}) async {
    if (_backupStage != null) {
      return;
    }

    final auth = context.read<AuthProvider>();
    final database = context.read<PapyrusPowerSyncService>();
    final folders = context.read<WatchedFolders?>();
    final repository = database.scopedBooks;
    final uploads = context.read<MediaUploadQueue>();
    final settings = context.read<SyncSettingsProvider>();
    final files = context.read<BookImportService>();
    bool current() =>
        mounted &&
        repository.isCurrent &&
        (account == null
            ? auth.isOfflineMode && !auth.isDeletingGuestAccount
            : auth.isSignedIn &&
                  auth.user?.userId == account.userId &&
                  settings.activeProfileKey == account.profileKey &&
                  uploads.activeScope == account);

    final service = LibraryBackup(
      database,
      files,
      onProgress: (progress) {
        if (mounted) {
          _backupProgress.value = progress;
        }
      },
    );

    _backupProgress.value = null;
    setState(() {
      _backupStage = restore ? _BackupStage.waiting : _BackupStage.exporting;
      _backupError = null;
    });

    try {
      final backup = restore ? await _chooseBackup(current) : null;

      if ((restore && backup == null) || !current()) {
        return;
      }

      Uint8List? bytes;

      if (backup != null) {
        setState(() => _backupStage = _BackupStage.restoring);
      }

      try {
        await folders?.suspend();

        if (!current()) {
          return;
        }

        if (account != null) {
          bytes = await _transferAccountBackup(account, backup?.bytes, current);
        } else if (backup != null) {
          await service.restore(backup.verified);
        } else {
          bytes = await service.export();
        }
      } finally {
        folders?.resume();
      }

      if (current() && bytes != null) {
        _backupProgress.value = null;
        setState(() => _backupStage = _BackupStage.saving);
        final date = DateFormat('yyyy-MM-dd-HHmmss').format(DateTime.now());
        final result = await FilePicker.saveFile(
          fileName: 'papyrus-$date.zip',
          mimeType: 'application/zip',
          bytes: bytes,
        );

        if (result == null && !kIsWeb) {
          return;
        }
      }

      if (mounted && current()) {
        final message = restore ? 'Library restored.' : (kIsWeb ? 'Backup download started.' : 'Backup saved.');
        ScaffoldMessenger.of(context).showSnackBar(
          snackBarAnimationStyle: AppMotion.animationStyle(context),
          SnackBar(content: Text(message)),
        );
      }
    } catch (error) {
      if (current()) {
        setState(
          () => _backupError = switch (error) {
            BackupFailure() => error.message,
            AuthApiException(statusCode: 404 || 405) => 'This server doesn’t support library backups yet.',
            AuthApiException(statusCode: 409 || 429) => error.message,
            StateError() when account != null => error.message,
            _ when account != null =>
              'Couldn’t ${restore ? 'restore' : 'export'} the backup. Check your connection and available storage.',
            _ => 'Couldn’t ${restore ? 'restore' : 'export'} the backup. Check available storage and try again.',
          },
        );
      }
    } finally {
      if (mounted) {
        setState(() => _backupStage = null);
      }
    }
  }

  Future<({VerifiedBackup verified, Uint8List bytes})?> _chooseBackup(bool Function() current) async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['zip']);

    if (files.isEmpty || !mounted) {
      return null;
    }

    setState(() => _backupStage = _BackupStage.checking);
    await WidgetsBinding.instance.endOfFrame;

    if (!mounted) {
      return null;
    }

    final storage = context.read<BookImportService>();
    final bytes = await files.single.readAsBytes();
    final backup = await VerifiedBackup.open(bytes, storage);

    if (!mounted || !current()) {
      return null;
    }

    setState(() => _backupStage = _BackupStage.waiting);
    final count = backup.bookCount;
    final confirmed = await _confirmStorageAction(
      context,
      title: 'Restore backup?',
      message:
          'This backup contains $count ${maybePluralize(count, 'book')}. '
          'Restoring it will replace all books and reading data in your library. You can’t undo this.',
      actionLabel: 'Restore',
      destructive: true,
    );

    return confirmed ? (verified: backup, bytes: bytes) : null;
  }

  Future<void> _confirmClearLocalLibrary(BuildContext context) async {
    final confirmed = await _confirmStorageAction(
      context,
      title: 'Clear local data?',
      message: 'You can’t undo this. Papyrus will delete all books, notes and reading data in this library.',
      actionLabel: 'Clear',
      destructive: true,
    );

    if (!confirmed || !context.mounted) {
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    final snackBarAnimationStyle = AppMotion.animationStyle(context);

    setState(() => _clearLibraryFailed = false);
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
        const SnackBar(content: Text('Local data cleared.')),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _clearLibraryFailed = true);
      }
    }
  }

  VoidCallback? _clearAction(StorageSyncController controller) {
    final uploads = context.watch<MediaUploadQueue>();
    final scope = uploads.activeScope;
    if (_clearingCache || _backupStage != null || scope == null || !controller.matchesAccount(scope)) {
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
      destructive: true,
    );

    if (!confirmed || !mounted || _clearingCache) {
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    final snackBarAnimationStyle = AppMotion.animationStyle(context);
    final statuses = context.read<BookStorageStatusController?>();
    Set<String>? affectedBooks;
    setState(() {
      _clearingCache = true;
      _cacheError = null;
    });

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
      if (!mounted) {
        return;
      }

      if (controller.matchesAccount(scope) && uploads.activeScope == scope) {
        _cacheError = (
          scope: scope,
          message: error is StateError ? error.message : 'Could not clear local data. Try again.',
        );
      } else {
        messenger.showSnackBar(
          snackBarAnimationStyle: snackBarAnimationStyle,
          const SnackBar(content: Text('The active library changed. Reopen Storage and try again.')),
        );
      }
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
