import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:papyrus/admin/server_storage.dart';
import 'package:papyrus/admin/user_directory.dart';
import 'package:papyrus/auth/auth_models.dart';
import 'package:papyrus/auth/papyrus_api_config.dart';
import 'package:papyrus/auth/upload_cooldowns.dart';
import 'package:papyrus/media/media_models.dart';

bool isServiceUnavailable(Object error) => switch (error) {
  TimeoutException() || http.ClientException() => true,
  AuthApiException(statusCode: 408 || >= 500) => true,
  _ => false,
};

bool isTemporaryServiceFailure(Object error) =>
    isServiceUnavailable(error) || error is AuthApiException && error.statusCode == 429 && error.retryAfter != null;

class AuthApiException implements Exception {
  final int statusCode;
  final String message;
  final String? code;
  final Duration? retryAfter;
  final AccountDeletionAuthorization? recoveryAuthorization;
  final String? factorChallenge;
  final PendingVerification? pendingVerification;

  const AuthApiException({
    required this.statusCode,
    required this.message,
    this.code,
    this.retryAfter,
    this.recoveryAuthorization,
    this.factorChallenge,
    this.pendingVerification,
  });

  @override
  String toString() => message;
}

class AuthApiClient {
  static const serverUnavailableMessage = 'Unable to connect. Please try again.';
  static const verificationUnavailableMessage = 'Couldn’t send the verification email. Please try again.';
  static const rateLimitMessage = 'Too many requests. Please try again later.';

  final PapyrusApiConfig config;
  final http.Client _httpClient;
  final DateTime Function() _now;
  final UploadCooldowns _uploadCooldowns;
  DateTime? _nextHealthCheck;

  AuthApiClient({
    required this.config,
    http.Client? httpClient,
    DateTime Function()? now,
    UploadCooldowns? uploadCooldowns,
  }) : _httpClient = httpClient ?? http.Client(),
       _now = now ?? DateTime.now,
       _uploadCooldowns = uploadCooldowns ?? UploadCooldowns.shared;

  Future<bool> checkServerHealth() async {
    if (_nextHealthCheck?.isAfter(_now()) == true) {
      return false;
    }

    final response = await _httpClient
        .get(
          config.serverBaseUri.resolve('/health'),
          headers: {'Accept': 'application/json'},
        )
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 429 || response.statusCode == 503 && response.headers.containsKey('retry-after')) {
      _nextHealthCheck = _now().add(_retryAfter(response.headers['retry-after']));
    }

    if (response.statusCode != 200) {
      return false;
    }

