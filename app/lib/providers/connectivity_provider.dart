import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:papyrus/auth/auth_repository.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/media/media_upload_queue.dart';
import 'package:papyrus/platform/network_status_io.dart'
    if (dart.library.js_interop) 'package:papyrus/platform/network_status_web.dart';
import 'package:papyrus/powersync/sync_state.dart';
import 'package:papyrus/providers/acquisition_availability_provider.dart';

enum ConnectionIssue {
  offline('Offline', 'Changes are saved on this device and will sync when you reconnect.'),
  server('Server unavailable', 'Unable to reach your server. Retrying automatically.'),
  sync('Sync delayed', 'Changes are saved on this device. Sync will retry automatically.'),
  uploads('Uploads delayed', 'Book and cover uploads will retry automatically.'),
  search('Online search unavailable', 'Papyrus will check again automatically.'),
  storage('Storage full', 'Free up space on your server, then retry uploads.'),
  file('File unavailable', 'Check that the original file is still on this device, then retry uploads.'),
  rejected('Upload failed', 'Your server could not accept a file. Check the file and retry uploads.');

  const ConnectionIssue(this.label, this.message);

  final String label;
  final String message;

  bool get unreachable => this == offline || this == server;
  bool get requiresAction => this == storage || this == file || this == rejected;
}

/// Monitors the current library. PowerSync owns transport reconnection.
class ConnectivityProvider extends ChangeNotifier with WidgetsBindingObserver {
  ConnectivityProvider({
    required this.uploads,
    required this.availability,
    required this.recover,
    this.offline = deviceIsOffline,
  }) {
    WidgetsBinding.instance.addObserver(this);
    uploads.addListener(_update);
    availability.addListener(_update);
  }

  final MediaUploadQueue uploads;
  final AcquisitionAvailabilityProvider availability;
  final Future<void> Function() recover;
  final Future<bool> Function() offline;

  AuthRepository? _repository;
  MediaStorageScope? _scope;
  StreamSubscription<SyncState>? _subscription;
  SyncState _sync = const SyncState();
  int _generation = 0;
  bool _foreground = true;
  bool _apiFailed = false;
  int _successfulRequests = 0;
  int _recoveries = 0;
  ConnectionIssue? _unreachable;
  Timer? _grace;
  Timer? _retry;
  Future<void>? _checking;
  int _attempt = 0;

  ConnectionIssue? _issue;
  ConnectionIssue? get issue => _issue;

  /// Changes when the API becomes reachable, even if sync is still catching up.
  int get recoveries => _recoveries;
  MediaStorageScope? get scope => _scope;

  void activate(MediaStorageScope scope, AuthRepository repository, Stream<SyncState> states) {
    if (_scope == scope && identical(_repository, repository)) {
      return;
    }

    deactivate();
    _scope = scope;
    _repository = repository;
    repository.onServiceUnavailable = _serviceFailed;
    repository.onServiceAvailable = _serviceAvailable;
    _subscription = states.listen(_syncChanged);
    _update();
  }

  void deactivate() {
    _generation++;
    unawaited(_subscription?.cancel());
    _subscription = null;
    _repository?.onServiceUnavailable = null;
    _repository?.onServiceAvailable = null;
    _repository = null;
    _scope = null;
    _checking = null;
    _sync = const SyncState();
    _apiFailed = false;
    _unreachable = null;
    _resetTimers();
    _publish(null);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    uploads.removeListener(_update);
    availability.removeListener(_update);
    deactivate();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;

    if (_foreground) {
      unawaited(check());
    } else {
      _retry?.cancel();
      _retry = null;
    }
  }

  void _syncChanged(SyncState state) {
    final restored = _syncDelayed && state.connected && !state.hasSyncError;
    _sync = state;

    if (restored && (_apiFailed || _issue != null || _needsWork)) {
      unawaited(check(refreshServices: true));
    }

    _update();
  }

  void _serviceFailed() {
    _apiFailed = true;
    _update();
  }

  void _serviceAvailable() {
    _successfulRequests++;

    if (!_apiFailed && _unreachable == null) {
      return;
    }

    _markReachable();

    if (_foreground && _checking == null) {
      _checking = _check(_generation, refreshServices: true);
    }
  }

