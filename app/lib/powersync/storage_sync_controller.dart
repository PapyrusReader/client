import 'package:intl/intl.dart';
import 'package:papyrus/powersync/powersync_service.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/media/media_models.dart';
import 'package:papyrus/media/media_storage_scope.dart';

class StorageSyncController {
  StorageSyncController({
    required this.authProvider,
    required this.powerSyncService,
    required this.syncSettings,
    required this.syncState,
    required this.fileStorageUsedBytes,
    this.failedMediaUploadCount = 0,
    this.mediaStorageUsage,
  });

  final AuthProvider authProvider;
  final PapyrusPowerSyncService powerSyncService;
  final SyncSettingsProvider syncSettings;
  final SyncState syncState;
  final int fileStorageUsedBytes;
  final int failedMediaUploadCount;
  final MediaStorageUsage? mediaStorageUsage;

  LibraryDatabaseMode? get databaseMode => powerSyncService.mode;

  bool get isGuest => authProvider.isOfflineMode || databaseMode == LibraryDatabaseMode.guest;
  bool get isAuthenticated => authProvider.isSignedIn && databaseMode == LibraryDatabaseMode.authenticated;
  bool get isSignedOut => !authProvider.isSignedIn && !authProvider.isOfflineMode;

  String get modeLabel {
    if (isGuest) {
      return 'Guest local';
    }

    if (isAuthenticated) {
      return 'Account synced';
    }

    return 'Signed out';
  }

  String get databaseLabel {
    switch (databaseMode) {
      case LibraryDatabaseMode.guest:
        return 'papyrus-guest.db';
      case LibraryDatabaseMode.authenticated:
        return 'Server-scoped account cache';
      case null:
        return 'No active library database';
    }
  }

  String get backendLabel {
    if (isAuthenticated) {
      return syncSettings.activeServerLabel;
    }

    if (isGuest) {
      return 'Local only';
    }

    return 'Not connected';
  }

  String get dataSyncLabel {
    if (isGuest) {
      return 'Data sync off';
    }

    return syncSettings.activeServerLabel;
  }

  bool get shouldShowServerSettings => !isGuest;

  String get fileStorageLabel {
    final usage = mediaStorageUsage;

    if (isAuthenticated && usage != null) {
      return syncSettings.fileStorageLabel(usedBytes: usage.usedBytes, quotaBytesOverride: usage.quotaBytes);
    }

    return syncSettings.fileStorageLabel(usedBytes: fileStorageUsedBytes);
  }

  String get fileStorageUsageLabel => switch (fileStorageFraction) {
    null => 'Quota unavailable',
    > 0 && < 0.01 => '<1% used',
    > 0.99 && < 1 => '>99% used',
    final fraction => '${(fraction * 100).round()}% used',
  };

  double? get fileStorageFraction => _storageFraction();

  /// Local copies overlap server storage. Pending uploads must not extend the quota fill.
  double? localFileStorageFraction(int bytes) => _storageFraction(localBytes: bytes);

  double? _storageFraction({int? localBytes}) {
    final usage = isAuthenticated ? mediaStorageUsage : null;
    final usedBytes = usage?.usedBytes ?? fileStorageUsedBytes;
    final quotaBytes = usage?.quotaBytes ?? syncSettings.fileStorageQuotaBytes;

    if (quotaBytes == null || quotaBytes <= 0) {
      return null;
    }

    final bytes = localBytes != null && localBytes < usedBytes ? localBytes : usedBytes;
    return (bytes / quotaBytes).clamp(0.0, 1.0);
  }

  String get statusLabel {
    if (isGuest) {
      return 'Guest local';
    }

    if (isSignedOut) {
      return 'Signed out';
    }

    if (syncState.uploadError != null || syncState.downloadError != null) {
      return 'Error';
    }

    if (syncState.connecting) {
      return 'Connecting';
    }

    if (syncState.uploading || syncState.downloading) {
      return 'Syncing';
    }

    if (syncState.connected) {
      return syncState.hasPendingWrites ? 'Waiting to sync' : 'Connected';
    }

    return 'Offline';
  }

  String get lastSyncLabel {
    final lastSync = syncState.lastSyncedAt;
    return lastSync == null ? 'No completed sync yet' : DateFormat.yMMMd().add_jms().format(lastSync.toLocal());
  }

  String? get syncNotice {
    final error = syncState.uploadError ?? syncState.downloadError;

    if (error != null) {
      return 'Sync error: $error';
    }

    return syncState.hasPendingWrites ? 'Changes will sync automatically' : null;
  }

  bool get canReconnect => isAuthenticated;
  bool get canClearGuestLibrary => databaseMode == LibraryDatabaseMode.guest;
  bool get canClearAuthenticatedCache => databaseMode == LibraryDatabaseMode.authenticated;
  bool matchesAccount(MediaStorageScope scope) =>
      isAuthenticated && scope.profileKey == syncSettings.activeProfileKey && scope.userId == authProvider.user?.userId;

  bool get hasFailedMediaUploads => failedMediaUploadCount > 0;

  String get failedMediaUploadLabel {
    if (failedMediaUploadCount == 1) {
      return '1 failed';
    }

    return '$failedMediaUploadCount failed';
  }

  Future<void> reconnect() => powerSyncService.reconnect();
}
