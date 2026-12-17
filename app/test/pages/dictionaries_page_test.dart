import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/pages/dictionaries_page.dart';
import 'package:papyrus/pages/profile_page.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:papyrus/reader/dictionary/reader_dictionary.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/widgets/settings/settings_section.dart';

class _Dictionary extends ReaderDictionary {
  _Dictionary({this.language = 'English'});

  @override
  final String language;

  Completer<bool>? check;
  Completer<void>? transfer;
  bool downloaded = false;
  bool fail = true;

  @override
  Future<bool> installed() async => check == null ? downloaded : await check!.future;

  @override
  Future<void> install() async {
    if (fail) throw const FormatException();

    if (transfer case final pending?) {
      progress.value = 0;
      await pending.future;
      progress.value = null;
    }

    downloaded = true;
  }

  @override
  Future<void> remove() async => downloaded = false;
}

void main() {
  for (final desktop in [false, true]) {
    testWidgets('dictionary list matches Appearance and stays put through a slow check (desktop: $desktop)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = desktop ? const Size(1200, 800) : const Size(390, 844);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = PreferencesProvider(await SharedPreferences.getInstance());
      addTearDown(prefs.dispose);
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: prefs,
          child: MaterialApp(
            theme: AppTheme.light,
            home: const ProfilePage(section: ProfileSection.appearance),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final title = tester.getTopLeft(find.text('Appearance').last);
      final first = tester.getTopLeft(desktop ? find.byType(SettingsCard).first : find.text('Theme'));

      for (final installed in [true, false]) {
        final dictionary = _Dictionary()..check = Completer<bool>();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: DictionariesPage(key: ValueKey(installed), dictionaries: [dictionary]),
          ),
        );
        expect(tester.getTopLeft(find.text('Dictionaries')), title);
        expect(tester.getTopLeft(desktop ? find.byType(SettingsCard).first : find.text('English')), first);
        final row = tester.getRect(find.byType(SettingsRow));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.getRect(find.byType(SettingsRow)), row);
        dictionary.check!.complete(installed);
        await tester.pumpAndSettle();
        expect(tester.getRect(find.byType(SettingsRow)), row);
        expect(
          installed ? find.byIcon(Icons.more_vert) : find.bySemanticsLabel('Download English dictionary'),
          findsOneWidget,
        );
      }
    });
  }

  testWidgets('a second dictionary stays available alongside the installed one at large text sizes', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    final first = _Dictionary()..downloaded = true;
    final second = _Dictionary(language: 'Test language')..fail = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.eink,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: DictionariesPage(dictionaries: [second, first]),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.more_vert), findsOneWidget);
    expect(find.byType(SettingsCard), findsNothing);
    await tester.scrollUntilVisible(find.bySemanticsLabel('Download Test language dictionary').hitTestable(), 160);
    expect(find.text('Test language'), findsOneWidget);
    second.transfer = Completer<void>();
    await tester.tap(find.bySemanticsLabel('Download Test language dictionary'));
    await tester.pump();
    second.progress.value = 0.65;
    await tester.pump();
    expect(find.text('65%'), findsOneWidget);
    expect(tester.widget<CircularProgressIndicator>(find.byType(CircularProgressIndicator)).value, 0.65);
    second.transfer!.complete();
    await tester.pumpAndSettle();
    expect(second.downloaded, isTrue);
    expect(find.byIcon(Icons.more_vert), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('download progress replaces the action without resizing the card, even after reopening', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    final dictionary = _Dictionary()
      ..fail = false
      ..transfer = Completer<void>();

    Widget page() => MaterialApp(
      theme: AppTheme.light,
      home: DictionariesPage(key: UniqueKey(), dictionaries: [dictionary]),
    );

    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    final bounds = tester.getRect(find.byType(SettingsCard));
    final center = tester.getCenter(find.byIcon(Icons.download_outlined));
    final ring = find.byType(CircularProgressIndicator);

    void expectProgress(double? value) {
      expect(tester.getRect(find.byType(SettingsCard)), bounds);
      expect(tester.getCenter(ring), center);
      expect(tester.widget<CircularProgressIndicator>(ring).value, value);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    }

    await tester.tap(find.byIcon(Icons.download_outlined));
    await tester.pump();
    expectProgress(null);
    expect(find.text('0%'), findsOneWidget);
    dictionary.progress.value = 0.4;
    await tester.pump();
    expect(find.text('40%'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.widget<CircularProgressIndicator>(ring).value, inExclusiveRange(0, 0.4));
    await tester.pump(const Duration(milliseconds: 50));
    expectProgress(0.4);

    dictionary.check = Completer<bool>();
    await tester.pumpWidget(page());
    expectProgress(0.4);
    dictionary.progress.value = 1;
    await tester.pump();
    expectProgress(null);
    expect(find.text('100%'), findsOneWidget);
    dictionary.transfer!.complete();
    dictionary.check!.complete(true);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(SettingsCard)), bounds);
    expect(tester.getCenter(find.byIcon(Icons.more_vert)), center);
    expect(ring, findsNothing);
  });

  testWidgets('View license works without opening a dictionary or disabling its menu', (tester) async {
    final dictionary = _Dictionary()..downloaded = true;
    await tester.pumpWidget(
      MaterialApp(home: DictionariesPage(dictionaries: [dictionary])),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View license'));
    await tester.pumpAndSettle();
    expect(find.text('WordNet 3.0 license'), findsOneWidget);
    expect(find.textContaining('Princeton University'), findsOneWidget);
    expect(tester.widget<PopupMenuButton<String>>(find.byType(PopupMenuButton<String>)).enabled, isTrue);

    for (final code in ['fr', 'pl']) {
      final license = ReaderDictionary.forLanguage(code)!.license;
      expect(license, contains('https://$code.wiktionary.org/'));
      expect(license, contains('https://creativecommons.org/licenses/by-sa/4.0/'));
    }
  });

  testWidgets('dictionary downloads can be retried and removal requires confirmation', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    final dictionary = _Dictionary();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: DictionariesPage(dictionaries: [dictionary]),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Reading'), findsOneWidget);
    expect(find.widgetWithText(SettingsCard, 'Downloads'), findsOneWidget);
    expect(find.widgetWithText(SettingsRow, 'English'), findsOneWidget);
    expect(find.text('WordNet 3.0 (10.8 MB)'), findsOneWidget);
    expect(dictionary.downloaded, isFalse);
    final bounds = tester.getRect(find.byType(SettingsCard));
    await tester.tap(find.bySemanticsLabel('Download English dictionary'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Download failed'), findsOneWidget);
    expect(tester.getRect(find.byType(SettingsCard)), bounds);
    dictionary.fail = false;
    await tester.tap(find.bySemanticsLabel('Retry English dictionary'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Download failed'), findsNothing);
    expect(find.byIcon(Icons.offline_pin_outlined), findsNothing);
    expect(find.byTooltip('Manage English dictionary'), findsNothing);
    expect(find.bySemanticsLabel('English dictionary options'), findsOneWidget);

    for (final choice in ['Cancel', 'Remove']) {
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      expect(find.text('View license'), findsOneWidget);
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(dictionary.downloaded, isTrue);
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
      expect(dictionary.downloaded, choice == 'Cancel');
    }
    expect(find.bySemanticsLabel('Download English dictionary'), findsOneWidget);
  });
}