  void _markReachable() {
    _apiFailed = false;
    _unreachable = null;
    _recoveries++;
    final previous = _issue;
    _update();

    // Account settings may need a refresh even while a separate sync issue remains.
    if (_issue == previous) {
      notifyListeners();
    }
  }

  bool get _syncDelayed => !_sync.connected || _sync.hasSyncError;

  bool get _needsWork => _sync.trackingDiscoveryFailed || availability.retryNeeded || uploads.needsRetry;

  ConnectionIssue? get _problem {
    if (_unreachable != null) {
      return _unreachable;
    }

    if (_syncDelayed) {
      return ConnectionIssue.sync;
    }

    if (uploads.needsRetry) {
      return ConnectionIssue.uploads;
    }

    if (availability.retryNeeded) {
      return ConnectionIssue.search;
    }

    if (_apiFailed) {
      return ConnectionIssue.server;
    }

    return null;
  }

  void _update() {
    if (_scope == null || uploads.activeScope != _scope) {
      return;
    }

    final problem = _problem;

    if (problem == null) {
      _resetTimers();
    } else {
      _scheduleRetry();
    }

    final action = uploads.uploadProblem;

    if (action != null) {
      _grace?.cancel();
      _grace = null;
      _publish(switch (action) {
        MediaUploadProblem.storage => ConnectionIssue.storage,
        MediaUploadProblem.file => ConnectionIssue.file,
        MediaUploadProblem.rejected => ConnectionIssue.rejected,
      });
    } else if (problem == null || _issue != null) {
      _publish(problem);
    } else {
      _grace ??= Timer(const Duration(seconds: 5), () {
        _grace = null;
        _publish(_problem);
      });
    }
  }

  void _publish(ConnectionIssue? issue) {
    if (_issue != issue) {
      _issue = issue;
      notifyListeners();
    }
  }

  void _resetTimers() {
    _grace?.cancel();
    _grace = null;
    _retry?.cancel();
    _retry = null;
    _attempt = 0;
  }

  void _scheduleRetry() {
    if (!_foreground || _checking != null || _retry != null) {
      return;
    }

    final seconds = min(60, 5 << min(_attempt, 4));
    final jitter = Random().nextInt(1000);
    // A live sync stream can survive an API outage without another connection event.
    final maxDelay = _unreachable == null ? 60000 : 15000;
    final delay = Duration(milliseconds: min(maxDelay, seconds * 1000 + jitter));

    _retry = Timer(delay, () {
      _retry = null;
      _attempt++;
      unawaited(check());
    });
  }

  Future<void> check({bool refreshServices = false}) {
    final repository = _repository;

    if (repository == null || !_foreground) {
      return Future.value();
    }

    return _checking ??= _check(_generation, probe: _probe(repository), refreshServices: refreshServices);
  }

  Future<void> _check(int generation, {Future<ConnectionIssue?>? probe, required bool refreshServices}) async {
    _retry?.cancel();
    _retry = null;
    final successes = _successfulRequests;
    final recoveries = _recoveries;

    try {
      final status = await probe;

      if (generation != _generation || !_foreground) {
        return;
      }

      // A newer authenticated response supersedes an older failed health check.
      if (status != null && successes == _successfulRequests) {
        _unreachable = status;
        return;
      }

      if (_apiFailed || _unreachable != null) {
        _markReachable();
      }

      if (refreshServices || _needsWork || recoveries != _recoveries) {
        await recover();
      }
    } catch (error) {
      if (generation == _generation) {
        _apiFailed = true;
      }
    } finally {
      if (generation == _generation) {
        _checking = null;
        _update();
      }
    }
  }

  Future<ConnectionIssue?> _probe(AuthRepository repository) async {
    try {
      if (await repository.apiClient.checkServerHealth()) {
        return null;
      }
    } catch (_) {
      // A failed request alone cannot tell us whether the device is offline.
    }

    return await offline() ? ConnectionIssue.offline : ConnectionIssue.server;
  }
}
