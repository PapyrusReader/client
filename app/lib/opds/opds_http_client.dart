import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:papyrus/auth/papyrus_api_config.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:papyrus/opds/opds_resource_cache.dart';

class OpdsCancelled extends OpdsException {
  const OpdsCancelled() : super('Download cancelled.');
}

class OpdsAuthorizationException extends OpdsException {
  const OpdsAuthorizationException(super.message);
}

class OpdsRateLimitException extends OpdsException {
  const OpdsRateLimitException(this.retrySeconds) : super('Too many requests. Please wait and retry.');

  final int retrySeconds;

  factory OpdsRateLimitException.fromResponse(String? header, Object? details) {
    final seconds = int.tryParse(header ?? '');

    if (seconds != null && seconds >= 0) {
      return OpdsRateLimitException(seconds);
    }

    if (header != null) {
      try {
        final delay = parseHttpDate(header).difference(DateTime.now());
        return OpdsRateLimitException(delay.isNegative ? 0 : (delay.inMilliseconds / 1000).ceil());
      } on FormatException {
        // The relay can also supply the delay in its error response.
      }
    }

    final fallback = details is Map ? details['retry_after'] : null;
    return OpdsRateLimitException(fallback is int && fallback > 0 ? fallback : 0);
  }
}

class _OpdsRelayBusy extends OpdsException {
  const _OpdsRelayBusy(super.message);
}

/// Connection failures refer to the selected Papyrus relay server.
class OpdsConnectionException extends OpdsException {
  const OpdsConnectionException()
    : super(
        'Could not reach the Papyrus catalog server or the download was interrupted. Check your connection and retry.',
      );
}

class OpdsCancellation {
  bool _cancelled = false;
  final Set<void Function()> _listeners = {};
  bool get isCancelled => _cancelled;

  void check() {
    if (_cancelled) {
      throw const OpdsCancelled();
    }
  }

  void cancel() {
    if (_cancelled) {
      return;
    }

    _cancelled = true;

    for (final listener in _listeners.toList()) {
      listener();
    }

    _listeners.clear();
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void removeListener(void Function() listener) => _listeners.remove(listener);
}

/// Relays every resource through the backend without Papyrus bearer tokens.
class OpdsHttpClient {
  OpdsHttpClient({http.Client Function()? clientFactory, PapyrusApiConfig Function()? apiConfig, this.cache})
    : _clientFactory = clientFactory ?? http.Client.new,
      _apiConfig = apiConfig ?? PapyrusApiConfig.fromEnvironment;

  final http.Client Function() _clientFactory;
  final PapyrusApiConfig Function() _apiConfig;
  final OpdsResourceCache? cache;
  final _waitingRequests = Queue<Completer<void>>();
  int _activeRequests = 0;

  Future<void> _acquire(OpdsCancellation? cancellation) async {
    cancellation?.check();

    if (_activeRequests < 4) {
      _activeRequests++;
      return;
    }

    final pending = Completer<void>();
    _waitingRequests.add(pending);

    void cancel() {
      if (_waitingRequests.remove(pending)) {
        pending.completeError(const OpdsCancelled());
      }
    }

    cancellation?.addListener(cancel);

    try {
      await pending.future;
    } finally {
      cancellation?.removeListener(cancel);
    }
  }

  void _release() {
    if (_waitingRequests.isNotEmpty) {
      _waitingRequests.removeFirst().complete();
    } else {
      _activeRequests--;
    }
  }

