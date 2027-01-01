enum LibraryDatabaseMode { guest, authenticated }

class SyncState {
  final bool connected;
  final bool connecting;
  final bool uploading;
  final bool downloading;
  final bool hasPendingWrites;
  final bool trackingDiscoveryFailed;
  final DateTime? lastSyncedAt;
  final Object? uploadError;
  final Object? downloadError;

  // A checkpoint request can leave an upload error behind until the next write.
  bool get hasSyncError =>
      trackingDiscoveryFailed || downloadError != null || (hasPendingWrites && uploadError != null);

  const SyncState({
    this.connected = false,
    this.connecting = false,
    this.uploading = false,
    this.downloading = false,
    this.hasPendingWrites = false,
    this.trackingDiscoveryFailed = false,
    this.lastSyncedAt,
    this.uploadError,
    this.downloadError,
  });
}
