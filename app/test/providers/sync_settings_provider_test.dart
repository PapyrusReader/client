import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/widgets/profile/sync_server_recovery.dart';
import 'package:papyrus/auth/papyrus_api_config.dart';
import 'package:papyrus/providers/sync_settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  PapyrusApiConfig officialConfig() {
    return PapyrusApiConfig(
      serverBaseUri: Uri.parse('https://api.papyrus.test'),
      powerSyncServiceUri: Uri.parse('https://data-sync.papyrus.test'),
    );
  }

  SyncSettingsProvider providerWithFetcher(
    SharedPreferences prefs, {
    Map<String, DataSyncDiscoverySettings>? discovered,
  }) {
    return SyncSettingsProvider(
      prefs,
      officialConfig: officialConfig(),
      discoveryFetcher: (serverUrl) async {
        final settings = discovered?[serverUrl.toString()];

        if (settings == null) {
          throw SyncSettingsException('Server settings could not be loaded');
        }

        return settings;
      },
    );
  }

  test('requires secure custom server and discovery URLs', () async {
    final prefs = await SharedPreferences.getInstance();
    final requests = <Uri>[];

    final provider = SyncSettingsProvider(
      prefs,
      officialConfig: officialConfig(),
      discoveryFetcher: (url) async {
        requests.add(url);
        return DataSyncDiscoverySettings(
          dataSyncUri: Uri.parse(url.host == 'bad.test' ? 'http://sync.test' : 'https://sync.test'),
          fileStorageQuotaBytes: null,
        );
      },
    );

    final saved = await provider.addCustomServer('reader.test');
    expect(saved.url, 'https://reader.test');
    await expectLater(provider.addCustomServer('http://other.test'), throwsA(isA<SyncSettingsException>()));
    await expectLater(provider.addCustomServer('https://user@other.test'), throwsA(isA<SyncSettingsException>()));
    expect(requests, [Uri.parse(saved.url)]);
    await expectLater(provider.updateCustomServer(saved.id, 'bad.test'), throwsA(isA<SyncSettingsException>()));
    expect(provider.activeCustomServer?.url, saved.url);
    await prefs.setString(
      'sync_custom_servers',
      prefs.getString('sync_custom_servers')!.replaceAll('https://sync', 'http://sync'),
    );
    expect(provider.activeCustomServer?.canConnect, isFalse);
    expect(() => provider.activeApiConfig, throwsA(isA<SyncSettingsException>()));
  });

  testWidgets('a failed HTTPS discovery still allows local access', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sync_active_server_id': 'reader',
      'sync_custom_servers': jsonEncode([
        {'id': 'reader', 'url': 'http://reader.test', 'label': 'Reader', 'data_sync_url': 'http://sync.test'},
      ]),
    });
    final prefs = await SharedPreferences.getInstance();
    final settings = providerWithFetcher(prefs);
    addTearDown(settings.dispose);
    var continued = false;
    await tester.pumpWidget(
      SyncServerRecovery(
        settings: settings,
        server: settings.activeCustomServer!,
        eink: true,
        onContinueOffline: () => continued = true,
      ),
    );

    await tester.tap(find.text('Reconnect with HTTPS'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not connect securely'), findsOneWidget);
    await tester.tap(find.text('Continue offline'));
    expect(continued, isTrue);
    expect(settings.activeServerId, 'reader');
    expect(settings.activeCustomServer?.canConnect, isFalse);
  });

  testWidgets('an HTTPS upgrade keeps the local library but requires a fresh sign-in', (tester) async {
    const original = 'custom-d867d200d27af628';
    SharedPreferences.setMockInitialValues({
      'sync_active_server_id': original,
      'sync_custom_servers': jsonEncode([
        {'id': original, 'url': 'http://reader.test', 'label': 'Reader', 'data_sync_url': 'http://sync.test'},
      ]),
    });

    final prefs = await SharedPreferences.getInstance();
    final discovery = DataSyncDiscoverySettings(
      dataSyncUri: Uri.parse('https://sync.test'),
      fileStorageQuotaBytes: null,
    );

    final provider = providerWithFetcher(
      prefs,
      discovered: {'https://reader.test': discovery, 'https://other.test': discovery},
    );

    expect(provider.activeProfileKey, original);
    expect(() => provider.activeApiConfig, throwsA(isA<SyncSettingsException>()));
    await expectLater(provider.updateCustomServer(original, 'other.test'), throwsA(isA<SyncSettingsException>()));
    await tester.pumpWidget(
      SyncServerRecovery(
        settings: provider,
        server: provider.activeCustomServer!,
        eink: false,
        onContinueOffline: () => fail('Unexpected offline selection'),
      ),
    );

    await tester.tap(find.text('Reconnect with HTTPS'));
    await tester.pumpAndSettle();
    final restored = providerWithFetcher(prefs);
    expect(restored.activeProfileKey, original);
    expect(restored.activeApiConfig.serverBaseUri, Uri.parse('https://reader.test'));
    expect(restored.activeCustomServer?.canConnect, isTrue);
    expect(SyncSettingsProvider.credentialNamespace(restored.activeApiConfig, original), isNot(original));
  });

  test('defaults to the official data sync profile with 1 GB file storage', () async {
    final prefs = await SharedPreferences.getInstance();
    final provider = SyncSettingsProvider(prefs, officialConfig: officialConfig());
    expect(provider.activeServerId, SyncSettingsProvider.officialServerId);
    expect(provider.activeServerLabel, 'Official server');
    expect(provider.activeProfileKey, 'official');
    expect(provider.activeApiConfig.serverBaseUri, Uri.parse('https://api.papyrus.test'));
    expect(provider.activeApiConfig.powerSyncServiceUri, Uri.parse('https://data-sync.papyrus.test'));
    expect(provider.fileStorageLabel(usedBytes: 0), '0 MB used, 1 GB available of 1 GB');
    expect(provider.customServers, isEmpty);
  });

  test('adds multiple custom servers from one public URL and switches the active server', () async {
    final prefs = await SharedPreferences.getInstance();

    final provider = providerWithFetcher(
      prefs,
      discovered: {
        'http://localhost:8080': DataSyncDiscoverySettings(
          dataSyncUri: Uri.parse('http://localhost:8081'),
          fileStorageQuotaBytes: 1_073_741_824,
        ),
        'https://reader.example': DataSyncDiscoverySettings(
          dataSyncUri: Uri.parse('https://sync.reader.example'),
          fileStorageQuotaBytes: 2_147_483_648,
        ),
      },
    );

    final local = await provider.addCustomServer('http://localhost:8080');
    final remote = await provider.addCustomServer('https://reader.example');
    provider.selectServer(local.id);
    final restored = SyncSettingsProvider(prefs, officialConfig: officialConfig());
    expect(restored.customServers.map((server) => server.url), ['http://localhost:8080', 'https://reader.example']);
    expect(restored.activeServerId, local.id);
    expect(restored.activeServerLabel, 'localhost:8080');
    expect(restored.activeApiConfig.serverBaseUri, Uri.parse('http://localhost:8080'));
    expect(restored.activeApiConfig.powerSyncServiceUri, Uri.parse('http://localhost:8081'));
    expect(restored.activeProfileKey, startsWith('custom-'));
    expect(remote.id, isNot(local.id));
  });

  test('rejects duplicate custom server URLs after normalization', () async {
    final prefs = await SharedPreferences.getInstance();

    final provider = providerWithFetcher(
      prefs,
      discovered: {
        'http://localhost:8080': DataSyncDiscoverySettings(
          dataSyncUri: Uri.parse('http://localhost:8081'),
          fileStorageQuotaBytes: null,
        ),
      },
    );

    await provider.addCustomServer('http://localhost:8080');

    await expectLater(
      provider.addCustomServer('http://localhost:8080/'),
      throwsA(isA<SyncSettingsException>().having((error) => error.message, 'message', contains('already exists'))),
    );
  });

  test('removing the active custom server switches back to official', () async {
    final prefs = await SharedPreferences.getInstance();

    final provider = providerWithFetcher(
      prefs,
      discovered: {
        'http://localhost:8080': DataSyncDiscoverySettings(
          dataSyncUri: Uri.parse('http://localhost:8081'),
          fileStorageQuotaBytes: null,
        ),
      },
    );

    final custom = await provider.addCustomServer('http://localhost:8080');
    provider.removeCustomServer(custom.id);
    expect(provider.activeServerId, SyncSettingsProvider.officialServerId);
    expect(provider.customServers, isEmpty);
  });
}
