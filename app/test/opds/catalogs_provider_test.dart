import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/opds/opds_catalog_store.dart';
import 'package:papyrus/opds/opds_catalogs.dart';
import 'package:papyrus/opds/opds_http_client.dart';
import 'package:papyrus/opds/opds_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'catalog_store_test.dart' show MemorySecrets;

class DelayedSecrets extends MemorySecrets {
  Completer<String?>? nextRead;

  @override
  Future<String?> read(String key) {
    final pending = nextRead;
    nextRead = null;
    return pending?.future ?? super.read(key);
  }
}

void main() {
  final defaultCount = BuiltInCatalog.defaults.length;

  test('catalogs sort by title across saved and built-in sources without duplicating Emend', () async {
    SharedPreferences.setMockInitialValues({});
    final store = OpdsCatalogStore(await SharedPreferences.getInstance(), secrets: MemorySecrets());
    final saved = OpdsCatalog(
      id: 'builtin-textos',
      name: 'My Spanish books',
      uri: Uri.parse('https://www.textos.info/catalogo.atom'),
    );
    await store.save('existing', saved);
    await store.save(
      'existing',
      OpdsCatalog(id: 'mine', name: 'my classics', uri: Uri.parse('https://emend.press/opds.xml')),
    );

    const first = [
      'Australian Books',
      'Common Weal Press',
      'Ebooks libres et gratuits',
      'English Wikisource',
      'Margin Free Classics',
    ];

    const last = ['Project Gutenberg', 'The Anarchist Library', 'Unglue.it'];
    expect(store.available('new').map((item) => item.name), [...first, 'Modern Classics', ...last]);
    expect(store.available('existing').map((item) => item.name), [...first, 'my classics', saved.name, ...last]);
  });

  test('preloaded catalogs can be edited and removed independently per profile', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final secrets = DelayedSecrets();
    OpdsCatalogs open() {
      final catalogs = OpdsCatalogs(OpdsCatalogStore(prefs, secrets: secrets));
      addTearDown(catalogs.dispose);
      return catalogs;
    }

    final catalogs = open();
    expect(catalogs.catalogs, isEmpty);
    catalogs.setScope('first');
    final source = catalogs.catalogs.first;
    secrets.nextRead = Completer<String?>();
    expect(await catalogs.credentials(source.id), isNull);
    expect(secrets.nextRead, isNotNull);
    secrets.nextRead = null;

    final edited = OpdsCatalog(id: source.id, name: 'Zebra', uri: Uri.parse('https://my.test/feed'));
    await catalogs.save(
      edited,
      credentials: const OpdsCredentials(username: 'user', password: 'secret'),
    );
    await prefs.reload();
    final restored = open()..setScope('first');
    expect(restored.catalogs, hasLength(defaultCount));
    expect(restored.catalogs.last.name, edited.name);
    expect(restored.catalogs.last.uri, edited.uri);
    expect((await restored.credentials(source.id))?.username, 'user');

    await restored.remove(source.id);
    expect(secrets.values, isEmpty);
    await prefs.reload();
    final reopened = open()..setScope('first');
    expect(reopened.find(source.id), isNull);
    expect(reopened.catalogs, hasLength(defaultCount - 1));
    reopened.setScope('second');
    expect(reopened.catalogs, hasLength(defaultCount));
    expect(reopened.find(source.id)!.uri, source.uri);
    expect(await reopened.credentials(source.id), isNull);
    reopened.setScope('first');
    expect(reopened.find(source.id), isNull);
  });

  test('an existing equivalent takes precedence and stays gone after removal', () async {
    SharedPreferences.setMockInitialValues({});
    final store = OpdsCatalogStore(await SharedPreferences.getInstance(), secrets: MemorySecrets());
    await store.save(
      'first',
      OpdsCatalog(id: 'saved', name: 'Custom', uri: Uri.parse('https://gutenberg.org/ebooks.opds')),
    );
    final catalogs = OpdsCatalogs(store)..setScope('first');
    addTearDown(catalogs.dispose);
    expect(catalogs.catalogs, hasLength(defaultCount));
    expect(catalogs.find('saved')!.name, 'Custom');
    expect(catalogs.find('builtin-gutenberg'), isNull);
    await catalogs.remove('saved');
    catalogs.reload();
    expect(catalogs.catalogs, hasLength(defaultCount - 1));
    expect(catalogs.find('builtin-gutenberg'), isNull);
  });

  test('credential lookups are invalidated by edits and scope changes', () async {
    SharedPreferences.setMockInitialValues({});
    final secrets = DelayedSecrets();

    final catalogs = OpdsCatalogs(OpdsCatalogStore(await SharedPreferences.getInstance(), secrets: secrets))
      ..setScope('guest');

    await catalogs.save(
      OpdsCatalog(id: 'c', name: 'One', uri: Uri.parse('https://one.test')),
      credentials: const OpdsCredentials(username: 'one', password: 'secret'),
    );

    final oldSecret = secrets.values.values.single;
    final pending = secrets.nextRead = Completer<String?>();
    final lookup = catalogs.credentials('c');
    final expectation = expectLater(lookup, throwsA(isA<OpdsCancelled>()));

    await catalogs.save(
      OpdsCatalog(id: 'c', name: 'Two', uri: Uri.parse('https://two.test')),
      credentials: const OpdsCredentials(username: 'two', password: 'secret'),
    );

    pending.complete(oldSecret);
    await expectation;
    final pendingScope = secrets.nextRead = Completer<String?>();
    final scopeLookup = catalogs.credentials('c');
    final scopeExpectation = expectLater(scopeLookup, throwsA(isA<OpdsCancelled>()));
    catalogs.setScope('another-account');
    pendingScope.complete(null);
    await scopeExpectation;
    catalogs.dispose();
  });
}
