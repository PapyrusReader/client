import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:papyrus/auth/auth_models.dart';

abstract class RefreshTokenStorage {
  Future<String?> read();

  Future<void> write(String refreshToken);

  Future<void> delete();
}

class SecureRefreshTokenStorage implements RefreshTokenStorage {
  static const _refreshTokenKey = 'papyrus_refresh_token';

  final FlutterSecureStorage _storage;
  final String namespace;

  const SecureRefreshTokenStorage([this._storage = const FlutterSecureStorage()]) : namespace = 'default';

  const SecureRefreshTokenStorage.scoped(this.namespace, [this._storage = const FlutterSecureStorage()]);

  String get _storageKey {
    if (namespace == 'default') {
      return _refreshTokenKey;
    }

    return '$_refreshTokenKey.$namespace';
  }

  @override
  Future<String?> read() => _storage.read(key: _storageKey);

  @override
  Future<void> write(String refreshToken) {
    return _storage.write(key: _storageKey, value: refreshToken);
  }

  @override
  Future<void> delete() => _storage.delete(key: _storageKey);
}

class TokenStore {
  final RefreshTokenStorage _refreshTokenStorage;

  String? _accessToken;

  TokenStore(this._refreshTokenStorage);

  String? get accessToken => _accessToken;

  bool get hasAccessToken => _accessToken != null;

  void setAccessToken(String accessToken) {
    _accessToken = accessToken;
  }

  Future<({String refreshToken, PapyrusUser? user})?> readSession() async {
    final stored = await _refreshTokenStorage.read();

    if (stored == null || stored.isEmpty) {
      return null;
    }

    // Older installations stored only the opaque refresh token.
    if (!stored.startsWith('{')) {
      return (refreshToken: stored, user: null);
    }

    final session = jsonDecode(stored) as Map<String, dynamic>;
    final token = session['refresh_token'] as String;
    final user = PapyrusUser.fromJson(session['user'] as Map<String, dynamic>);

    if (token.isEmpty || user.userId.isEmpty) {
      return null;
    }

    return (refreshToken: token, user: user.withoutAdminAccess());
  }

  Future<String?> readRefreshToken() async => (await readSession())?.refreshToken;

  Future<void> saveTokens({required String accessToken, required String refreshToken, PapyrusUser? user}) async {
    // Replace the identity and credential together, including on account switches.
    final stored = user == null
        ? refreshToken
        : jsonEncode({
            'refresh_token': refreshToken,
            'user': {
              'user_id': user.userId,
              'email': user.email,
              'display_name': user.displayName,
              'avatar_url': user.avatarUrl,
              'email_verified': user.emailVerified,
              'connected_providers': user.connectedProviders,
            },
          });

    await _refreshTokenStorage.write(stored);
    _accessToken = accessToken;
  }

  Future<void> clear() async {
    _accessToken = null;
    await _refreshTokenStorage.delete();
  }
}
