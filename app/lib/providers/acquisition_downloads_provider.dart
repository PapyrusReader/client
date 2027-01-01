import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:papyrus/acquisition/acquisition_downloads_gateway.dart';
import 'package:papyrus/auth/auth_api_client.dart';

export 'package:papyrus/acquisition/acquisition_downloads_gateway.dart';
import 'package:papyrus/acquisition/acquisition_models.dart';
import 'package:papyrus/acquisition/acquisition_user_messages.dart';

class AcquisitionDownloadsProvider extends ChangeNotifier with WidgetsBindingObserver {
  AcquisitionDownloadsGateway? _gateway;
  final Duration visiblePollingInterval;
  final Duration foregroundPollingInterval;
  final Map<String, AcquisitionJob> _jobs = {};
  final Set<String> _selectedJobIds = {};
  final Set<String> _selectedReleaseTokens = {};

  Timer? _pollTimer;
  List<AcquisitionEndpoint> _endpoints = const [];
  List<TorrentRelease> _remoteResults = const [];
  Map<String, String> _submissionErrorsByReleaseToken = const {};
  String? _remoteQuery;
  String? _searchError;
  String? _error;
  bool _isLoadingJobs = false;
  bool _isSearching = false;
  bool _isSubmitting = false;
  bool _isMutatingJobs = false;
  bool _serverManagedDownloadsReady = true;
  bool _isLibraryVisible = false;
  bool _isForeground = true;
  bool _disposed = false;
  bool _discoveryRefreshScheduled = false;
  bool _discoveryRefreshRequiresLibraryVisibility = true;
  int _generation = 0;
  int _remoteStateGeneration = 0;
  int _submissionGeneration = 0;
  int _jobMutationGeneration = 0;
  int _jobStateRevision = 0;

  AcquisitionDownloadsProvider({
    AcquisitionDownloadsGateway? gateway,
    Duration? pollingInterval,
    Duration visiblePollingInterval = const Duration(seconds: 2),
    Duration foregroundPollingInterval = const Duration(seconds: 10),
  }) : _gateway = gateway,
       visiblePollingInterval = pollingInterval ?? visiblePollingInterval,
       foregroundPollingInterval = pollingInterval ?? foregroundPollingInterval {
    WidgetsBinding.instance.addObserver(this);

    _isForeground = switch (WidgetsBinding.instance.lifecycleState) {
      null || AppLifecycleState.resumed => true,
      _ => false,
    };
  }

  List<AcquisitionJob> get jobs {
    final values = _jobs.values.toList();

    values.sort((a, b) {
      final left = a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final right = b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return right.compareTo(left);
    });

    return values;
  }

  AcquisitionJob? jobById(String jobId) => _jobs[jobId];

  Map<String, AcquisitionJob> get jobsByBookId => {
    for (final job in _jobs.values)
      if (job.bookId != null && job.status != AcquisitionJobStatus.completed) job.bookId!: job,
  };

  List<TorrentRelease> get remoteResults => List.unmodifiable(_remoteResults);

  List<AcquisitionEndpoint> get downloadClients => _endpoints
      .where(
        (endpoint) =>
            endpoint.enabled &&
            endpoint.kind == AcquisitionEndpointKind.qbittorrent &&
            endpoint.downloadRoot?.isNotEmpty == true,
      )
      .toList();

  Set<String> get selectedJobIds => Set.unmodifiable(_selectedJobIds);

  Set<String> get selectedReleaseTokens => Set.unmodifiable(_selectedReleaseTokens);

  Map<String, String> get submissionErrorsByReleaseToken => _submissionErrorsByReleaseToken;

  List<String> get submissionErrors => List.unmodifiable(_submissionErrorsByReleaseToken.values);

  String? get remoteQuery => _remoteQuery;

  String? get searchError => _searchError;

  String? get error => _error;

  bool get isLoadingJobs => _isLoadingJobs;

  bool get isSearching => _isSearching;

  bool get isSubmitting => _isSubmitting;

  bool get isMutatingJobs => _isMutatingJobs;

  bool get isConfigured => _gateway != null;

  bool get isManagedAcquisitionReady {
    final hasIndexer = _endpoints.any((endpoint) => endpoint.enabled && endpoint.kind.isIndexer);
    return _serverManagedDownloadsReady && hasIndexer && downloadClients.isNotEmpty;
  }

  int get activeCount => _jobs.values.where((job) => job.isActive).length;

