import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/providers/preferences_provider.dart';
import 'package:papyrus/widgets/profile/reading_settings_section.dart';
import 'package:papyrus/widgets/settings/settings_row.dart';
import 'package:papyrus/reader/reading_defaults.dart';
import 'package:papyrus_reader/papyrus_reader.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('ReadingSettingsSection', () {
    late PreferencesProvider prefsProvider;

    setUp(() async {
      SharedPreferences.setMockInitialValues({
        'default_font': 'Georgia',
        'line_spacing': 'normal',
        'reading_mode': 'paginated',
        'page_turn_animation': true,
      });

      final prefs = await SharedPreferences.getInstance();
      prefsProvider = PreferencesProvider(prefs);
    });

    Widget buildSection({bool isDesktop = false}) {
      return ChangeNotifierProvider<PreferencesProvider>.value(
        value: prefsProvider,
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: ReadingSettingsSection(isDesktop: isDesktop)),
          ),
        ),
      );
    }

    testWidgets('renders mobile reading options and allows toggling page animation', (tester) async {
      await tester.pumpWidget(buildSection(isDesktop: false));
      expect(find.text('Books'), findsOneWidget);
      expect(find.text('Typeface'), findsOneWidget);
      expect(find.text('Line height'), findsOneWidget);
      expect(find.text('Reading mode'), findsOneWidget);
      expect(find.text('Page turn animation'), findsOneWidget);
      expect(find.text('Other'), findsOneWidget);
      final dictionaries = find.widgetWithText(SettingsRow, 'Dictionaries');
      final reset = find.widgetWithText(SettingsRow, 'Reset statistics');
      expect(tester.getSize(dictionaries), tester.getSize(reset));
      expect(Theme.of(tester.element(dictionaries)).splashFactory, Theme.of(tester.element(reset)).splashFactory);
      final switchFinder = find.byType(Switch);
      expect(switchFinder, findsOneWidget);
      final animation = tester.getRect(find.byType(SwitchListTile));
      expect(animation.top, greaterThan(tester.getBottomLeft(find.text('Page appearance')).dy));
      expect(tester.getCenter(switchFinder).dy, closeTo(animation.center.dy, 1));
      await tester.ensureVisible(find.text('Page turn animation'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Page turn animation'));
      await tester.pumpAndSettle();
      expect(prefsProvider.readerPreferences(ReaderFormat.epub, const ColorScheme.light()).pageTurnAnimation, isFalse);
    });

    testWidgets('preview uses the actual typeface and updates during drag before saving', (tester) async {
      await tester.pumpWidget(buildSection());
      await tester.pumpAndSettle();
      ReaderPagePreview preview() => tester.widget<ReaderPagePreview>(find.byType(ReaderPagePreview));
      expect(preview().size.width, 390);
      expect(preview().preferences.fontFamily, 'Literata');
      final fonts = tester.widget<DropdownButtonFormField<String>>(find.byType(DropdownButtonFormField<String>));
      expect(fonts.initialValue, 'Literata');
      final menu = tester.widget<DropdownButton<String>>(find.byType(DropdownButton<String>));
      expect(menu.items!.map((item) => item.value), [ReaderPreferences.publisherFont, 'system', ...readingFonts]);
      await tester.tap(find.byTooltip('Desktop preview'));
      await tester.pumpAndSettle();
      expect(preview().size.width, 1280);
      final slider = tester.widget<Slider>(find.byType(Slider).at(1));
      expect((slider.max - slider.min) / slider.divisions!, 0.05);
      slider.onChangeStart!(1.5);
      slider.onChanged!(1.75);
      await tester.pumpAndSettle();
      expect(find.text('1.75'), findsOneWidget);
      expect(preview().preferences.lineHeight, 1.75);
      ReaderPreferences stored() => prefsProvider.readerPreferences(ReaderFormat.epub, const ColorScheme.light());
      expect(stored().lineHeight, 1.5);
      slider.onChangeEnd!(1.75);
      await tester.pumpAndSettle();
      expect(stored().lineHeight, 1.75);
      await tester.tap(find.byTooltip('Expand preview'));
      await tester.pump();
      final expanded = find.byType(InteractiveViewer);
      expect(ModalRoute.of(tester.element(expanded))!.animation!.isCompleted, isTrue);
      await tester.tap(find.byType(CloseButton));
      await tester.pump();
      expect(expanded, findsNothing);
      expect(preview().size.width, 1280);

      // Allow the newly visible preview to finish paginating after close.
      await tester.pumpAndSettle();
    });

    testWidgets('Default persists and the preview uses Literata without an EPUB', (tester) async {
      await tester.pumpWidget(buildSection());
      await tester.pumpAndSettle();
      final typeface = find.byType(DropdownButton<String>);
      await tester.ensureVisible(typeface);
      await tester.tap(typeface);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Default').last);
      await tester.pumpAndSettle();

      final preview = tester.widget<ReaderPagePreview>(find.byType(ReaderPagePreview));
      expect(preview.preferences.baseFontFamily, 'Literata');
      final storage = await SharedPreferences.getInstance();
      await storage.reload();
      final restored = PreferencesProvider(storage);
      addTearDown(restored.dispose);
      final preferences = restored.readerPreferences(ReaderFormat.epub, const ColorScheme.light());
      expect(preferences.usesPublisherFont, isTrue);
    });

    testWidgets('only controls supported by the selected format and mode are visible', (tester) async {
      prefsProvider.saveReaderPreferences(
        ReaderFormat.pdf,
        const ReaderPreferences(layoutMode: ReaderLayoutMode.paginated, followAppTheme: true),
      );
      await tester.pumpWidget(buildSection());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Documents'));
      await tester.pumpAndSettle();
      expect(find.text('PDF'), findsOneWidget);
      expect(find.text('Auto'), findsOneWidget);
      expect(find.byType(Slider), findsNothing);
      expect(find.text('Highlight links'), findsOneWidget);
      expect(find.text('Page appearance'), findsOneWidget);
      double animationY() => tester.getCenter(find.text('Page turn animation')).dy;
      expect(animationY(), greaterThan(tester.getCenter(find.text('Page appearance')).dy));
      expect(animationY(), lessThan(tester.getCenter(find.text('Highlight links')).dy));
      await tester.tap(find.text('Comics'));
      await tester.pumpAndSettle();
      expect(find.text('Highlight links'), findsNothing);
      expect(find.text('Page appearance'), findsNothing);
      expect(animationY(), greaterThan(tester.getCenter(find.text('Columns')).dy));
      await tester.tap(find.text('Books'));
      await tester.pumpAndSettle();
      final mode = find.byType(DropdownButtonFormField<ReaderLayoutMode>);
      await tester.ensureVisible(mode);
      await tester.pumpAndSettle();
      await tester.tap(mode);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continuous scroll').last);
      await tester.pumpAndSettle();
      expect(find.text('Columns'), findsNothing);
      expect(find.text('Page turn animation'), findsNothing);
      expect(tester.getBottomLeft(find.byTooltip('Expand preview')).dy, lessThan(0));
    });

    testWidgets('phone comic preview honors Double while Automatic stays single', (tester) async {
      await tester.pumpWidget(buildSection(isDesktop: true));
      await tester.tap(find.text('Comics'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Phone preview'));
      await tester.pumpAndSettle();

      final columns = find.byType(DropdownButtonFormField<ReaderColumnMode>);
      final second = find.byKey(const ValueKey(('preview-page', 1)));
      for (final mode in ['Double', 'Automatic']) {
        await tester.ensureVisible(columns);
        await tester.pumpAndSettle();
        await tester.tap(columns);
        await tester.pumpAndSettle();
        await tester.tap(find.text(mode).last);
        await tester.pumpAndSettle();
        if (mode == 'Double') {
          final left = tester.getRect(find.byKey(const ValueKey(('preview-page', 0))));
          final right = tester.getRect(second);
          expect(right.top, left.top);
          expect(right.left, greaterThan(left.right));
        } else {
          expect(second, findsNothing);
        }
      }
    });

    testWidgets('continuous desktop previews show the first sheet and the start of the next', (tester) async {
      await tester.pumpWidget(buildSection(isDesktop: true));
      await tester.pumpAndSettle();

      for (final (label, format) in [('Comics', ReaderFormat.cbz), ('Documents', ReaderFormat.pdf)]) {
        prefsProvider.saveReaderPreferences(format, const ReaderPreferences(layoutMode: ReaderLayoutMode.scroll));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();

        final preview = tester.getRect(
          find.ancestor(of: find.byType(ReaderPagePreview), matching: find.byType(FittedBox)),
        );
        final first = tester.getRect(find.byKey(const ValueKey(('preview-page', 0))));
        final second = tester.getRect(find.byKey(const ValueKey(('preview-page', 1))));
        expect(first.topLeft, preview.topLeft, reason: label);
        expect(first.right, closeTo(preview.right, 1), reason: label);
        expect(first.bottom, lessThan(preview.bottom), reason: label);
        expect(second.top, lessThan(preview.bottom), reason: label);
        expect(second.bottom, greaterThan(preview.bottom), reason: label);
      }
    });

    testWidgets('expanded single pages fit the available height without a wider canvas', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 980));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      prefsProvider.saveReaderPreferences(
        ReaderFormat.pdf,
        const ReaderPreferences(layoutMode: ReaderLayoutMode.paginated),
      );
      await tester.pumpWidget(buildSection(isDesktop: true));
      await tester.pumpAndSettle();
      for (final label in ['Documents', 'Comics']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Expand preview'));
        await tester.pumpAndSettle();
        final viewer = find.byType(InteractiveViewer);
        final page = tester.getRect(
          find.descendant(of: viewer, matching: find.byKey(const ValueKey(('preview-page', 0)))),
        );
        final canvas = tester.getRect(find.descendant(of: viewer, matching: find.byType(ReaderPagePreview)));
        expect(canvas, page, reason: label);
        expect(page.height, closeTo(tester.getSize(viewer).height, 1), reason: label);
        expect(page.center.dx, closeTo(tester.getCenter(viewer).dx, 1), reason: label);
        await tester.tap(find.byType(CloseButton));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('reset confirmation can be cancelled or applied to this library', (tester) async {
      final store = DataStore();
      addTearDown(store.dispose);
      await tester.pumpWidget(ChangeNotifierProvider.value(value: store, child: buildSection()));

      final reset = find.widgetWithText(SettingsRow, 'Reset statistics');
      for (final action in ['Cancel', 'Reset statistics']) {
        await tester.ensureVisible(reset);
        await tester.pumpAndSettle();
        await tester.tap(reset);
        await tester.pumpAndSettle();
        expect(find.text('Reset reading statistics?'), findsOneWidget);
        await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text(action)));
        await tester.pumpAndSettle();
        expect(store.statisticsResetAt == null, action == 'Cancel');
      }
    });

    testWidgets('renders desktop reading typography and behavior options', (tester) async {
      await tester.pumpWidget(buildSection(isDesktop: true));
      await tester.pumpAndSettle();
      expect(find.text('Typography'), findsOneWidget);
      expect(find.text('Font size'), findsOneWidget);
      expect(find.text('Behavior'), findsOneWidget);
      expect(find.text('Other'), findsOneWidget);
      expect(find.text('Dictionaries'), findsOneWidget);
      expect(find.text('Reset statistics'), findsOneWidget);
    });
  });
}
