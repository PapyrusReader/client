import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:papyrus/services/app_info.dart';
import 'package:papyrus/updates/update_platform.dart' as platform;
import 'package:papyrus/updates/update_release.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum UpdateStatus {
  unchecked,
  checking,
  upToDate,
  available,
  installing,
  staged,
  handedOff,
  checkFailed,
  installFailed,
}

class UpdateController extends ChangeNotifier with WidgetsBindingObserver {
  static const checkFailureMessage = 'Could not check for updates. Try again.';

  final SharedPreferences preferences;
  final Future<PackageInfo> Function() appInfo;
  final Future<UpdateChannel> Function() channelProvider;
  final Future<int?> Function() playCheck;
  final Future<Map<String, dynamic>> Function() manifest;
  final Future<String> Function(String tag) fetchNotes;
  final Future<String> Function(UpdateAsset?, void Function(double?)) installer;
  UpdateChannel? channel;
  UpdateRelease? release;
  UpdateStatus status = UpdateStatus.unchecked;
  bool busy = false;
  bool checking = false;
  bool staged = false;
  bool viewingSettings = false;
  double? progress;
  String message = 'Check for a newer version of Papyrus.';
  Timer? _timer;
  bool _disposed = false;
  bool _started = false;
  bool _noticeVisible = false;
  int _noticeRevision = 0;
  int? _currentBuild;
  int? _offeredBuild;
  int? _dismissedBuild;
  Future<void>? _initialization;
  Future<List<String>>? _releaseNotes;
  final bool backgroundEnabled;

  UpdateController({
    required this.preferences,
    this.appInfo = loadAppInfo,
    this.channelProvider = platform.updateChannel,
    this.playCheck = platform.checkPlayUpdate,
    this.manifest = fetchManifest,
    this.fetchNotes = _fetchNotes,
    this.installer = platform.installUpdate,
    this.backgroundEnabled = kReleaseMode,
  });

  DateTime? get lastChecked {
    final timestamp = preferences.getInt('updates.lastCheck');
    return timestamp == null ? null : DateTime.fromMillisecondsSinceEpoch(timestamp);
  }

  bool get available => _offeredBuild != null;
  bool get automatic => preferences.getBool('updates.automatic') ?? true;
  bool get external => channel == UpdateChannel.apt || channel == UpdateChannel.manual;
  bool get skipped => _offeredBuild != null && preferences.getInt('updates.skippedBuild') == _offeredBuild;
  bool get showNotice => available && _noticeVisible;
  bool get _canCheck => !busy && !staged && !_disposed;
  bool get _canChangeOffer => available && _canCheck;

  void dismissNotice() {
    _noticeVisible = false;
    _noticeRevision++;
    _dismissedBuild = _offeredBuild;
    _notify();
  }

  Future<void> setSkipVersion(bool value) async {
    final build = _offeredBuild;

    if (!_canChangeOffer || build == null) {
      return;
    }

    if (value) {
      await preferences.setInt('updates.skippedBuild', build);
    } else {
      await preferences.remove('updates.skippedBuild');
    }

    _notify();
  }

  void setViewingSettings(bool value) {
    if (value && !viewingSettings) {
      _noticeRevision++;
      _releaseNotes = null;
    }

    viewingSettings = value;
    _notify();
  }

  Future<List<String>> loadReleaseNotes() => _releaseNotes ??= _loadReleaseNotes();

  Future<List<String>> _loadReleaseNotes() async {
    final build = _offeredBuild;

    if (build == null) {
      return const [];
    }

    try {
      // Play decides eligibility. Use the manifest only to identify the matching release tag.
      final candidate = channel == UpdateChannel.play ? UpdateRelease.fromJson(await manifest()) : release;

      if (candidate == null || candidate.buildNumber != build) {
        return const [];
      }

      final notes = await fetchNotes(candidate.tag);
      final bullet = RegExp(r'^[-*+•](?:\s+|$)');

      return const LineSplitter()
          .convert(notes)
          .map((line) => line.trim().replaceFirst(bullet, ''))
          .where((item) => item.isNotEmpty && item != '*None.*')
          .toList();
    } catch (_) {
      // Missing notes must never prevent an update.
      return const [];
    }
  }