  Future<OpdsResponse> get(
    OpdsCatalog catalog,
    Uri uri, {
    OpdsCredentials? credentials,
    OpdsCancellation? cancellation,
    void Function(int received, int? total)? onProgress,
    int maxBytes = 8 * 1024 * 1024,
  }) async {
    validateOpdsUri(catalog.uri);
    validateOpdsUri(uri);
    cancellation?.check();
    final relayUri = validateOpdsUri(_apiConfig().endpoint('/opds/relay'));
    await _acquire(cancellation);
    http.Client? client;

    try {
      cancellation?.check();
      client = _clientFactory();
      cancellation?.addListener(client.close);
      late http.StreamedResponse response;

      final body = jsonEncode({
        'url': uri.toString(),
        'catalog_url': catalog.uri.toString(),
        'max_bytes': maxBytes,
        if (credentials != null) 'credentials': {'username': credentials.username, 'password': credentials.password},
      });

      for (var attempt = 0; ; attempt++) {
        cancellation?.check();

        final request = http.Request('POST', relayUri)
          ..headers['content-type'] = 'application/json'
          ..body = body;

        response = await client.send(request).timeout(const Duration(seconds: 35));

        if (response.statusCode == 200) {
          break;
        }

        final error = await _relayError(response);

        if (error is! _OpdsRelayBusy || attempt >= 2) {
          throw error;
        }

        await Future<void>.delayed(Duration(milliseconds: 500 * (attempt + 1)));
      }

      final upstreamUrl = response.headers['x-opds-url'];

      if (upstreamUrl == null) {
        throw const OpdsException(
          'The Papyrus server returned an invalid catalog response. Check its relay configuration.',
        );
      }

      final finalUri = validateOpdsUri(Uri.parse(upstreamUrl));
      final total = response.contentLength;

      if (total != null && total > maxBytes) {
        throw const OpdsException('This resource is too large to load.');
      }

      final bytes = BytesBuilder(copy: false);
      onProgress?.call(0, total);

      await for (final chunk in response.stream.timeout(const Duration(seconds: 35))) {
        cancellation?.check();

        if (bytes.length + chunk.length > maxBytes) {
          throw const OpdsException('This resource is too large to load.');
        }

        bytes.add(chunk);
        onProgress?.call(bytes.length, total);
      }

      cancellation?.check();

      if (total != null && bytes.length != total) {
        throw const OpdsConnectionException();
      }

      return OpdsResponse(uri: finalUri, bytes: bytes.takeBytes(), headers: response.headers);
    } on OpdsException {
      rethrow;
    } catch (_) {
      cancellation?.check();
      throw const OpdsConnectionException();
    } finally {
      if (client != null) {
        cancellation?.removeListener(client.close);
        client.close();
      }

      _release();
    }
  }

  Future<OpdsException> _relayError(http.StreamedResponse response) async {
    final bytes = BytesBuilder(copy: false);

    await for (final chunk in response.stream.timeout(const Duration(seconds: 35))) {
      if (bytes.length + chunk.length > 8192) {
        break;
      }

      bytes.add(chunk);
    }

    final error = _errorBody(bytes.takeBytes());

    if (response.statusCode == 429) {
      return OpdsRateLimitException.fromResponse(response.headers['retry-after'], error?['details']);
    }

    if (error?['code'] == 'OPDS_RELAY_ERROR' && error?['message'] is String) {
      final message = error!['message'] as String;
      final details = error['details'];

      if (response.statusCode == 503 && details is Map && details['retryable'] == true) {
        return _OpdsRelayBusy(message);
      }

      return response.statusCode == 401 || response.statusCode == 403
          ? OpdsAuthorizationException(message)
          : OpdsException(message);
    }

    final message = switch (response.statusCode) {
      401 => 'Check the catalog credentials and the Papyrus server relay configuration.',
      403 => 'The catalog or Papyrus server denied access. Check the catalog settings.',
      404 => 'The catalog resource or server relay was not found. Check the URL and update your Papyrus server.',
      413 => 'This resource is too large to load.',
      _ => 'The catalog relay returned HTTP ${response.statusCode}. Please retry later.',
    };

    return response.statusCode == 401 || response.statusCode == 403
        ? OpdsAuthorizationException(message)
        : OpdsException(message);
  }

  Map<String, dynamic>? _errorBody(Uint8List bytes) {
    try {
      final body = jsonDecode(utf8.decode(bytes));
      final error = body is Map ? body['error'] : null;
      return error is Map<String, dynamic> ? error : null;
    } on FormatException {
      // Gateways can return HTML instead of the API error envelope.
      return null;
    }
  }
}
