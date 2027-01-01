import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/auth/auth_models.dart';
import 'package:papyrus/media/media_models.dart';
import 'package:papyrus/auth/token_store.dart';
import 'package:papyrus/platform/web_redirect.dart';

class AuthRepository {
  static const nativeOAuthRedirectUri = 'papyrus://auth/callback';
  static const desktopOAuthRedirectUri = 'http://localhost:43821/auth/callback';

  final AuthApiClient apiClient;
  final TokenStore tokenStore;

  Future<AuthTokens>? _refreshOperation;
  DateTime? _refreshAfter;
  int _tokenGeneration = 0;
  Future<void> _credentialOperation = Future<void>.value();
  void Function(AuthApiException error)? onVerificationRequired;
  void Function()? onSessionEnded;
  void Function()? onServiceUnavailable;
  void Function()? onServiceAvailable;
  void Function(PapyrusUser user)? onSessionConfirmed;

  void cancelPendingAuthentication() {
    _tokenGeneration += 1;
    _refreshAfter = null;
    _refreshOperation = null;
  }

  AuthRepository({required this.apiClient, required this.tokenStore});

  bool get _usesDesktopLoopbackOAuth {
    if (kIsWeb) {
      return false;
    }

    return defaultTargetPlatform == TargetPlatform.linux || defaultTargetPlatform == TargetPlatform.windows;
  }

  Future<PapyrusUser?> restoreUser() async {
    final generation = _tokenGeneration;
    final session = await tokenStore.readSession();
    _requireGeneration(generation);

    // PowerSync and API requests share the first refresh after a cold start.
    if (session?.user != null && !tokenStore.hasAccessToken) {
      return session!.user;
    }

    try {
      return (await bootstrap())?.user;
    } catch (error) {
      if (generation == _tokenGeneration && isTemporaryServiceFailure(error)) {
        return session?.user;
      }

      rethrow;
    }
  }

  Future<AuthTokens?> bootstrap() async {
    final generation = _tokenGeneration;
    final refreshToken = await tokenStore.readRefreshToken();
    _requireGeneration(generation);

    if (refreshToken == null) {
      return null;
    }

    return refresh();
  }

  Future<PendingVerification> register({
    required String email,
    required String password,
    required String displayName,
    required String clientType,
    String? deviceLabel,
  }) {
    cancelPendingAuthentication();
    return apiClient.register(
      email: email,
      password: password,
      displayName: displayName,
      clientType: clientType,
      deviceLabel: deviceLabel,
    );
  }

  Future<AuthTokens> login({
    required String email,
    required String password,
    required String clientType,
    String? deviceLabel,
  }) async {
    final generation = ++_tokenGeneration;

    final tokens = await apiClient.login(
      email: email,
      password: password,
      clientType: clientType,
      deviceLabel: deviceLabel,
    );

    await _save(tokens, generation);
    return tokens;
  }

  Future<AuthTokens> refresh() {
    final pending = _refreshOperation;

    if (pending != null) {
      return pending;
    }

    final remaining = _refreshAfter?.difference(DateTime.now());

    if (remaining != null && remaining > Duration.zero) {
      return Future.error(
        AuthApiException(
          statusCode: 429,
          code: 'RATE_LIMIT_EXCEEDED',
          message: AuthApiClient.rateLimitMessage,
          retryAfter: remaining,
        ),
      );
    }

    final operation = _refresh();
    _refreshOperation = operation;

    return operation.whenComplete(() {
      if (identical(_refreshOperation, operation)) {
        _refreshOperation = null;
      }
    });
  }

  Future<AuthTokens> _refresh() async {
    final generation = _tokenGeneration;

    try {
      return await _exchangeRefreshToken(generation);
    } on AuthApiException catch (error) {
      final rejected = error.statusCode == 401 || error.statusCode == 403;

      if (rejected && generation == _tokenGeneration) {
        await _clearRejectedCredentials(error);
      } else if (error.statusCode == 429 && generation == _tokenGeneration) {
        _refreshAfter = DateTime.now().add(error.retryAfter ?? const Duration(minutes: 1));
      }

      rethrow;
    }
  }

