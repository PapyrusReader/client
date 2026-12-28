import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/powersync/papyrus_schema.dart';
import 'package:papyrus/powersync/library_row_mapper.dart';

void main() {
  test('PowerSync projections match every replicated account table', () {
    final config = File('../server/powersync/sync-config.yaml').readAsStringSync();
    final queries = RegExp(
      r'^\s*SELECT\s+(.+?)\s+FROM\s+(\w+)(?:\s+AS\s+(\w+))?',
      multiLine: true,
      dotAll: true,
    ).allMatches(config);
    final projections = <String, List<String>>{};

    for (final query in queries) {
      final name = query.group(3) ?? query.group(2)!;

      // Current streams select plain columns or explicitly aliased expressions.
      final fields = query.group(1)!.split(',').map((field) => field.trim().split(RegExp(r'\s+')).last);
      expect(projections, isNot(contains(name)), reason: 'Duplicate projection for $name');
      projections[name] = fields.toList();
    }

    projections.remove('powersync_demo_items');
    final replicated = papyrusAccountSchema.tables.where((table) => !table.localOnly && !table.insertOnly);
    expect(projections.keys, unorderedEquals(replicated.map((table) => table.name)));

    for (final table in replicated) {
      // The tags stream also carries a server timestamp that the local schema omits.
      final expected = ['id', ...table.columns.map((column) => column.name), if (table.name == 'tags') 'updated_at'];

      expect(
        projections[table.name],
        unorderedEquals(expected),
        reason: 'PowerSync projection for ${table.name}',
      );
    }
  });

  test('guest books table is local-only', () {
    expect(papyrusGuestSchema.tables.map((table) => table.name), containsAll(libraryTableNames));
    expect(papyrusGuestSchema.tables.every((table) => table.localOnly), isTrue);
  });

  test('authenticated books table participates in synchronization', () {
    final tables = papyrusAccountSchema.tables.where(
      (table) => libraryTableNames.contains(table.name) && table.name != 'tracking_staging',
    );

    expect(tables.length, libraryTableNames.length - 1);
    expect(papyrusAccountSchema.tables.singleWhere((table) => table.name == 'tracking_staging').localOnly, isTrue);
    expect(tables.every((table) => !table.localOnly), isTrue);
  });
}