  void start() {
    if (_started || _disposed) {
      return;
    }

    _started = true;
    WidgetsBinding.instance.addObserver(this);
    unawaited(_start());
  }

  Future<void> _start() async {
    final noticeRevision = _noticeRevision;
    await initialize();

    if (_disposed) {
      return;
    }

    _offerNotice(noticeRevision);
    _notify();

    if (!backgroundEnabled) {
      return;
    }

    await _backgroundCheck(startup: true);

    if (!_disposed) {
      _timer = Timer.periodic(const Duration(hours: 1), (_) => unawaited(_backgroundCheck()));
    }
  }

  Future<void> initialize() => _initialization ??= _restore();

  Future<void> _restore() async {
    try {
      channel = await channelProvider();
      final info = await appInfo();
      final currentBuild = int.parse(info.buildNumber);
      _currentBuild = currentBuild;
      final cached = preferences.getString('updates.known');

      if (cached == null) {
        return;
      }

      final data = jsonDecode(cached) as Map<String, dynamic>;
      final build = data['build'] as int;

      if (data['channel'] != channel!.name || !_isNewerBuild(build, currentBuild)) {
        await preferences.remove('updates.known');
        return;
      }

      if (channel != UpdateChannel.play) {
        release = _cachedRelease(data, build);
      }

      _offeredBuild = build;
      status = UpdateStatus.available;
      message = 'A newer version of Papyrus is available.';
    } catch (_) {
      release = null;
      await preferences.remove('updates.known');
    } finally {
      _notify();
    }
  }

  bool _isNewerBuild(int build, int installed) => installed > 0 && build > installed;