  Future<AuthTokens> _exchangeRefreshToken(int generation) async {
    final session = await tokenStore.readSession();
    _requireGeneration(generation);

    if (session == null) {
      throw const AuthApiException(statusCode: 401, message: 'No stored refresh token');
    }

    final owner = session.user?.userId;
    final firstAccessToken = !tokenStore.hasAccessToken;
    final tokens = await apiClient.refresh(session.refreshToken);
    _requireGeneration(generation);

    if (owner != null && owner != tokens.user.userId) {
      throw const AuthApiException(statusCode: 401, message: 'Session changed. Please sign in again.');
    }

    await _save(tokens, generation);
    _requireGeneration(generation);

    if (firstAccessToken) {
      onSessionConfirmed?.call(tokens.user);
    }

    return tokens;
  }

  Future<AuthTokens> verifyLogin(String challenge, String code, String clientType, String deviceLabel) async {
    final generation = _tokenGeneration;
    final tokens = await apiClient.verifyLogin(challenge, code, clientType, deviceLabel);
    await _save(tokens, generation);
    return tokens;
  }

  Future<String?> confirmGoogleAccount() async {
    final generation = _tokenGeneration;

    final redirectUri = switch (kIsWeb) {
      true => browserAppBaseUri().resolve('profile/account/two-factor').toString(),
      false when _usesDesktopLoopbackOAuth => desktopOAuthRedirectUri,
      false => nativeOAuthRedirectUri,
    };

    final response = await withFreshAccessToken(
      (token) => apiClient.securityAction(token, '/auth/two-factor/google', {'redirect_uri': redirectUri}),
    );

    _requireGeneration(generation);
    final startUri = Uri.parse(response['authorization_url'] as String);
    final callback = await _openGoogle(startUri);
    _requireGeneration(generation);
    return callback == null ? null : _googleAuthorizationCode(callback);
  }

  String googleSecurityCode(Uri callback) {
    if (!consumeOAuthServer('${apiClient.config.apiBaseUri}')) {
      throw const AuthApiException(statusCode: 400, message: 'Confirm your Google account again.');
    }

    return _googleAuthorizationCode(callback);
  }

  Future<AuthTokens?> signInWithGoogle({required String clientType, String? deviceLabel}) async {
    final generation = ++_tokenGeneration;
    await apiClient.ensureServerReachable();

    final redirectUri = switch (kIsWeb) {
      true => _webOAuthRedirectUri(),
      false when _usesDesktopLoopbackOAuth => desktopOAuthRedirectUri,
      false => nativeOAuthRedirectUri,
    };

    _requireGeneration(generation);
    final callback = await _openGoogle(apiClient.googleOAuthStartUri(redirectUri));
    _requireGeneration(generation);

    if (callback == null) return null;

    return completeGoogleSignIn(callback, clientType: clientType, deviceLabel: deviceLabel);
  }

  Future<Uri?> _openGoogle(Uri startUri) async {
    if (kIsWeb) {
      rememberOAuthServer('${apiClient.config.apiBaseUri}');
      redirectTo(startUri.toString());
      return null;
    }

    final callbackUrl = await FlutterWebAuth2.authenticate(
      url: startUri.toString(),
      callbackUrlScheme: _usesDesktopLoopbackOAuth ? desktopOAuthRedirectUri : Uri.parse(nativeOAuthRedirectUri).scheme,
      options: const FlutterWebAuth2Options(useWebview: false),
    );

    return Uri.parse(callbackUrl);
  }

  Future<AuthTokens> completeGoogleSignIn(Uri callbackUri, {required String clientType, String? deviceLabel}) async {
    final generation = ++_tokenGeneration;

    if (!consumeOAuthServer('${apiClient.config.apiBaseUri}')) {
      throw const AuthApiException(
        statusCode: 400,
        message: 'The sign-in server changed or the callback expired. Start a new Google sign-in.',
      );
    }

    final code = _googleAuthorizationCode(callbackUri);
    final tokens = await apiClient.exchangeCode(code: code, clientType: clientType, deviceLabel: deviceLabel);
    await _save(tokens, generation);
    return tokens;
  }

