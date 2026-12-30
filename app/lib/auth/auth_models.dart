enum AuthStatus { bootstrapping, signedOut, authenticating, signedIn, refreshing, authError }

class PapyrusUser {
  final String userId;
  final String? email;
  final String displayName;
  final String? avatarUrl;
  final bool isAdmin;
  final bool emailVerified;
  final DateTime? createdAt;
  final DateTime? lastLoginAt;
  final List<String> connectedProviders;

  const PapyrusUser({
    required this.userId,
    required this.email,
    required this.displayName,
    required this.avatarUrl,
    this.isAdmin = false,
    required this.emailVerified,
    required this.createdAt,
    required this.lastLoginAt,
    this.connectedProviders = const [],
  });

  PapyrusUser withoutAdminAccess() => PapyrusUser(
    userId: userId,
    email: email,
    displayName: displayName,
    avatarUrl: avatarUrl,
    emailVerified: emailVerified,
    createdAt: createdAt,
    lastLoginAt: lastLoginAt,
    connectedProviders: connectedProviders,
  );

  factory PapyrusUser.fromJson(Map<String, dynamic> json) {
    return PapyrusUser(
      userId: json['user_id'] as String,
      email: json['email'] as String?,
      displayName: json['display_name'] as String? ?? 'Papyrus User',
      avatarUrl: json['avatar_url'] as String?,
      isAdmin: json['role'] == 'admin',
      emailVerified: json['email_verified'] as bool? ?? false,
      createdAt: _parseDateTime(json['created_at']),
      lastLoginAt: _parseDateTime(json['last_login_at']),
      connectedProviders: List<String>.unmodifiable(json['connected_providers'] as List),
    );
  }
}

class AuthTokens {
  final String accessToken;
  final String refreshToken;
  final String tokenType;
  final int expiresIn;
  final PapyrusUser user;

  const AuthTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.tokenType,
    required this.expiresIn,
    required this.user,
  });

  factory AuthTokens.fromJson(Map<String, dynamic> json) {
    return AuthTokens(
      accessToken: json['access_token'] as String,
      refreshToken: json['refresh_token'] as String,
      tokenType: json['token_type'] as String? ?? 'Bearer',
      expiresIn: json['expires_in'] as int,
      user: PapyrusUser.fromJson(json['user'] as Map<String, dynamic>),
    );
  }
}

class PowerSyncToken {
  final String token;
  final int expiresIn;

  const PowerSyncToken({required this.token, required this.expiresIn});

  factory PowerSyncToken.fromJson(Map<String, dynamic> json) {
    return PowerSyncToken(token: json['token'] as String, expiresIn: json['expires_in'] as int);
  }
}

DateTime? _parseDateTime(Object? value) {
  if (value is! String || value.isEmpty) {
    return null;
  }

  return DateTime.tryParse(value);
}

class AccountDeletionAuthorization {
  final String token;
  final String userId;
  final String? email;
  final bool twoFactor;
  final bool deletionPending;
  final DateTime deletionDueAt;
  final DateTime expiresAt;

  const AccountDeletionAuthorization({
    required this.token,
    required this.userId,
    required this.email,
    this.twoFactor = false,
    required this.deletionPending,
    required this.deletionDueAt,
    required this.expiresAt,
  });

  factory AccountDeletionAuthorization.fromJson(Map<String, dynamic> json) {
    return AccountDeletionAuthorization(
      token: json['authorization_token'] as String,
      userId: json['user_id'] as String,
      email: json['email'] as String?,
      twoFactor: json['two_factor'] == true,
      deletionPending: json['deletion_pending'] as bool,
      deletionDueAt: DateTime.parse(json['deletion_due_at'] as String),
      expiresAt: DateTime.parse(json['expires_at'] as String),
    );
  }
}

class PendingVerification {
  final String? email;
  final int resendAfter;

  const PendingVerification({required this.email, required this.resendAfter});

  factory PendingVerification.fromJson(Map<String, dynamic> json) {
    final email = json['email'];
    final seconds = json['resend_after'];

    if ((email != null && (email is! String || email.isEmpty)) || seconds is! int || seconds < 0) {
      throw const FormatException('Invalid verification response');
    }

    return PendingVerification(email: email as String?, resendAfter: seconds);
  }
}

class VerificationDelivery {
  final String message;
  final int resendAfter;

  const VerificationDelivery({required this.message, required this.resendAfter});

  factory VerificationDelivery.fromJson(Map<String, dynamic> json) {
    final message = json['message'];
    final seconds = json['resend_after'];

    if (message is! String || message.isEmpty || seconds is! int || seconds < 0) {
      throw const FormatException('Invalid verification delivery response');
    }

    return VerificationDelivery(message: message, resendAfter: seconds);
  }
}