  int get attentionCount => _jobs.values.where((job) => job.requiresAttention).length;

  void setServerManagedDownloadsReady(bool ready) {
    if (_serverManagedDownloadsReady == ready || _disposed) {
      return;
    }

    _serverManagedDownloadsReady = ready;
    _notifyListeners();
  }

  void setLibraryVisible(bool visible) {
    if (_isLibraryVisible == visible || _disposed) {
      return;
    }

    _isLibraryVisible = visible;

    if (visible && _isForeground) {
      _scheduleDiscoveryRefresh(requireLibraryVisibility: true);
    } else {
      _schedulePolling();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final isForeground = state == AppLifecycleState.resumed;

    if (_isForeground == isForeground || _disposed) {
      return;
    }

    _isForeground = isForeground;

    if (isForeground) {
      _scheduleDiscoveryRefresh(requireLibraryVisibility: false);
    } else {
      _schedulePolling();
    }
  }

  void setGateway(AcquisitionDownloadsGateway? gateway) {
    if (identical(_gateway, gateway) || _disposed) {
      return;
    }

    _generation += 1;
    _remoteStateGeneration += 1;
    _submissionGeneration += 1;
    _jobMutationGeneration += 1;
    _pollTimer?.cancel();
    _gateway?.close();
    _gateway = gateway;
    _clearJobs();
    _endpoints = const [];
    _selectedJobIds.clear();
    _remoteResults = const [];
    _selectedReleaseTokens.clear();
    _submissionErrorsByReleaseToken = const {};
    _remoteQuery = null;
    _searchError = null;
    _error = null;
    _isLoadingJobs = false;
    _isSearching = false;
    _isSubmitting = false;
    _isMutatingJobs = false;
    _notifyListeners();

    if (gateway != null) {
      unawaited(refreshConfiguration());
      unawaited(refreshJobs());
    }
  }

  Future<void> refreshConfiguration() async {
    final gateway = _gateway;

    if (gateway == null || _disposed) {
      return;
    }

    final generation = _generation;

    try {
      final endpoints = await gateway.listEndpoints();

      if (!_isCurrent(gateway, generation)) {
        return;
      }

      _endpoints = List.unmodifiable(endpoints);
      _error = null;
    } catch (error) {
      if (_isCurrent(gateway, generation)) {
        if (!isServiceUnavailable(error)) {
          _endpoints = const [];
        }

        _error = configurationErrorMessage(error);
      }
    }

    if (_isCurrent(gateway, generation)) {
      _notifyListeners();
    }
  }

  Future<void> refreshJobs() async {
    final gateway = _gateway;

    if (gateway == null || _isLoadingJobs || _disposed) {
      return;
    }

    final generation = _generation;
    final jobStateRevision = _jobStateRevision;
    var serviceUnavailable = false;
    _pollTimer?.cancel();
    _isLoadingJobs = true;
    _notifyListeners();

    try {
      final jobs = await _loadJobs(gateway, generation);

      if (!_isCurrent(gateway, generation) || _jobStateRevision != jobStateRevision) {
        return;
      }

      _replaceJobs(jobs);
      _selectedJobIds.removeWhere((jobId) => !_jobs.containsKey(jobId));
      _error = null;
    } catch (error) {
      if (_isCurrent(gateway, generation)) {
        serviceUnavailable = isServiceUnavailable(error);
        _error = jobRefreshErrorMessage(error);
      }
    } finally {
      if (_isCurrent(gateway, generation)) {
        _isLoadingJobs = false;

        // Connectivity recovery refreshes jobs once the server responds again.
        if (!serviceUnavailable) {
          _schedulePolling();
        }

        _notifyListeners();
      }
    }
  }

  Future<List<AcquisitionJob>> _loadJobs(AcquisitionDownloadsGateway gateway, int generation) async {
    const limit = 100;
    final jobs = <AcquisitionJob>[];

    while (_isCurrent(gateway, generation)) {
      final page = await gateway.listJobs(limit: limit, offset: jobs.length);
      jobs.addAll(page.items);

      if (page.items.isEmpty || jobs.length >= page.total) {
        break;
      }
    }

    return jobs;
  }

  Future<void> searchRemote(String query, {List<String>? endpointIds}) async {
    final gateway = _gateway;
    final normalized = query.trim();

    if (normalized.isEmpty) {
      clearRemoteResults();
      return;
    }

    if (gateway == null || _disposed || (_isSearching && normalized == _remoteQuery)) {
      return;
    }

    final generation = _generation;
    _remoteStateGeneration += 1;
    _submissionGeneration += 1;
    final remoteStateGeneration = _remoteStateGeneration;
    _isSubmitting = false;
    _isSearching = true;
    _remoteQuery = normalized;
    _remoteResults = const [];
    _selectedReleaseTokens.clear();
    _submissionErrorsByReleaseToken = const {};
    _searchError = null;
    _notifyListeners();

    try {
      final results = await gateway.search(normalized, endpointIds: endpointIds);

      if (!_isCurrentRemoteState(gateway, generation, remoteStateGeneration)) {
        return;
      }

      _remoteResults = List.unmodifiable(results);
    } catch (error) {
      if (_isCurrentRemoteState(gateway, generation, remoteStateGeneration)) {
        _remoteResults = const [];
        _searchError = searchErrorMessage(error);
      }
    } finally {
      if (_isCurrentRemoteState(gateway, generation, remoteStateGeneration)) {
        _isSearching = false;
        _notifyListeners();
      }
    }
  }

  void setRemoteResults(String query, List<TorrentRelease> results) {
    if (_disposed) {
      return;
    }

    _remoteStateGeneration += 1;
    _submissionGeneration += 1;
    _remoteQuery = query;
    _remoteResults = List.unmodifiable(results);
    _selectedReleaseTokens.clear();
    _submissionErrorsByReleaseToken = const {};
    _searchError = null;
    _isSearching = false;
    _isSubmitting = false;
    _notifyListeners();
  }

  void clearRemoteResults() {
    if (_disposed) {
      return;
    }

    _remoteStateGeneration += 1;
    _submissionGeneration += 1;
    _remoteQuery = null;
    _remoteResults = const [];
    _selectedReleaseTokens.clear();
    _submissionErrorsByReleaseToken = const {};
    _searchError = null;
    _isSearching = false;
    _isSubmitting = false;
    _notifyListeners();
  }

  void toggleReleaseSelection(String releaseToken) {
    if (_disposed) {
      return;
    }

    if (!_selectedReleaseTokens.add(releaseToken)) {
      _selectedReleaseTokens.remove(releaseToken);
    }

    _notifyListeners();
  }

  void selectAllRemoteReleases() {
    if (_disposed) {
      return;
    }

    _selectedReleaseTokens
      ..clear()
      ..addAll(_remoteResults.map((release) => release.releaseToken));

    _notifyListeners();
  }

  void clearReleaseSelection() {
    if (_disposed) {
      return;
    }

    _selectedReleaseTokens.clear();
    _notifyListeners();
  }

  void toggleJobSelection(String jobId) {
    if (_disposed) {
      return;
    }

    if (!_selectedJobIds.add(jobId)) {
      _selectedJobIds.remove(jobId);
    }

    _notifyListeners();
  }

  void clearJobSelection() {
    if (_disposed) {
      return;
    }

    _selectedJobIds.clear();
    _notifyListeners();
  }

  void selectJobs(Iterable<String> jobIds) {
    if (_disposed) {
      return;
    }

    _selectedJobIds.addAll(jobIds);
    _notifyListeners();
  }

  void retainJobSelection(Set<String> selectableJobIds) {
    if (_disposed) {
      return;
    }

    final previousCount = _selectedJobIds.length;
    _selectedJobIds.removeWhere((jobId) => !selectableJobIds.contains(jobId));

    if (_selectedJobIds.length != previousCount) {
      _notifyListeners();
    }
  }

  Future<AcquisitionSubmissionOutcome> submitSelectedReleases(String endpointId) async {
    final gateway = _gateway;

    if (gateway == null || _selectedReleaseTokens.isEmpty || _isSubmitting || _disposed) {
      return AcquisitionSubmissionOutcome(successfulCount: 0, failuresByReleaseToken: const {});
    }

    final generation = _generation;
    final remoteStateGeneration = _remoteStateGeneration;
    final submissionGeneration = ++_submissionGeneration;
    final selected = _remoteResults.where((release) => _selectedReleaseTokens.contains(release.releaseToken)).toList();

    if (selected.isEmpty) {
      return AcquisitionSubmissionOutcome(successfulCount: 0, failuresByReleaseToken: const {});
    }

    _isSubmitting = true;
    _submissionErrorsByReleaseToken = const {};
    _notifyListeners();

    try {
      final response = await gateway.submitReleaseBatch(endpointId: endpointId, releases: selected);

      if (!_isCurrentRemoteState(gateway, generation, remoteStateGeneration)) {
        return AcquisitionSubmissionOutcome(successfulCount: 0, failuresByReleaseToken: const {});
      }

      final resultIndexes = <int>{};
      final successfulReleaseTokens = <String>{};
      final failuresByReleaseToken = <String, String>{};
      var successfulCount = 0;

      for (final item in response.items) {
        if (item.index < 0 || item.index >= selected.length || resultIndexes.contains(item.index)) {
          continue;
        }

        if (item.job == null && item.error == null) {
          continue;
        }

        resultIndexes.add(item.index);
        final releaseToken = selected[item.index].releaseToken;

        if (item.job case final job?) {
          _setJob(job);
          successfulReleaseTokens.add(releaseToken);
          successfulCount += 1;
        } else {
          failuresByReleaseToken[releaseToken] = submissionErrorMessage(item.error);
        }
      }

      for (var index = 0; index < selected.length; index += 1) {
        if (!resultIndexes.contains(index)) {
          failuresByReleaseToken[selected[index].releaseToken] =
              'The download client did not return a result for this release.';
        }
      }

      if (_remoteStateGeneration == remoteStateGeneration) {
        _selectedReleaseTokens.removeAll(successfulReleaseTokens);
        _selectedReleaseTokens.addAll(failuresByReleaseToken.keys);
        _submissionErrorsByReleaseToken = Map.unmodifiable(failuresByReleaseToken);
      }

      _schedulePolling();

      return AcquisitionSubmissionOutcome(
        successfulCount: successfulCount,
        failuresByReleaseToken: failuresByReleaseToken,
      );
    } catch (error) {
      if (_isCurrentRemoteState(gateway, generation, remoteStateGeneration)) {
        final failuresByReleaseToken = {
          for (final release in selected) release.releaseToken: submissionErrorMessage(error.toString()),
        };

        _selectedReleaseTokens.addAll(failuresByReleaseToken.keys);
        _submissionErrorsByReleaseToken = Map.unmodifiable(failuresByReleaseToken);
        return AcquisitionSubmissionOutcome(successfulCount: 0, failuresByReleaseToken: failuresByReleaseToken);
      }
    } finally {
      if (_isCurrentRemoteState(gateway, generation, remoteStateGeneration) &&
          submissionGeneration == _submissionGeneration) {
        _isSubmitting = false;
        _notifyListeners();
      }
    }

    return AcquisitionSubmissionOutcome(successfulCount: 0, failuresByReleaseToken: const {});
  }

  Future<AcquisitionJobFilesResult> listJobFiles(String jobId) async {
    final gateway = _gateway;

    if (gateway == null || _disposed) {
      return const AcquisitionJobFilesResult.failure('Could not load download files. Try again.');
    }

    final generation = _generation;

    try {
      final files = await gateway.listJobFiles(jobId);

      if (_isCurrent(gateway, generation)) {
        final hadError = _error != null;
        _error = null;

        if (hadError) {
          _notifyListeners();
        }

        return AcquisitionJobFilesResult.success(files);
      }
    } catch (error) {
      if (_isCurrent(gateway, generation)) {
        final message = listDownloadFilesErrorMessage(error);
        _error = message;
        _notifyListeners();
        return AcquisitionJobFilesResult.failure(message);
      }
    }

    return const AcquisitionJobFilesResult.failure('Could not load download files. Try again.');
  }

  Future<AcquisitionJobActionOutcome> selectJobFile(String jobId, int fileIndex) async {
    final gateway = _gateway;

    if (gateway == null || _disposed) {
      return const AcquisitionJobActionOutcome.ignored();
    }

    final generation = _generation;

    try {
      final job = await gateway.selectJobFile(jobId, fileIndex);

      if (_isCurrent(gateway, generation)) {
        _replaceJob(job);
        return const AcquisitionJobActionOutcome.success();
      }
    } catch (error) {
      if (_isCurrent(gateway, generation)) {
        final message = selectDownloadFileErrorMessage(error);
        _error = message;
        _notifyListeners();
        return AcquisitionJobActionOutcome.failure(message);
      }
    }

    return const AcquisitionJobActionOutcome.ignored();
  }

  Future<AcquisitionJobActionOutcome> retryJobImport(String jobId) async {
    final gateway = _gateway;

    if (gateway == null || _disposed) {
      return const AcquisitionJobActionOutcome.ignored();
    }

    final generation = _generation;

    try {
      final job = await gateway.retryJobImport(jobId);

      if (_isCurrent(gateway, generation)) {
        _replaceJob(job);
        return const AcquisitionJobActionOutcome.success();
      }
    } catch (error) {
      if (_isCurrent(gateway, generation)) {
        final message = retryDownloadImportErrorMessage(error);
        _error = message;
        _notifyListeners();
        return AcquisitionJobActionOutcome.failure(message);
      }
    }

    return const AcquisitionJobActionOutcome.ignored();
  }

  Future<AcquisitionJobActionOutcome> cancelJob(String jobId) async {
    final gateway = _gateway;

    if (gateway == null || _disposed) {
      return const AcquisitionJobActionOutcome.ignored();
    }

    final generation = _generation;
    final outcome = await _cancelJob(gateway, generation, jobId);

    if (!_isCurrent(gateway, generation)) {
      return const AcquisitionJobActionOutcome.ignored();
    }

    _schedulePolling();
    _notifyListeners();
    return outcome;
  }

  Future<AcquisitionJobActionOutcome> cancelSelectedJobs() async {
    final gateway = _gateway;

    if (gateway == null || _isMutatingJobs || _disposed) {
      return const AcquisitionJobActionOutcome.ignored();
    }

    final generation = _generation;
    final mutationGeneration = ++_jobMutationGeneration;
    _isMutatingJobs = true;
    _notifyListeners();

    try {
      String? failure;

      for (final jobId in _selectedJobIds.toList()) {
        final job = _jobs[jobId];

        if (job != null && job.canCancel) {
          final outcome = await _cancelJob(gateway, generation, jobId);

          if (!_isCurrentJobMutation(gateway, generation, mutationGeneration)) {
            return const AcquisitionJobActionOutcome.ignored();
          }

          if (outcome.succeeded) {
            _selectedJobIds.remove(jobId);
          } else if (outcome.error case final message?) {
            failure ??= message;
          }
        }
      }

      _error = failure;
      _schedulePolling();
      _notifyListeners();

      return failure == null
          ? const AcquisitionJobActionOutcome.success()
          : AcquisitionJobActionOutcome.failure(failure);
    } finally {
      _finishJobMutation(gateway, generation, mutationGeneration);
    }
  }

  Future<AcquisitionJobActionOutcome> _cancelJob(
    AcquisitionDownloadsGateway gateway,
    int generation,
    String jobId,
  ) async {
    try {
      final cancelled = await gateway.cancelJob(jobId);

      if (_isCurrent(gateway, generation)) {
        _setJob(cancelled);
        _error = null;
        return const AcquisitionJobActionOutcome.success();
      }
    } catch (error) {
      if (_isCurrent(gateway, generation)) {
        final message = cancelDownloadErrorMessage(error);
        _error = message;
        return AcquisitionJobActionOutcome.failure(message);
      }
    }

    return const AcquisitionJobActionOutcome.ignored();
  }

  Future<AcquisitionJobActionOutcome> retrySelectedJobs() async {
    final gateway = _gateway;

    if (gateway == null || _isMutatingJobs || _disposed) {
      return const AcquisitionJobActionOutcome.ignored();
    }

    final generation = _generation;
    final mutationGeneration = ++_jobMutationGeneration;
    _isMutatingJobs = true;
    _notifyListeners();

    try {
      String? failure;

      for (final jobId in _selectedJobIds.toList()) {
        final job = _jobs[jobId];

        if (job?.canRetryImport == true) {
          final outcome = await retryJobImport(jobId);

          if (!_isCurrentJobMutation(gateway, generation, mutationGeneration)) {
            return const AcquisitionJobActionOutcome.ignored();
          }

          if (outcome.succeeded) {
            _selectedJobIds.remove(jobId);
          } else if (outcome.error case final message?) {
            failure ??= message;
          }
        }
      }

      _error = failure;
      _notifyListeners();

      return failure == null
          ? const AcquisitionJobActionOutcome.success()
          : AcquisitionJobActionOutcome.failure(failure);
    } finally {
      _finishJobMutation(gateway, generation, mutationGeneration);
    }
  }

  Future<AcquisitionJobActionOutcome> removeSelectedJobs() async {
    final gateway = _gateway;

    if (gateway == null || _isMutatingJobs || _disposed) {
      return const AcquisitionJobActionOutcome.ignored();
    }

    final generation = _generation;
    final mutationGeneration = ++_jobMutationGeneration;
    _isMutatingJobs = true;
    _notifyListeners();

    try {
      String? failure;

      for (final jobId in _selectedJobIds.toList()) {
        final job = _jobs[jobId];

        if (job?.status == AcquisitionJobStatus.failed || job?.status == AcquisitionJobStatus.cancelled) {
          try {
            await gateway.removeJob(jobId);

            if (!_isCurrentJobMutation(gateway, generation, mutationGeneration)) {
              return const AcquisitionJobActionOutcome.ignored();
            }

            _removeJob(jobId);
            _selectedJobIds.remove(jobId);
          } catch (error) {
            if (!_isCurrentJobMutation(gateway, generation, mutationGeneration)) {
              return const AcquisitionJobActionOutcome.ignored();
            }

            failure ??= removeDownloadErrorMessage(error);
          }
        }
      }

      _error = failure;
      _notifyListeners();

      return failure == null
          ? const AcquisitionJobActionOutcome.success()
          : AcquisitionJobActionOutcome.failure(failure);
    } finally {
      _finishJobMutation(gateway, generation, mutationGeneration);
    }
  }

  void _replaceJob(AcquisitionJob job) {
    _setJob(job);
    _error = null;
    _schedulePolling();
    _notifyListeners();
  }

  void _replaceJobs(Iterable<AcquisitionJob> jobs) {
    _jobs
      ..clear()
      ..addEntries(jobs.map((job) => MapEntry(job.id, job)));

    _jobStateRevision += 1;
  }

  void _setJob(AcquisitionJob job) {
    _jobs[job.id] = job;
    _jobStateRevision += 1;
  }

  void _removeJob(String jobId) {
    if (_jobs.remove(jobId) != null) {
      _jobStateRevision += 1;
    }
  }

  void _clearJobs() {
    _jobs.clear();
    _jobStateRevision += 1;
  }

  void _schedulePolling() {
    _pollTimer?.cancel();

    if (!_isForeground || _disposed || (!_isLibraryVisible && !_jobs.values.any((job) => job.isActive))) {
      return;
    }

    final interval = _isLibraryVisible ? visiblePollingInterval : foregroundPollingInterval;

    if (interval == Duration.zero) {
      return;
    }

    _pollTimer = Timer(interval, () {
      unawaited(refreshJobs());
    });
  }

  void _scheduleDiscoveryRefresh({required bool requireLibraryVisibility}) {
    if (_disposed) {
      return;
    }

    if (_discoveryRefreshScheduled) {
      _discoveryRefreshRequiresLibraryVisibility =
          _discoveryRefreshRequiresLibraryVisibility && requireLibraryVisibility;

      return;
    }

    _discoveryRefreshScheduled = true;
    _discoveryRefreshRequiresLibraryVisibility = requireLibraryVisibility;

    scheduleMicrotask(() {
      final shouldRefresh =
          !_disposed && _isForeground && (!_discoveryRefreshRequiresLibraryVisibility || _isLibraryVisible);

      _discoveryRefreshScheduled = false;
      _discoveryRefreshRequiresLibraryVisibility = true;

      if (shouldRefresh) {
        unawaited(refreshJobs());
      }
    });
  }

  bool _isCurrent(AcquisitionDownloadsGateway gateway, int generation) {
    return !_disposed && generation == _generation && identical(_gateway, gateway);
  }

  bool _isCurrentRemoteState(AcquisitionDownloadsGateway gateway, int generation, int remoteStateGeneration) {
    return _isCurrent(gateway, generation) && remoteStateGeneration == _remoteStateGeneration;
  }

  bool _isCurrentJobMutation(AcquisitionDownloadsGateway gateway, int generation, int mutationGeneration) {
    return _isCurrent(gateway, generation) && mutationGeneration == _jobMutationGeneration;
  }

  void _finishJobMutation(AcquisitionDownloadsGateway gateway, int generation, int mutationGeneration) {
    if (!_isCurrentJobMutation(gateway, generation, mutationGeneration)) {
      return;
    }

    _isMutatingJobs = false;
    _notifyListeners();
  }

  void _notifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }

    _disposed = true;
    _generation += 1;
    _pollTimer?.cancel();
    _gateway?.close();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
