import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:papyrus/admin/server_storage.dart';
import 'package:papyrus/admin/user_directory.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/auth/auth_models.dart';
import 'package:papyrus/auth/auth_repository.dart';
import 'package:papyrus/media/media_models.dart';
import 'package:papyrus/media/media_storage_scope.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:papyrus/services/guest_profile_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AuthProvider extends ChangeNotifier {
  AuthRepository? _connectedRepository;
  bool get needsServerRecovery => _connectedRepository == null;
  AuthRepository get _repository =>
      _connectedRepository ?? (throw const SyncSettingsException('Reconnect your server to sign in.'));

  String _profileKey;
  final SharedPreferences _prefs;
  final GuestProfileStore _guestProfile;
  Future<bool>? _guestProfileWrite;
  // Starting or cancelling authentication invalidates earlier work. Replacing
  // the repository always cancels authentication before changing profiles.
  int _operation = 0;
  AuthApiException? _factorChallenge;
  bool get needsFactor => _factorChallenge != null;
  bool get factorExpired => _errorCode == 'FACTOR_CHALLENGE_EXPIRED';

  AccountSecurity? _security;

  AccountSecurity get security => _security ??= _accountSecurity();

  AccountSecurity _accountSecurity() {
    final repository = _repository;
    final userId = _signedInUser?.userId;
    late final AccountSecurity security;
    bool active() => identical(security, _security) && userId != null && userId == _signedInUser?.userId;

    security = AccountSecurity(repository, withFreshAccessToken, active);
    return security;
  }

  Future<bool> verifyLogin(String code) async {
    final challenge = _factorChallenge?.factorChallenge;
    if (challenge == null) return false;

    return _runTokenAction(
      () => _repository.verifyLogin(challenge, code, _clientType, _deviceLabel),
      challenge: _factorChallenge,
    );
  }

  PendingVerification? _pendingVerification;
  PendingVerification? get pendingVerification => _pendingVerification;
  DateTime? _resendAt;
  DateTime? _retryAt;
  DateTime? get resendAt => _resendAt;
  DateTime? get retryAt => _retryAt;
  String? _errorCode;
  String? get errorCode => _errorCode;
  String get serverKey => '${_repository.apiClient.config.apiBaseUri}';
  bool get hasOfflineAccount => _user != null && !isSignedIn;

  void _bindRepository() {
    final repository = _repository;

    repository.onSessionConfirmed = (user) {
      if (identical(repository, _connectedRepository) && _signedInUser?.userId == user.userId) {
        _user = user;
        notifyListeners();
      }
    };

    repository.onSessionEnded = () {
      if (identical(repository, _connectedRepository) && isSignedIn) {
        _user = null;
        _setStatus(AuthStatus.signedOut);
      }
    };

    repository.onVerificationRequired = (error) {
      if (identical(repository, _repository)) {
        _acceptVerification(error);
      }
    };
  }

  void _unbindRepository() {
    _connectedRepository?.onVerificationRequired = null;
    _connectedRepository?.onSessionEnded = null;
    _connectedRepository?.onSessionConfirmed = null;
  }

  void _acceptVerification(AuthApiException error) {
    _pendingVerification = error.pendingVerification;
    _resendAt = DateTime.now().add(Duration(seconds: error.pendingVerification?.resendAfter ?? 0));
    _error = error.message;
    _errorCode = error.code;
    _setStatus(AuthStatus.authError);
  }

  void cancelAuthentication({bool notify = true}) {
    _operation += 1;
    _connectedRepository?.cancelPendingAuthentication();
    _factorChallenge = null;
    _security = null;
    _pendingRecovery = null;
    _pendingVerification = null;
    _resendAt = null;
    _retryAt = null;
    _error = null;
    _errorCode = null;
    _status = _user == null ? AuthStatus.signedOut : AuthStatus.authError;

    if (notify) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _security = null;
    _operation += 1;
    _connectedRepository?.cancelPendingAuthentication();
    _unbindRepository();
    super.dispose();
  }

  static const _keyOfflineMode = 'offline_mode';

  AuthStatus _status = AuthStatus.bootstrapping;
  AuthStatus get status => _status;

  PapyrusUser? _user;
  PapyrusUser? get user => _user;

  bool _isOfflineMode = false;
  bool get isOfflineMode => _isOfflineMode;

  bool _isDeletingGuestAccount = false;
  bool get isDeletingGuestAccount => _isDeletingGuestAccount;

  bool get isBootstrapping => _status == AuthStatus.bootstrapping;

  PapyrusUser? get _signedInUser => _status == AuthStatus.signedIn ? _user : null;

  bool get isSignedIn => _signedInUser != null;

  bool canAdminister(SyncSettingsProvider settings) =>
      isSignedIn &&
      !isOfflineMode &&
      _user!.emailVerified &&
      _user!.isAdmin &&
      _profileKey == settings.activeProfileKey &&
      serverKey == settings.activeApiConfig.apiBaseUri.toString();

  bool _isCurrentAdmin(int operation) => operation == _operation && _user?.isAdmin == true;

  Future<ServerStorage> adminStorage() => _adminRequest(_repository.apiClient.adminStorage);

  Future<UserDirectory> adminUsers(int page, DirectoryColumn column, bool descending) {
    final api = _repository.apiClient;
    return _adminRequest((token) => api.adminUsers(token, page, column, descending));
  }

  Future<T> _adminRequest<T>(Future<T> Function(String) request) async {
    final operation = _operation;

    try {
      final result = await withFreshAccessToken(request);

      if (!isSignedIn || !_isCurrentAdmin(operation)) {
        throw StateError('The active account changed.');
      }

      return result;
    } on AuthApiException catch (error) {
      if (error.statusCode == 403 && _isCurrentAdmin(operation)) {
        _user = _user!.withoutAdminAccess();
        notifyListeners();
      }

      rethrow;
    }
  }

  bool get _hasLocalProfile => _isOfflineMode && _user == null;

  bool get canEditProfile => !_isDeletingGuestAccount && (isSignedIn || _hasLocalProfile);

  String get profileDisplayName =>
      _isOfflineMode ? _guestProfile.displayName : _user?.displayName ?? GuestProfileStore.defaultDisplayName;

  Uint8List? get profilePhotoBytes => _isOfflineMode ? _guestProfile.photoBytes : null;

  bool get isLoading {
    return _status == AuthStatus.bootstrapping ||
        _status == AuthStatus.authenticating ||
        _status == AuthStatus.refreshing;
  }

  AccountDeletionAuthorization? _pendingRecovery;

  AccountDeletionAuthorization? takePendingRecovery() {
    final authorization = _pendingRecovery;
    _pendingRecovery = null;
    return authorization;
  }

  String? _error;
  String? get error => _error;

  AuthProvider(
    this._prefs, {
    required AuthRepository? repository,
    String profileKey = SyncSettingsProvider.officialServerId,
    bool bootstrapOnCreate = true,
    GuestProfileStore? guestProfileStore,
  }) : _profileKey = profileKey,
       _connectedRepository = repository,
       _guestProfile = guestProfileStore ?? GuestProfileStore(_prefs) {
    if (repository != null) {
      _bindRepository();
    }
    _isOfflineMode = _prefs.getBool(_keyOfflineMode) ?? false;

    if (bootstrapOnCreate) {
      unawaited(bootstrap());
    }
  }

  Future<void> replaceRepository(
    AuthRepository repository, {
    String profileKey = SyncSettingsProvider.officialServerId,
    bool bootstrapNewRepository = true,
  }) async {
    cancelAuthentication();
    _unbindRepository();
    _profileKey = profileKey;
    _connectedRepository = repository;
    _bindRepository();
    _pendingRecovery = null;
    _user = null;
    _error = null;

    if (_isOfflineMode || !bootstrapNewRepository) {
      _setStatus(AuthStatus.signedOut);
      return;
    }

    await bootstrap();
  }

  Future<void> bootstrap() async {
    if (_isOfflineMode || needsServerRecovery) {
      _user = null;
      _setStatus(AuthStatus.signedOut);
      return;
    }

    final operation = ++_operation;
    _setStatus(AuthStatus.bootstrapping);

    try {
      final user = await _repository.restoreUser();

      if (operation != _operation) {
        return;
      }

      _user = user;
      _error = null;
      _setStatus(_user == null ? AuthStatus.signedOut : AuthStatus.signedIn);
    } catch (error) {
      if (operation != _operation) {
        return;
      }

      _user = null;

      if (error is AuthApiException && error.code == 'EMAIL_VERIFICATION_REQUIRED') {
        _acceptVerification(error);
      } else {
        _error = null;
        _setStatus(AuthStatus.signedOut);
      }
    }
  }

  Future<bool> register({required String email, required String password, required String displayName}) async {
    if (_retryAt?.isAfter(DateTime.now()) == true) {
      return false;
    }

    final operation = ++_operation;
    final previousStatus = _status;
    _error = null;
    _pendingRecovery = null;
    _setStatus(AuthStatus.authenticating);

    try {
      final pending = await _repository.register(
        email: email,
        password: password,
        displayName: displayName,
        clientType: _clientType,
        deviceLabel: _deviceLabel,
      );

      if (operation != _operation) {
        return false;
      }

      _pendingVerification = pending;
      _resendAt = DateTime.now().add(Duration(seconds: pending.resendAfter));
      _setStatus(_user == null ? AuthStatus.signedOut : previousStatus);
      return true;
    } catch (error) {
      if (operation == _operation) {
        _recordError(error);

        if (error is AuthApiException && error.code == 'VERIFICATION_UNAVAILABLE') {
          _error = 'Registration failed. Please try again.';
        }

        _setStatus(_user == null ? AuthStatus.authError : previousStatus);
      }

      return false;
    }
  }

  Future<bool> login({required String email, required String password}) async {
    return _runTokenAction(() {
      return _repository.login(email: email, password: password, clientType: _clientType, deviceLabel: _deviceLabel);
    });
  }

  Future<bool> signInWithGoogle() {
    return _runTokenAction(() => _repository.signInWithGoogle(clientType: _clientType, deviceLabel: _deviceLabel));
  }

  Future<bool> completeGoogleSignIn(Uri callbackUri) async {
    return _runTokenAction(() {
      return _repository.completeGoogleSignIn(callbackUri, clientType: _clientType, deviceLabel: _deviceLabel);
    });
  }

  Future<bool> refresh() async {
    final wasSignedIn = isSignedIn;
    final operation = ++_operation;
    _setStatus(AuthStatus.refreshing);

    try {
      final tokens = await _repository.refresh();

      if (operation != _operation) {
        return false;
      }

      _user = tokens.user;
      _pendingVerification = null;
      _error = null;
      _setStatus(AuthStatus.signedIn);
      return true;
    } catch (error) {
      if (operation != _operation) {
        return false;
      }

      if (error is AuthApiException && error.code == 'EMAIL_VERIFICATION_REQUIRED') {
        _acceptVerification(error);
      } else if (wasSignedIn && !_refreshRejected(error)) {
        _setStatus(AuthStatus.signedIn);
      } else {
        _user = null;
        _recordError(error);
        _setStatus(AuthStatus.signedOut);
      }

      return false;
    }
  }

  bool _refreshRejected(Object error) =>
      error is AuthApiException && (error.statusCode == 401 || error.statusCode == 403);

  Future<void> signOut() async {
    cancelAuthentication();
    final operation = _operation;
    final repository = _connectedRepository;
    _user = null;
    _isOfflineMode = false;

    final cleanup = Future.wait([
      if (repository != null) repository.logout(),
      _prefs.setBool(_keyOfflineMode, false),
    ]);

    _setStatus(AuthStatus.signedOut);

    try {
      await cleanup;
    } catch (error) {
      if (operation == _operation) {
        _recordError(error);
        notifyListeners();
      }
    }
  }

  Future<bool> updateProfile({
    required String displayName,
    String? avatarUrl,
    Uint8List? photoBytes,
    bool removePhoto = false,
  }) async {
    if (_hasLocalProfile) {
      final photo = photoBytes ?? (removePhoto ? null : _guestProfile.photoBytes);
      return _updateGuestProfile(displayName, photo);
    }

    final user = _signedInUser;

    if (user == null) {
      return false;
    }

    final repository = _repository;
    bool isCurrentProfile() => identical(_repository, repository) && _signedInUser?.userId == user.userId;

    try {
      // An omitted avatar keeps the saved photo. An empty URL clears it.
      final updatedUser = photoBytes == null
          ? await repository.updateCurrentUser(displayName: displayName, avatarUrl: removePhoto ? '' : avatarUrl)
          : await repository.uploadProfilePhoto(photoBytes, displayName: displayName);

      if (!isCurrentProfile()) {
        return false;
      }

      _user = updatedUser;
      _error = null;
      notifyListeners();
      return true;
    } catch (error) {
      if (!isCurrentProfile()) {
        return false;
      }

      _error = _messageFor(error);
      notifyListeners();
      return false;
    }
  }

  Future<void> checkEmailVerification() async {
    final user = _signedInUser;
    final operation = _operation;

    if (user == null || user.emailVerified) {
      return;
    }

    try {
      final profile = await withFreshAccessToken(_repository.currentUser);

      if (operation != _operation || !identical(_user, user)) {
        return;
      }

      if (profile.userId == user.userId && profile.emailVerified) {
        _user = profile;
        notifyListeners();
      }
    } on Exception {
      // Keep the last known verification status while the server is unreachable.
    }
  }

  Future<Uint8List> downloadProfilePhoto(String avatarUrl) => _repository.downloadProfilePhoto(avatarUrl);

  Future<bool> _updateGuestProfile(String displayName, Uint8List? photoBytes) async {
    if (_isDeletingGuestAccount || _guestProfileWrite != null) {
      return false;
    }

    final write = _saveGuestProfile(displayName, photoBytes);
    _guestProfileWrite = write;

    try {
      return await write;
    } finally {
      _guestProfileWrite = null;
    }
  }

  Future<bool> _saveGuestProfile(String displayName, Uint8List? photoBytes) async {
    try {
      await _guestProfile.save(displayName: displayName, photoBytes: photoBytes);

      if (!_hasLocalProfile) {
        return false;
      }

      _error = null;
      notifyListeners();
      return true;
    } catch (_) {
      if (_hasLocalProfile) {
        _error = 'Could not save your profile on this device. Please try again.';
        notifyListeners();
      }

      return false;
    }
  }

  Future<DateTime?> deleteAccount() async {
    final repository = _repository;
    final userId = _user?.userId;
    final deadline = await repository.deleteAccount();

    try {
      await repository.clearTokens();
    } finally {
      if (identical(_repository, repository) && _user?.userId == userId) {
        _user = null;
        _error = null;
        _pendingRecovery = null;
        _setStatus(AuthStatus.signedOut);
      }
    }

    return identical(_repository, repository) ? deadline : null;
  }

  Future<void> deleteGuestAccount(Future<void> Function() clearLocalData) async {
    if (!_hasLocalProfile || _isDeletingGuestAccount) {
      throw StateError('Only the active anonymous account can be deleted.');
    }

    _isDeletingGuestAccount = true;
    final operation = _operation;
    notifyListeners();

    try {
      await _guestProfileWrite;
      _requireLocalProfile(operation);
      await clearLocalData();
      _requireLocalProfile(operation);
      await _guestProfile.clear();
      _requireLocalProfile(operation);

      if (!await _prefs.setBool(_keyOfflineMode, false)) {
        throw StateError('Could not leave anonymous mode.');
      }

      _requireLocalProfile(operation);
      _isOfflineMode = false;
      _error = null;
      _pendingRecovery = null;
      _setStatus(AuthStatus.signedOut);
    } finally {
      _isDeletingGuestAccount = false;
      notifyListeners();
    }
  }

  void _requireLocalProfile(int operation) {
    if (operation != _operation || !_hasLocalProfile) {
      throw StateError('The active account changed during deletion.');
    }
  }

  Future<bool> recoverAccount(AccountDeletionAuthorization authorization, {String? code}) async {
    final operation = ++_operation;

    if (_user != null && _user!.userId != authorization.userId) {
      throw const AuthApiException(statusCode: 403, message: 'The active account has changed.');
    }

    final AuthTokens tokens;

    try {
      tokens = await _repository.recoverAccount(
        authorization,
        code: code,
        clientType: _clientType,
        deviceLabel: _deviceLabel,
      );
    } on AuthApiException catch (error) {
      if (operation != _operation) {
        return false;
      }

      if (error.pendingVerification == null) {
        rethrow;
      }

      _acceptVerification(error);
      return false;
    }

    return _finishSignIn(operation, tokens);
  }

  Future<bool> _finishSignIn(int operation, AuthTokens tokens) async {
    if (operation != _operation) {
      return false;
    }

    await _prefs.setBool(_keyOfflineMode, false);

    if (operation != _operation) {
      return false;
    }

    _user = tokens.user;
    _factorChallenge = null;
    _isOfflineMode = false;
    _error = null;
    _pendingRecovery = null;
    _setStatus(AuthStatus.signedIn);
    return true;
  }

  Future<String?> forgotPassword(String email) {
    return _runMessageAction(() => _repository.forgotPassword(email));
  }

  Future<String?> resetPassword({required String token, required String password}) {
    final operation = _operation;

    return _runMessageAction(() async {
      final result = await _repository.resetPassword(token: token, password: password);

      if (operation == _operation && isSignedIn) {
        try {
          await withFreshAccessToken(_repository.apiClient.currentUser);
        } catch (_) {
          // A reset can revoke this session. Keep the successful reset result.
        }
      }

      return result;
    });
  }

  Future<String?> verifyEmail(String token) {
    return _runMessageAction(() => _repository.verifyEmail(token));
  }

  Future<String?> resendVerification(String email) {
    if (_resendAt?.isAfter(DateTime.now()) == true) {
      return Future.value(null);
    }

    final operation = _operation;

    return _runMessageAction(() async {
      final delivery = await _repository.resendVerification(email);

      if (operation == _operation) {
        if (!isSignedIn) {
          _pendingVerification = PendingVerification(email: email, resendAfter: delivery.resendAfter);
        }

        _resendAt = DateTime.now().add(Duration(seconds: delivery.resendAfter));
      }

      return delivery.message;
    });
  }

  AuthApiClient _backupClient(MediaStorageScope scope) {
    if (scope.profileKey != _profileKey || scope.userId != _signedInUser?.userId) {
      throw StateError('The active account changed.');
    }
    return _repository.apiClient;
  }

  Future<Uint8List> exportBackup(MediaStorageScope scope) {
    final api = _backupClient(scope);
    return withFreshAccessToken((token) => api.exportBackup(token, scope.userId));
  }

  Future<bool> restoreBackup(MediaStorageScope scope, Uint8List bytes, String attempt) {
    final api = _backupClient(scope);
    return withFreshAccessToken((token) => api.restoreBackup(token, scope.userId, bytes, attempt));
  }

  Future<bool> resolveRestore(MediaStorageScope scope, String attempt) {
    final api = _backupClient(scope);
    return withFreshAccessToken((token) => api.resolveRestore(token, scope.userId, attempt));
  }

  Future<MediaStorageUsage> fetchMediaUsage() => _repository.fetchMediaUsage();

  Future<Uint8List> downloadMedia(String assetId) {
    if (hasOfflineAccount) {
      return Future.error(StateError('Verify your email and sign in to download uncached media.'));
    }

    return _repository.downloadMedia(assetId);
  }

  Future<T> withFreshAccessToken<T>(Future<T> Function(String accessToken) action) async {
    final operation = _operation;

    try {
      return await _repository.withFreshAccessToken(action);
    } on AuthApiException catch (error) {
      if (operation == _operation && _sessionEnded(error)) {
        _user = null;
        _error = _messageFor(error);
        _setStatus(AuthStatus.signedOut);
      }

      rethrow;
    }
  }

  bool _sessionEnded(AuthApiException error) {
    if (_user == null) return false;

    if (error.statusCode == 401) {
      return true;
    }

    // A denied action can leave the session or a verification challenge active.
    return error.statusCode == 403 && _repository.tokenStore.accessToken == null && _pendingVerification == null;
  }

  void setOfflineMode(bool value) {
    cancelAuthentication();
    _isOfflineMode = value;
    _prefs.setBool(_keyOfflineMode, value);

    if (value) {
      _user = null;
      unawaited(_connectedRepository?.clearTokens());
      _setStatus(AuthStatus.signedOut);
    }

    notifyListeners();
  }

  void clearError() {
    _error = null;
    _errorCode = null;
    notifyListeners();
  }

  Future<bool> _runTokenAction(Future<AuthTokens?> Function() action, {AuthApiException? challenge}) async {
    _factorChallenge = challenge;

    if (_retryAt?.isAfter(DateTime.now()) == true) {
      return false;
    }

    final operation = ++_operation;
    _pendingRecovery = null;
    _pendingVerification = null;
    _error = null;
    _errorCode = null;
    _setStatus(AuthStatus.authenticating);

    try {
      final tokens = await action();

      if (tokens == null) {
        return false;
      }

      return await _finishSignIn(operation, tokens);
    } catch (error) {
      if (operation != _operation) {
        return false;
      }

      _handleSignInFailure(error, challenge);
      return false;
    }
  }

  void _handleSignInFailure(Object error, AuthApiException? challenge) {
    final failure = error is AuthApiException ? error : null;
    _pendingRecovery = failure?.recoveryAuthorization;
    _factorChallenge = failure?.factorChallenge != null ? failure : challenge;

    if (failure?.statusCode == 401) _factorChallenge = null;

    if (failure != null && failure.code == 'EMAIL_VERIFICATION_REQUIRED') {
      _acceptVerification(failure);
      return;
    }

    _recordError(error);
    if (challenge != null && failure?.statusCode == 401) {
      _errorCode = 'FACTOR_CHALLENGE_EXPIRED';
      _error = 'Sign-in expired. Start again.';
    }

    _setStatus(AuthStatus.authError);
  }

  Future<String?> _runMessageAction(Future<String> Function() action) async {
    final operation = _operation;
    _error = null;
    _errorCode = null;

    try {
      final message = await action();

      if (operation != _operation) {
        return null;
      }

      _setStatus(_user == null && !isBootstrapping ? AuthStatus.signedOut : _status);
      return message;
    } catch (error) {
      if (operation == _operation) {
        _recordError(error);
        _setStatus(_user == null && !isBootstrapping ? AuthStatus.authError : _status);
      }

      return null;
    }
  }

  void _recordError(Object error) {
    _error = _messageFor(error);
    _errorCode = error is AuthApiException ? error.code : null;
    final retry = error is AuthApiException ? error.retryAfter : null;
    _retryAt = retry == null ? null : DateTime.now().add(retry);
  }

  String _messageFor(Object error) {
    if (error is AuthApiException) {
      return error.message;
    }

    return 'Authentication request failed. Please try again.';
  }

  String get _clientType {
    if (kIsWeb) {
      return 'web';
    }

    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
      case TargetPlatform.iOS:
        return 'mobile';
      case TargetPlatform.macOS:
      case TargetPlatform.linux:
      case TargetPlatform.windows:
        return 'desktop';
      case TargetPlatform.fuchsia:
        return 'unknown';
    }
  }

  String get _deviceLabel {
    if (kIsWeb) {
      return 'flutter-web';
    }

    return 'flutter-${defaultTargetPlatform.name}';
  }

  void _setStatus(AuthStatus status) {
    if (!isSignedIn || status != AuthStatus.signedIn) _security = null;
    _status = status;
    notifyListeners();
  }
}
