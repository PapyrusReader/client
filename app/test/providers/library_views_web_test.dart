@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/library_view_store.dart';
import 'package:papyrus/providers/library_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('browser serializes simultaneous creates with the same name', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    LibraryProvider openLibrary() {
      final library = LibraryProvider(viewStore: LibraryViewStore(prefs))..setViewScope('guest');
      addTearDown(library.dispose);
      return library;
    }

    final first = openLibrary()..setFormatFilters({'pdf'});
    final second = openLibrary()..setFormatFilters({'epub'});

    Future<bool> create(LibraryProvider library, String name) async {
      try {
        await library.saveView(name);
        return true;
      } on StateError {
        return false;
      }
    }

    final results = await Future.wait([create(first, 'Reading'), create(second, 'reading')]);
    expect(results, unorderedEquals([true, false]));
    final restored = openLibrary();
    expect(restored.savedViewNames, hasLength(1));
    expect(restored.selectedFormats, results.first ? {'pdf'} : {'epub'});
  });
}