  String _googleAuthorizationCode(Uri callbackUri) {
    final error = callbackUri.queryParameters['error'];

    if (error != null && error.isNotEmpty) {
      throw AuthApiException(
        statusCode: 400,
        code: error,
        message: switch (error) {
          'email_required' =>
            'Google did not provide an email address. Register with email, or contact your server operator for an existing account.',
          'verification_unavailable' => 'Sign-in failed. Please try again.',
          'account_exists' =>
            'An account with this email already exists. Sign in to that account before linking Google.',
          'access_denied' => 'Google sign-in was cancelled. You can try again.',
          _ => 'Google sign-in could not be completed. Please start a new sign-in.',
        },
      );
    }

    final code = callbackUri.queryParameters['code'];

    if (code == null || code.isEmpty) {
      throw const AuthApiException(statusCode: 400, message: 'OAuth callback did not include a code');
    }

    return code;
  }

  Future<DateTime> deleteAccount() => _withFreshAccessToken(apiClient.deleteAccount);

  Future<AuthTokens> recoverAccount(
    AccountDeletionAuthorization authorization, {
    String? code,
    required String clientType,
    String? deviceLabel,
  }) async {
    final generation = _tokenGeneration;

    final tokens = await apiClient.recoverAccount(
      authorization,
      code: code,
      clientType: clientType,
      deviceLabel: deviceLabel,
    );

    _requireGeneration(generation);
    await _save(tokens, generation);
    return tokens;
  }

  Future<void> logout() async {
    final accessToken = tokenStore.accessToken;
    await clearTokens();

    if (accessToken != null) {
      await apiClient.logout(accessToken);
    }
  }

  Future<PapyrusUser> _cacheProfile(Future<PapyrusUser> response) async {
    final generation = _tokenGeneration;
    final user = await response;

    await _serializeCredentials(() async {
      _requireGeneration(generation);
      final saved = await tokenStore.readSession();
      _requireGeneration(generation);
      final access = tokenStore.accessToken;

      if (access == null || saved == null) return;

      if (saved.user?.userId == user.userId) {
        await tokenStore.saveTokens(accessToken: access, refreshToken: saved.refreshToken, user: user);
      }
    });

    return user;
  }

  Future<PapyrusUser> currentUser(String token) => _cacheProfile(apiClient.currentUser(token));

  Future<PapyrusUser> updateCurrentUser({String? displayName, String? avatarUrl}) {
    return _withFreshAccessToken((accessToken) {
      return _cacheProfile(
        apiClient.updateCurrentUser(accessToken: accessToken, displayName: displayName, avatarUrl: avatarUrl),
      );
    });
  }

  Future<PapyrusUser> uploadProfilePhoto(Uint8List bytes, {required String displayName}) {
    return _withFreshAccessToken((accessToken) {
      return _cacheProfile(apiClient.uploadProfilePhoto(accessToken, bytes, displayName: displayName));
    });
  }

  Future<Uint8List> downloadProfilePhoto(String avatarUrl) {
    return _withFreshAccessToken((accessToken) => apiClient.downloadProfilePhoto(accessToken, avatarUrl));
  }

  Future<String> forgotPassword(String email) {
    return apiClient.forgotPassword(email);
  }

  Future<String> resetPassword({required String token, required String password}) {
    return apiClient.resetPassword(token: token, password: password);
  }

  Future<String> verifyEmail(String token) {
    return apiClient.verifyEmail(token);
  }

  Future<VerificationDelivery> resendVerification(String email) {
    return apiClient.resendVerification(email);
  }

  Future<PowerSyncToken> createPowerSyncToken() {
    return _withFreshAccessToken(apiClient.powerSyncToken);
  }

  Future<void> uploadPowerSyncBatch(List<Map<String, dynamic>> batch) {
    return _withFreshAccessToken((accessToken) {
      return apiClient.uploadPowerSyncBatch(accessToken, batch);
    });
  }

