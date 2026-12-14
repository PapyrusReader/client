Future<void> withLibraryViewLock(String key, Future<void> Function() write) => write();