    final body = jsonDecode(response.body);
    return body is Map && body['status'] == 'healthy';
  }

  Future<void> ensureServerReachable() async {
    try {
      final response = await _httpClient.get(config.serverBaseUri.resolve('/health'));

      if (response.statusCode >= 200 && response.statusCode < 300) {
        return;
      }
    } catch (_) {
      throw const AuthApiException(statusCode: 0, message: serverUnavailableMessage);
    }

    throw const AuthApiException(statusCode: 0, message: serverUnavailableMessage);
  }

  Uri googleOAuthStartUri(String redirectUri) {
    return config.endpoint('/auth/oauth/google/start', {'redirect_uri': redirectUri});
  }

  Future<PendingVerification> register({
    required String email,
    required String password,
    required String displayName,
    String clientType = 'mobile',
    String? deviceLabel,
  }) async {
    final json = await _postJson(
      config.endpoint('/auth/register'),
      body: {
        'email': email,
        'password': password,
        'display_name': displayName,
        'client_type': clientType,
        'device_label': deviceLabel,
      },
    );

    if (json['status'] == 'verification_required' &&
        json['email'] is String &&
        json['message'] is String &&
        !json.containsKey('access_token') &&
        !json.containsKey('refresh_token')) {
      return PendingVerification.fromJson(json);
    }

    // Revoke unexpected credentials without installing an authenticated session.
    final accessToken = json['access_token'];

    if (accessToken is String && accessToken.isNotEmpty) {
      try {
        await logout(accessToken);
      } catch (_) {
        // Never install the rejected session, even when revocation is unavailable.
      }
    }

    throw const FormatException('Expected pending registration');
  }

  Future<AuthTokens> login({
    required String email,
    required String password,
    String clientType = 'mobile',
    String? deviceLabel,
  }) async {
    final json = await _postJson(
      config.endpoint('/auth/login'),
      body: {'email': email, 'password': password, 'client_type': clientType, 'device_label': deviceLabel},
    );

    return AuthTokens.fromJson(json);
  }

  Future<AuthTokens> refresh(String refreshToken) async {
    final json = await _postJson(config.endpoint('/auth/refresh'), body: {'refresh_token': refreshToken});
    return AuthTokens.fromJson(json);
  }

  Future<AuthTokens> exchangeCode({required String code, String clientType = 'mobile', String? deviceLabel}) async {
    final json = await _postJson(
      config.endpoint('/auth/exchange-code'),
      body: {'code': code, 'client_type': clientType, 'device_label': deviceLabel},
    );

    return AuthTokens.fromJson(json);
  }

  Future<void> logout(String accessToken) async {
    await _postJson(config.endpoint('/auth/logout'), accessToken: accessToken);
  }

  Future<PapyrusUser> currentUser(String accessToken) async {
    final json = await _getJson(config.endpoint('/users/me'), accessToken: accessToken);
    return PapyrusUser.fromJson(json);
  }

  Future<PapyrusUser> updateCurrentUser({required String accessToken, String? displayName, String? avatarUrl}) async {
    final body = <String, Object?>{};

    if (displayName != null) {
      body['display_name'] = displayName;
    }

    if (avatarUrl != null) {
      body['avatar_url'] = avatarUrl;
    }

    final json = await _patchJson(config.endpoint('/users/me'), accessToken: accessToken, body: body);
    return PapyrusUser.fromJson(json);
  }

  Future<DateTime> deleteAccount(String accessToken) async {
    final json = await _postJson(config.endpoint('/account-deletion/current'), accessToken: accessToken);
    return DateTime.parse(json['deletion_due_at'] as String);
  }

  Future<PapyrusUser> uploadProfilePhoto(String accessToken, Uint8List bytes, {required String displayName}) {
    return _withUploadCooldown('/users/me/avatar', accessToken, () async {
      final request = http.MultipartRequest('POST', config.endpoint('/users/me/avatar'))
        ..headers.addAll(_authHeaders(accessToken))
        ..fields['display_name'] = displayName
        ..files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: 'avatar.jpg', contentType: MediaType('image', 'jpeg')),
        );

      final response = await http.Response.fromStream(await _httpClient.send(request));
      return PapyrusUser.fromJson(_decodeResponse(response));
    });
  }

  Future<Uint8List> downloadProfilePhoto(String accessToken, String avatarUrl) async {
    if (!RegExp(r'^/users/me/avatar/[0-9a-fA-F-]{36}$').hasMatch(avatarUrl)) {
      throw const AuthApiException(statusCode: 0, message: 'Invalid profile photo');
    }

    final response = await _httpClient.get(config.endpoint(avatarUrl), headers: _authHeaders(accessToken));

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response.bodyBytes;
    }

    _decodeResponse(response);
    throw const AuthApiException(statusCode: 0, message: 'Photo download failed');
  }

  Future<Map<String, dynamic>> securityStatus(String token) {
    return _getJson(config.endpoint('/auth/security'), accessToken: token).timeout(const Duration(seconds: 15));
  }

  Future<Map<String, dynamic>> securityAction(String token, String path, Map<String, Object?> body) {
    return _postJson(config.endpoint(path), accessToken: token, body: body);
  }

  Future<AuthTokens> verifyLogin(String challenge, String code, String clientType, String? deviceLabel) async {
    final json = await _postJson(
      config.endpoint('/auth/two-factor/login'),
      body: {
        'challenge': challenge,
        'code': code,
        'client_type': clientType,
        'device_label': deviceLabel,
      },
    );

    return AuthTokens.fromJson(json);
  }

  Future<AuthTokens> recoverAccount(
    AccountDeletionAuthorization authorization, {
    String? code,
    required String clientType,
    String? deviceLabel,
  }) async {
    final json = await _postJson(
      config.endpoint('/account-deletion/cancel'),
      body: {
        'authorization_token': authorization.token,
        'code': ?code,
        'client_type': clientType,
        'device_label': deviceLabel,
      },
    );

    return AuthTokens.fromJson(json);
  }

  Future<String> forgotPassword(String email) async {
    final json = await _postJson(config.endpoint('/auth/forgot-password'), body: {'email': email});
    return json['message'] as String? ?? 'If the email is registered, a reset link has been sent';
  }

  Future<String> resetPassword({required String token, required String password}) async {
    final json = await _postJson(config.endpoint('/auth/reset-password'), body: {'token': token, 'password': password});
    return json['message'] as String? ?? 'Password has been reset successfully';
  }

  Future<String> verifyEmail(String token) async {
    final json = await _postJson(config.endpoint('/auth/verify-email'), body: {'token': token});
    final message = json['message'];

    if (message is! String || message.isEmpty) {
      throw const FormatException('Invalid verification response');
    }

    return message;
  }

  Future<VerificationDelivery> resendVerification(String email) async {
    final json = await _postJson(config.endpoint('/auth/resend-verification'), body: {'email': email});
    return VerificationDelivery.fromJson(json);
  }

  Future<PowerSyncToken> powerSyncToken(String accessToken) async {
    final json = await _postJson(config.endpoint('/auth/powersync-token'), accessToken: accessToken);
    return PowerSyncToken.fromJson(json);
  }

  Future<void> uploadPowerSyncBatch(String accessToken, List<Map<String, dynamic>> batch) async {
    await _withUploadCooldown('/sync/powersync-upload', accessToken, () async {
      await _postJson(config.endpoint('/sync/powersync-upload'), accessToken: accessToken, body: {'batch': batch});
    });
  }

  Future<ServerStorage> adminStorage(String accessToken) async {
    return ServerStorage.fromJson(await _getJson(config.endpoint('/admin/storage'), accessToken: accessToken));
  }

  Future<UserDirectory> adminUsers(String accessToken, int page, DirectoryColumn column, bool descending) async {
    final uri = config.endpoint('/admin/users', {
      'page': '$page',
      'limit': '20',
      'sort_by': column.sortField,
      'descending': '$descending',
    });

    return UserDirectory.fromJson(await _getJson(uri, accessToken: accessToken));
  }

  Future<Uint8List> exportBackup(String token, String owner) async {
    final response = await _httpClient.get(
      config.endpoint('/sync/backup/$owner'),
      headers: {..._authHeaders(token), 'Accept': 'application/zip'},
    );

    if (response.statusCode == 200) return response.bodyBytes;
    _decodeResponse(response);
    throw const AuthApiException(statusCode: 0, message: 'Backup download failed');
  }

  /// A missing acknowledgement must be resolved before allowing further edits.
  Future<bool> restoreBackup(String token, String owner, Uint8List bytes, String attempt) async {
    final request = http.MultipartRequest('POST', config.endpoint('/sync/backup/$owner', {'attempt': attempt}))
      ..headers.addAll(_authHeaders(token))
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: 'papyrus.zip',
          contentType: MediaType('application', 'zip'),
        ),
      );
    final http.Response response;
    try {
      response = await http.Response.fromStream(await _httpClient.send(request));
    } catch (_) {
      return false;
    }
    if (response.statusCode == 204) return true;
    if (response.statusCode >= 400 && response.statusCode < 500 && response.statusCode != 408) {
      _decodeResponse(response);
    }
    return false;
  }

  Future<bool> resolveRestore(String token, String owner, String attempt) async {
    final response = await _httpClient.post(
      config.endpoint('/sync/backup/$owner/resolve/$attempt'),
      headers: _authHeaders(token),
    );
    return _decodeResponse(response)['committed'] as bool;
  }

  Future<MediaStorageUsage> fetchMediaUsage(String accessToken) async {
    final json = await _getJson(
      config.endpoint('/media/usage'),
      accessToken: accessToken,
    ).timeout(const Duration(seconds: 15));
    return MediaStorageUsage.fromJson(json);
  }

  Future<MediaAsset> uploadMedia(String accessToken, MediaUploadPayload payload) {
    return _withUploadCooldown('/media', accessToken, () => _uploadMedia(accessToken, payload));
  }

  Future<MediaAsset> _uploadMedia(String accessToken, MediaUploadPayload payload) async {
    final abort = Completer<void>();
    final request = http.AbortableMultipartRequest('POST', config.endpoint('/media'), abortTrigger: abort.future)
      ..headers.addAll(_authHeaders(accessToken))
      ..fields['book_id'] = payload.bookId
      ..fields['kind'] = payload.kind.apiValue
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          payload.bytes,
          filename: payload.filename,
          contentType: _mediaType(payload.contentType),
        ),
      );

    final response = await _sendWithDeadline(request, abort, const Duration(minutes: 5));

    // Reverse proxies can reject the upload before the API receives it.
    if (response.statusCode == 413) {
      throw const AuthApiException(statusCode: 413, message: 'File too large');
    }

    return MediaAsset.fromJson(_decodeResponse(response));
  }

  Future<Uint8List> downloadMedia(String accessToken, String assetId) async {
    final response = await _httpClient.get(config.endpoint('/media/$assetId'), headers: _authHeaders(accessToken));

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response.bodyBytes;
    }

    _decodeResponse(response);
    throw const AuthApiException(statusCode: 0, message: 'Media download failed');
  }

  Future<void> deleteMedia(String accessToken, String assetId) async {
    final response = await _httpClient.delete(config.endpoint('/media/$assetId'), headers: _authHeaders(accessToken));

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return;
    }

    _decodeResponse(response);
  }

  Future<Map<String, dynamic>> _getJson(Uri uri, {String? accessToken}) async {
    final response = await _httpClient.get(uri, headers: _headers(accessToken));
    return _decodeResponse(response);
  }

  Future<Map<String, dynamic>> _postJson(Uri uri, {Map<String, Object?>? body, String? accessToken}) async {
    final abort = Completer<void>();
    final request = http.AbortableRequest('POST', uri, abortTrigger: abort.future)
      ..headers.addAll(_headers(accessToken));

    if (body != null) {
      request.body = jsonEncode(body);
    }

    return _decodeResponse(await _sendWithDeadline(request, abort, const Duration(minutes: 1)));
  }

  Future<http.Response> _sendWithDeadline(http.BaseRequest request, Completer<void> abort, Duration timeout) {
    return _httpClient
        .send(request)
        .then(http.Response.fromStream)
        .timeout(
          timeout,
          onTimeout: () {
            abort.complete();
            throw TimeoutException('No response from server', timeout);
          },
        );
  }

  Future<Map<String, dynamic>> _patchJson(
    Uri uri, {
    required String accessToken,
    required Map<String, Object?> body,
  }) async {
    final response = await _httpClient.patch(uri, headers: _headers(accessToken), body: jsonEncode(body));
    return _decodeResponse(response);
  }

  Map<String, String> _headers(String? accessToken) {
    return {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (accessToken != null) 'Authorization': 'Bearer $accessToken',
    };
  }

  Map<String, String> _authHeaders(String accessToken) {
    return {'Accept': 'application/json', 'Authorization': 'Bearer $accessToken'};
  }

  MediaType _mediaType(String contentType) {
    final parts = contentType.split('/');

    if (parts.length != 2) {
      return MediaType('application', 'octet-stream');
    }

    return MediaType(parts[0], parts[1]);
  }

  Map<String, dynamic> _decodeResponse(http.Response response) {
    if (response.statusCode == 429) {
      String? retryHeader = response.headers['retry-after'];

      if (retryHeader == null) {
        try {
          final body = jsonDecode(response.body);
          final seconds = body['error']['details']['retry_after'];

          if (seconds is int && seconds >= 0) {
            retryHeader = '$seconds';
          }
        } catch (_) {
          // Proxies may return a non-JSON rate-limit response.
        }
      }

      throw AuthApiException(
        statusCode: 429,
        code: 'RATE_LIMIT_EXCEEDED',
        message: rateLimitMessage,
        retryAfter: _retryAfter(retryHeader),
      );
    }

    if (response.statusCode >= 500 && !response.body.trimLeft().startsWith('{')) {
      throw AuthApiException(statusCode: response.statusCode, message: serverUnavailableMessage);
    }

    final decoded = response.body.isEmpty ? <String, dynamic>{} : jsonDecode(response.body) as Map<String, dynamic>;

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return decoded;
    }

    final error = decoded['error'];

    if (error is Map<String, dynamic>) {
      throw AuthApiException(
        statusCode: response.statusCode,
        code: error['code'] as String?,
        retryAfter: response.headers.containsKey('retry-after') ? _retryAfter(response.headers['retry-after']) : null,
        factorChallenge: error['code'] == 'TWO_FACTOR_REQUIRED' ? error['details']['challenge'] as String : null,
        pendingVerification: error['code'] == 'EMAIL_VERIFICATION_REQUIRED'
            ? PendingVerification.fromJson(error['details'] as Map<String, dynamic>)
            : null,
        recoveryAuthorization: error['code'] == 'ACCOUNT_DELETION_PENDING'
            ? AccountDeletionAuthorization.fromJson(error['details']['authorization'] as Map<String, dynamic>)
            : null,
        message: error['code'] == 'VERIFICATION_UNAVAILABLE'
            ? verificationUnavailableMessage
            : error['message'] as String? ?? 'Authentication request failed',
      );
    }

    throw AuthApiException(statusCode: response.statusCode, message: 'Authentication request failed');
  }

  Duration _retryAfter(String? value) {
    final seconds = int.tryParse(value ?? '');

    if (seconds != null && seconds >= 0) {
      return Duration(seconds: seconds);
    }

    if (value != null) {
      try {
        final remaining = parseHttpDate(value).difference(_now());
        return remaining.isNegative ? Duration.zero : remaining;
      } on FormatException {
        return const Duration(minutes: 1);
      }
    }

    return const Duration(minutes: 1);
  }

  Future<T> _withUploadCooldown<T>(String path, String accessToken, Future<T> Function() upload) async {
    final endpoint = config.endpoint(path);
    final remaining = _uploadCooldowns.remaining(endpoint, accessToken, _now());

    if (remaining != null) {
      throw AuthApiException(
        statusCode: 429,
        code: 'RATE_LIMIT_EXCEEDED',
        message: rateLimitMessage,
        retryAfter: remaining,
      );
    }

    try {
      return await upload();
    } on AuthApiException catch (error) {
      if (error.statusCode == 429) {
        _uploadCooldowns.deferUntil(endpoint, accessToken, _now().add(error.retryAfter ?? const Duration(minutes: 1)));
      }

      rethrow;
    }
  }
}