  Future<MediaStorageUsage> fetchMediaUsage() {
    return _withFreshAccessToken(apiClient.fetchMediaUsage);
  }

  Future<MediaAsset> uploadMedia(MediaUploadPayload payload) {
    return _withFreshAccessToken((accessToken) {
      return apiClient.uploadMedia(accessToken, payload);
    });
  }

  Future<Uint8List> downloadMedia(String assetId) {
    return _withFreshAccessToken((accessToken) {
      return apiClient.downloadMedia(accessToken, assetId);
    });
  }

  Future<void> deleteMedia(String assetId) {
    return _withFreshAccessToken((accessToken) {
      return apiClient.deleteMedia(accessToken, assetId);
    });
  }

  Future<void> clearTokens() {
    cancelPendingAuthentication();
    return _serializeCredentials(tokenStore.clear);
  }

  Future<void> _clearRejectedCredentials(AuthApiException error) async {
    final clearing = clearTokens();
    final generation = _tokenGeneration;
    await clearing;

    if (generation != _tokenGeneration) return;

    if (error.code == 'EMAIL_VERIFICATION_REQUIRED') {
      onVerificationRequired?.call(error);
    } else {
      onSessionEnded?.call();
    }
  }

  Future<T> withFreshAccessToken<T>(Future<T> Function(String accessToken) action) {
    return _withFreshAccessToken(action);
  }

  Future<String> _requireAccessToken() async {
    final currentAccessToken = tokenStore.accessToken;

    if (currentAccessToken != null) {
      return currentAccessToken;
    }

    final tokens = await refresh();
    return tokens.accessToken;
  }

  void _requireGeneration(int generation) {
    if (generation != _tokenGeneration) {
      throw const AuthApiException(statusCode: 401, message: 'Session changed. Please sign in again.');
    }
  }

  Future<void> _serializeCredentials(Future<void> Function() action) {
    final operation = _credentialOperation.then((_) => action());
    _credentialOperation = operation.then<void>((_) {}, onError: (Object error) {});
    return operation;
  }

  Future<void> _save(AuthTokens tokens, int generation) async {
    final missingCredentials = tokens.accessToken.isEmpty || tokens.refreshToken.isEmpty;
    final invalidSession = tokens.user.userId.isEmpty || tokens.expiresIn <= 0;

    if (missingCredentials || invalidSession) {
      throw const FormatException('Invalid authentication response');
    }

    await _serializeCredentials(() async {
      _requireGeneration(generation);
      await tokenStore.saveTokens(
        accessToken: tokens.accessToken,
        refreshToken: tokens.refreshToken,
        user: tokens.user,
      );

      if (generation != _tokenGeneration) {
        await tokenStore.clear();
        _requireGeneration(generation);
      }
    });
  }

  Future<T> _withFreshAccessToken<T>(Future<T> Function(String accessToken) action) async {
    final generation = _tokenGeneration;

    try {
      final result = await _retryUnauthorized(action, generation);

      if (generation == _tokenGeneration) {
        onServiceAvailable?.call();
      }

      return result;
    } catch (error) {
      if (generation == _tokenGeneration) {
        await _handleRequestFailure(error);
      }

      rethrow;
    }
  }

  Future<void> _handleRequestFailure(Object error) async {
    if (isServiceUnavailable(error)) {
      onServiceUnavailable?.call();
    } else if (error is AuthApiException &&
        (error.code == 'EMAIL_VERIFICATION_REQUIRED' || error.code == 'ACCOUNT_DISABLED')) {
      await _clearRejectedCredentials(error);
    }
  }

  Future<T> _retryUnauthorized<T>(Future<T> Function(String) action, int generation) async {
    try {
      final token = await _requireAccessToken();
      _requireGeneration(generation);
      return await action(token);
    } on AuthApiException catch (error) {
      if (error.statusCode != 401) {
        rethrow;
      }

      _requireGeneration(generation);
      final tokens = await refresh();
      _requireGeneration(generation);
      return await action(tokens.accessToken);
    }
  }

  String _webOAuthRedirectUri() {
    return browserAppBaseUri().resolve('auth/callback').toString();
  }
}
