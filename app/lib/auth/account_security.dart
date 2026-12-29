import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/auth/auth_repository.dart';

class SecurityStatus {
  final bool hasPassword;
  final bool twoFactor;
  final int recoveryCodesLeft;
  final bool canReplaceAfterRecovery;
  final List<AccountSession> sessions;

  SecurityStatus.fromJson(Map<String, dynamic> json)
    : hasPassword = json['has_password'] as bool,
      twoFactor = json['two_factor'] as bool,
      canReplaceAfterRecovery = json['can_replace_after_recovery'] == true,
      recoveryCodesLeft = json['recovery_codes_left'] as int,
      sessions = [for (final item in json['sessions'] as List) AccountSession.fromJson(item as Map<String, dynamic>)];
}

class AccountSession {
  final String id;
  final bool current;
  final String clientType;
  final String? deviceLabel;
  final DateTime created;

  AccountSession.fromJson(Map<String, dynamic> json)
    : id = json['session_id'] as String,
      current = json['current'] as bool,
      clientType = json['client_type'] as String,
      deviceLabel = json['device_label'] as String?,
      created = DateTime.parse(json['created_at'] as String).toLocal();
}

typedef PasswordChange = ({String current, String password, String? code});

enum SetupMethod {
  password('password'),
  google('google_code'),
  authenticator('code');

  const SetupMethod(this.field);
  final String field;
}

typedef AuthenticatorSetup = ({String ticket, String uri, String key});
typedef RecoveryCodes = ({String ticket, List<String> codes});

class AccountSecurity {
  final AuthRepository _repository;
  final Future<T> Function<T>(Future<T> Function(String) action) _authorized;
  final bool Function() _active;
  SecurityStatus? _latestStatus;
  int _revision = 0;

  /// Only the current session can reuse these rows while a fresh request runs.
  SecurityStatus? get latestStatus => _active() ? _latestStatus : null;

  AccountSecurity(this._repository, this._authorized, this._active);

  void _requireOwner() {
    if (!_active()) throw StateError('The active account changed.');
  }

  Future<Map<String, dynamic>> _request(String path, Map<String, Object?> body) async {
    _requireOwner();

    final result = await _authorized((token) {
      _requireOwner();
      return _repository.apiClient.securityAction(token, path, body);
    });

    _requireOwner();
    return result;
  }

  Future<SecurityStatus> status() async {
    _requireOwner();
    final revision = ++_revision;
    final data = await _authorized(_repository.apiClient.securityStatus);
    _requireOwner();
    final status = SecurityStatus.fromJson(data);
    if (revision == _revision) _latestStatus = status;
    return status;
  }

  Future<void> revoke(AccountSession? session) async {
    await _request('/auth/sessions/revoke', {'target': session?.id ?? 'others'});
  }

  Future<void> changePassword(PasswordChange change) async {
    await _request('/users/me/change-password', {
      'current_password': change.current,
      'new_password': change.password,
      'code': ?change.code,
    });
  }

  Future<AuthenticatorSetup?> googleSetup([Uri? callback]) async {
    _requireOwner();
    final code = callback == null ? await _repository.confirmGoogleAccount() : _repository.googleSecurityCode(callback);

    if (code == null) return null;

    return start(SetupMethod.google, code);
  }

  Future<AuthenticatorSetup> start(SetupMethod method, String? proof) async {
    final data = await _request('/auth/two-factor/start', {method.field: ?proof});

    return (ticket: data['ticket'] as String, uri: data['uri'] as String, key: data['key'] as String);
  }

  RecoveryCodes _codes(Map<String, dynamic> data) =>
      (ticket: data['ticket'] as String, codes: List<String>.from(data['codes'] as List));

  Future<RecoveryCodes?> verify(AuthenticatorSetup setup, String code) async {
    final data = await _request('/auth/two-factor/verify', {'ticket': setup.ticket, 'code': code});
    return data.containsKey('codes') ? _codes(data) : null;
  }

  Future<RecoveryCodes> regenerate(String code) async =>
      _codes(await _request('/auth/two-factor/regenerate', {'code': code}));

  Future<void> confirm(RecoveryCodes recovery) async {
    await _request('/auth/two-factor/confirm', {'ticket': recovery.ticket});
  }

  Future<void> disable(String code) async {
    await _request('/auth/two-factor/disable', {'code': code});
  }
}

String securityError(Object error) {
  if (error is AuthApiException) {
    if (error.statusCode == 404) return 'This server doesn’t support account security yet.';
    return error.message;
  }

  return AuthApiClient.serverUnavailableMessage;
}

enum SecurityPage {
  password('change-password', 'Change password'),
  factor('two-factor', 'Two-factor authentication'),
  sessions('sessions', 'Active sessions');

  const SecurityPage(this.path, this.title);
  final String path;
  final String title;
}