  UpdateRelease _cachedRelease(Map<String, dynamic> data, int build) {
    final candidate = UpdateRelease.fromJson(data['release'] as Map<String, dynamic>);

    if (candidate.buildNumber != build) {
      throw const FormatException('Invalid cached update');
    }

    if (_assetKey case final key?) {
      candidate.asset(key);
    }

    return candidate;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && backgroundEnabled) {
      // Returning from an installer or permission screen must refresh eligibility.
      if (status == UpdateStatus.handedOff) {
        unawaited(check());
      } else {
        unawaited(_backgroundCheck());
      }
    }
  }

  Future<void> setAutomatic(bool value) async {
    await preferences.setBool('updates.automatic', value);
    _notify();
  }

  bool get _recentlyChecked {
    final checkedBuild = preferences.getInt('updates.checkedBuild');

    if (checkedBuild == null || checkedBuild != _currentBuild) {
      return false;
    }

    final lastCheck = preferences.getInt('updates.lastCheck') ?? 0;
    final elapsed = DateTime.now().millisecondsSinceEpoch - lastCheck;
    return elapsed >= 0 && elapsed < const Duration(days: 1).inMilliseconds;
  }

  Future<void> _backgroundCheck({bool startup = false}) async {
    if (viewingSettings || !automatic) {
      return;
    }

    if (startup || !_recentlyChecked) {
      await check(notifyUser: true);
    }
  }

  void _offerNotice(int revision) {
    if (revision != _noticeRevision || viewingSettings) {
      return;
    }

    final dismissed = skipped || _offeredBuild == _dismissedBuild;

    if (available && !dismissed) {
      _noticeVisible = true;
    }
  }

  Future<void> check({bool notifyUser = false}) async {
    final noticeRevision = _noticeRevision;
    await initialize();

    if (!_canCheck) {
      return;
    }

    busy = true;
    checking = true;
    status = UpdateStatus.checking;
    _notify();

    try {
      channel = await channelProvider();
      final info = await appInfo();
      final currentBuild = int.tryParse(info.buildNumber);

      if (currentBuild == null || currentBuild < 1) {
        throw const FormatException('Installed build number is unavailable');
      }

      await _checkForOffer(currentBuild);

      if (notifyUser) {
        _offerNotice(noticeRevision);
      }

      status = available ? UpdateStatus.available : UpdateStatus.upToDate;
      message = available ? 'A newer version of Papyrus is available.' : 'Papyrus is up to date.';
      await preferences.setInt('updates.checkedBuild', currentBuild);
      await preferences.setInt('updates.lastCheck', DateTime.now().millisecondsSinceEpoch);
    } catch (_) {
      message = checkFailureMessage;
      status = UpdateStatus.checkFailed;
    } finally {
      checking = false;
      busy = false;
      _notify();
    }
  }

  Future<void> _checkForOffer(int currentBuild) async {
    if (channel == UpdateChannel.play) {
      final build = await playCheck();
      release = null;
      await _saveOffer(build != null && _isNewerBuild(build, currentBuild) ? build : null);
      return;
    }

    final data = await manifest();
    final metadata = {...data, 'assets': data['assets'] ?? <String, dynamic>{}};
    final candidate = UpdateRelease.fromJson(metadata);
    final newer = _isNewerBuild(candidate.buildNumber, currentBuild);

    if (_assetKey case final key? when newer) {
      candidate.asset(key);
    }

    release = candidate;
    await _saveOffer(newer ? candidate.buildNumber : null, metadata: metadata);
  }

  Future<void> _saveOffer(int? build, {Map<String, dynamic>? metadata}) async {
    if (build == null || _offeredBuild != build) {
      _releaseNotes = null;
    }

    _offeredBuild = build;

    if (build == null) {
      _noticeVisible = false;
      await preferences.remove('updates.known');
      return;
    }

    await preferences.setString(
      'updates.known',
      jsonEncode({'channel': channel!.name, 'build': build, 'release': ?metadata}),
    );
  }

  String? get _assetKey => switch (channel) {
    UpdateChannel.apk => 'android_apk',
    UpdateChannel.windows => 'installer',
    UpdateChannel.appImage => 'appimage',
    UpdateChannel.apt || UpdateChannel.manual || UpdateChannel.play || UpdateChannel.web || null => null,
  };

  Future<void> install() async {
    if (!_canChangeOffer || external) {
      return;
    }

    busy = true;
    progress = null;
    status = UpdateStatus.installing;
    message = 'Preparing the update…';
    _notify();

    try {
      final key = _assetKey;
      final asset = key == null ? null : release!.asset(key);
      message = await installer(asset, _downloadProgress());

      staged = channel == UpdateChannel.windows || channel == UpdateChannel.appImage;
      status = staged ? UpdateStatus.staged : UpdateStatus.handedOff;
    } on UpdateInstallException catch (error) {
      message = error.message;
      status = UpdateStatus.installFailed;
    } catch (_) {
      message = 'Could not finish the update. Please try again.';
      status = UpdateStatus.installFailed;
    } finally {
      busy = false;
      progress = null;
      _notify();
    }
  }

  void Function(double?) _downloadProgress() {
    var previousPercent = -1;

    return (value) {
      final percent = value == null ? 0 : (value * 100).floor();

      if (percent == previousPercent) {
        return;
      }

      previousPercent = percent;
      progress = value;

      if (value == 1 && channel == UpdateChannel.windows) {
        message = 'Installing…';
      } else {
        message = value == null ? 'Downloading update…' : 'Downloading update: $percent%';
      }

      _notify();
    };
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();

    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
    }

    super.dispose();
  }

  static Future<Map<String, dynamic>> fetchManifest() async {
    final uri = platform.updateManifestUri.replace(
      queryParameters: {'check': '${DateTime.now().millisecondsSinceEpoch}'},
    );

    return jsonDecode(await _fetchMetadata(uri)) as Map<String, dynamic>;
  }

  static Future<String> _fetchNotes(String tag) =>
      _fetchMetadata(Uri.https('raw.githubusercontent.com', '/PapyrusReader/client/$tag/docs/RELEASE_NOTES.md'));

  static Future<String> _fetchMetadata(Uri uri) async {
    final client = http.Client();

    try {
      final response = await client.send(http.Request('GET', uri)).timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) {
        throw const FormatException('Update metadata unavailable');
      }

      final bytes = <int>[];

      await for (final chunk in response.stream.timeout(const Duration(seconds: 15))) {
        bytes.addAll(chunk);

        if (bytes.length > 65536) {
          throw const FormatException('Update metadata exceeds limit');
        }
      }

      return utf8.decode(bytes);
    } finally {
      client.close();
    }
  }
}
