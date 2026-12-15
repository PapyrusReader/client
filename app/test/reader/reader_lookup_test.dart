import 'dart:async';
import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:papyrus/reader/dictionary/offline_dictionary.dart';
import 'package:papyrus/reader/dictionary/reader_dictionary.dart';
import 'package:papyrus/reader/dictionary/wiktionary.dart';
import 'package:papyrus/reader/dictionary/wordnet.dart';
import 'package:papyrus/reader/reader_lookup.dart';

class _Dictionary extends ReaderDictionary {
  _Dictionary(this.language, this.source);

  @override
  final String language;

  @override
  final String source;

  final transfer = Completer<void>();
  Completer<List<Meaning>>? pendingLookup;
  int downloads = 0;
  bool downloaded = false;

  @override
  Future<bool> installed() async => downloaded;

  @override
  Future<void> install() async {
    downloads++;
    progress.value = 0.4;
    await transfer.future;
    downloaded = true;
    progress.value = null;
  }

  @override
  Future<List<Meaning>> lookup(String word) async {
    if (pendingLookup case final pending?) {
      return pending.future;
    }

    return [(part: 'verb', definition: '$source result for $word', example: null)];
  }
}

void main() {
  testWidgets('Define downloads only the chosen dictionary and uses it for the original word', (tester) async {
    final first = _Dictionary('English', 'First')..downloaded = true;
    final second = _Dictionary('French', 'Second');
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Book'))));
    final dictionaries = [first, second];
    defineSelection(
      tester.element(find.text('Book')),
      'apporter',
      dictionaries: dictionaries,
      initialDictionary: ReaderDictionary.forLanguage('fr-CA', dictionaries: dictionaries),
    );
    await tester.pumpAndSettle();
    expect(find.text('English'), findsOneWidget);
    expect(find.text('French'), findsNWidgets(2));
    expect(DefaultTabController.of(tester.element(find.byType(TabBar))).index, 1);
    final message = find.text('No French dictionary is installed.');
    final prompt = tester.getTopLeft(message);
    expect(tester.getTopLeft(find.text('Second (10.8 MB)')).dx, prompt.dx);
    expect(tester.getTopLeft(find.text('apporter')).dx, prompt.dx);
    expect(find.byTooltip('Download French dictionary'), findsNothing);
    await tester.tap(find.text('Second (10.8 MB)'));
    await tester.pump();
    expect(second.downloads, 0);
    await tester.tap(find.bySemanticsLabel('Download French dictionary'));
    await tester.pump();
    expect(first.downloads, 0);
    expect(second.downloads, 1);
    expect(find.text('Keep reading'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
    expect(tester.getTopLeft(message), prompt);
    second.transfer.complete();
    await tester.pumpAndSettle();
    expect(find.text('Second result for apporter'), findsOneWidget);
    expect(message, findsNothing);
    expect(find.byType(Tab), findsNWidgets(2));
    expect(find.text('French'), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
    expect(find.textContaining('definitions from'), findsNothing);
  });

  test('book language matching handles standard aliases and regional tags', () {
    expect(ReaderDictionary.forLanguage('en_US')?.language, 'English');
    expect(ReaderDictionary.forLanguage('FRA')?.language, 'French');
    expect(ReaderDictionary.forLanguage(' Français ')?.language, 'French');
    expect(ReaderDictionary.forLanguage('pl-PL')?.language, 'Polish');
    expect(ReaderDictionary.forLanguage('pol')?.language, 'Polish');
    expect(ReaderDictionary.forLanguage('de'), isNull);
    expect(ReaderDictionary.forLanguage(null), isNull);
  });

  testWidgets('unknown language uses an installed tab and a background download never steals selection', (
    tester,
  ) async {
    final english = _Dictionary('English', 'First');
    final polish = _Dictionary('Polish', 'Second')..downloaded = true;
    ReaderDictionary? selected;
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Book'))));
    defineSelection(
      tester.element(find.text('Book')),
      'dom',
      dictionaries: [english, polish],
      onSelected: (entry) => selected = entry,
    );
    await tester.pumpAndSettle();
    expect(selected, polish);
    expect(find.text('Second result for dom'), findsOneWidget);

    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(english.downloads, 0);
    await tester.tap(find.bySemanticsLabel('Download English dictionary'));
    await tester.pump();
    expect(english.downloads, 1);
    await tester.tap(find.text('Polish'));
    await tester.pumpAndSettle();
    english.transfer.complete();
    await tester.pumpAndSettle();
    expect(selected, polish);
    expect(find.text('Second result for dom'), findsOneWidget);

    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(selected, english);
    expect(find.text('First result for dom'), findsOneWidget);
    expect(english.downloads, 1);
  });

  testWidgets('Define can close during installation without canceling or reopening the sheet', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final dictionary = _Dictionary('English', 'First');
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Book'))));
    final context = tester.element(find.text('Book'));
    defineSelection(context, 'brought', dictionaries: [dictionary]);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.download_outlined));
    await tester.pump();
    dictionary.progress.value = 1;
    await tester.pump();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('brought'), findsNothing);
    expect(dictionary.downloaded, isFalse);
    dictionary.transfer.complete();
    await tester.pumpAndSettle();
    expect(dictionary.downloaded, isTrue);
    expect(find.text('brought'), findsNothing);
    defineSelection(context, 'brought', dictionaries: [dictionary]);
    await tester.pumpAndSettle();
    expect(find.text('First result for brought'), findsOneWidget);
    expect(dictionary.downloads, 1);
  });

  testWidgets('Define lets the reader pick between installed dictionaries without downloading', (tester) async {
    final first = _Dictionary('English', 'First')..downloaded = true;
    final second = _Dictionary('English', 'Second')..downloaded = true;
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Book'))));
    defineSelection(tester.element(find.text('Book')), 'brought', dictionaries: [first, second]);
    await tester.pumpAndSettle();
    expect(find.text('First result for brought'), findsOneWidget);
    expect(find.byType(Tab), findsNWidgets(2));
    await tester.tap(find.text('Second'));
    await tester.pumpAndSettle();
    expect(find.text('Second result for brought'), findsOneWidget);
    expect(first.downloads + second.downloads, 0);
  });

  testWidgets('all tabs appear and a late lookup cannot overwrite the selected language', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 700);
    addTearDown(tester.view.reset);
    final english = _Dictionary('English', 'First')..downloaded = true;
    final french = _Dictionary('French', 'Second')
      ..downloaded = true
      ..pendingLookup = Completer<List<Meaning>>();
    final polish = _Dictionary('Polish', 'Third');
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Book'))));
    defineSelection(tester.element(find.text('Book')), 'livre', dictionaries: [english, french, polish]);
    await tester.pumpAndSettle();
    int activeTab() => DefaultTabController.of(tester.element(find.byType(TabBar))).index;

    expect(find.text('Polish'), findsOneWidget);
    expect(activeTab(), 0);
    await tester.tap(find.text('French'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(activeTab(), 1);
    expect(find.text('Loading dictionary...'), findsOneWidget);
    expect(find.text('First result for livre'), findsNothing);
    await tester.tap(find.text('English'));
    french.pendingLookup!.complete(const []);
    await tester.pumpAndSettle();
    expect(activeTab(), 0);
    expect(find.text('Loading dictionary...'), findsNothing);
    expect(find.text('First result for livre'), findsOneWidget);
    await tester.tap(find.text('French'));
    await tester.pumpAndSettle();
    expect(activeTab(), 1);
    expect(find.text('No French definition found for this word.'), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
    expect(polish.downloads, 0);
  });

  test('offline MDX lookup follows accented inflections and ignores partial words', () async {
    // Miniature version of the two pinned WTY archives, with a single
    // compressed key block and two independently compressed records.
    List<int> number(int value) => (ByteData(8)..setUint32(4, value)).buffer.asUint8List();
    List<int> block(List<int> data) => [2, ...List.filled(7, 0), ...ZLibEncoder().encodeBytes(data)];
    final definition = utf8.encode('<ol data-sc-content="glosses"><li>Publikacja</li></ol>\x00');
    final redirect = utf8.encode('@@@LINK=książka\x00');
    final keys = block([
      ...number(0),
      ...utf8.encode('książka\x00'),
      ...number(definition.length),
      ...utf8.encode('książkę\x00'),
    ]);
    final first = block(definition);
    final second = block(redirect);

    final mdx = Uint8List.fromList([
      ...number(0),
      ...number(1),
      ...number(2),
      ...number(0),
      ...number(0),
      ...number(keys.length),
      0,
      0,
      0,
      0,
      ...keys,
      ...number(2),
      ...number(2),
      ...number(32),
      ...number(first.length + second.length),
      ...number(first.length),
      ...number(definition.length),
      ...number(second.length),
      ...number(redirect.length),
      ...first,
      ...second,
    ]);
    final archive = Archive()..addFile(ArchiveFile('wty-pl-pl.mdx', mdx.length, mdx));
    final dictionary = await Wiktionary.open(Uint8List.fromList(ZipEncoder().encode(archive)), 'pl');
    expect((await dictionary.lookup('KSIĄŻKĘ')).single.definition, 'Publikacja');
    expect(await dictionary.lookup('książ'), isEmpty);
  });

  test('Wiktionary extracts plain definitions and examples without tags or etymology', () {
    final results = parseWiktionaryEntry('''
      <span data-category="partOfSpeech" data-details="noun">n</span>
      <details>Étymologie</details>
      <ol data-sc-content="glosses"><li><div><span data-sc-content="tags">med</span>żółć
      <details><summary>1 przykład</summary>
      <div data-sc-content="example-sentence-a">To <span>żółć</span>.</div></details></div></li>
      <li><div>École &amp; livre</div><ul><li>Lecture.</li></ul></li></ol>''');
    expect(results, [
      (part: 'noun', definition: 'żółć', example: 'To żółć.'),
      (part: 'noun', definition: 'École & livre', example: null),
      (part: 'noun', definition: 'Lecture.', example: null),
    ]);
  });

  testWidgets('a slow first lookup leaves the sheet dismissible and cannot reopen it', (tester) async {
    final pending = Completer<List<Meaning>>();
    final dictionary = _Dictionary('English', 'First')
      ..downloaded = true
      ..pendingLookup = pending;
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Book'))));
    defineSelection(tester.element(find.text('Book')), 'brought', dictionaries: [dictionary]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('brought'), findsNothing);
    pending.complete(const []);
    await tester.pumpAndSettle();
    expect(find.textContaining('definition found'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('offline lookup follows sense offsets and inflections without matching prefixes', () {
    final archive = Archive();

    void add(String file, String text) {
      final bytes = ascii.encode(text);
      archive.addFile(ArchiveFile('wordnet/$file', bytes.length, bytes));
    }

    for (final part in ['noun', 'adj', 'adv', 'verb']) {
      add('index.$part', part == 'noun' ? '  Header\nbook n 1 0 1 0 00000000\nmouse n 1 0 1 0 00000023\n' : '');
      add('data.$part', part == 'noun' ? '00000000 | Bound pages\n00000023 | A rodent; "A small mouse"\n' : '');
      add('$part.exc', part == 'noun' ? 'mice mouse\n' : '');
    }

    final dictionary = WordNet(Uint8List.fromList(ZipEncoder().encode(archive)));
    expect(dictionary.lookup('Books').single.definition, 'Bound pages');
    expect(dictionary.lookup('MICE').single.definition, 'A rodent');
    expect(dictionary.lookup('MICE').single.example, '"A small mouse"');
    expect(dictionary.lookup('boo'), isEmpty);
  });

  test('an invalid download cannot be installed and the request contains no selection', () async {
    final dictionary = ReaderDictionary();
    final requests = <Uri>[];
    await http.runWithClient(
      () async {
        await expectLater(dictionary.install(), throwsFormatException);
      },
      () => MockClient((request) async {
        requests.add(request.url);
        return http.Response('incomplete', 200);
      }),
    );
    expect(requests.single.path, endsWith('/wordnet.zip'));
    expect(requests.single.query, isEmpty);
    expect(dictionary.progress.value, isNull);
  });

  testWidgets('Translate delegates only the passage and handles a missing translator', (tester) async {
    const channel = MethodChannel('papyrus/translation');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Book'))));
    await translateSelection(tester.element(find.text('Book')), '  some words  ');
    await tester.pumpAndSettle();
    expect(calls.single.method, 'translate');
    expect(calls.single.arguments, 'some words');
    expect(find.textContaining('Install a compatible translation app'), findsOneWidget);
  });
}
