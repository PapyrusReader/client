import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/providers/shelves_provider.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:papyrus/widgets/library/library_filter_chips.dart';
import 'package:papyrus/widgets/shelves/shelves_filter_chips.dart';
import 'package:provider/provider.dart';

import '../../helpers/test_helpers.dart';

void main() {
  testWidgets('Shelves and Books keep the same filter and sort pill heights as text scales', (tester) async {
    const screen = Size(1600, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = screen;
    addTearDown(tester.view.reset);

    double pillHeight(String label) {
      final chip = find.widgetWithText(ActionChip, label);
      return tester.getSize(find.descendant(of: chip, matching: find.byType(Material))).height;
    }

    final eink = AppTheme.eink;
    for (final (theme, scale) in [(AppTheme.light, 1.0), (AppTheme.light, 1.5), (eink, 1.0)]) {
      await tester.pumpWidget(
        createTestApp(
          screenSize: screen,
          additionalProviders: [ChangeNotifierProvider(create: (_) => ShelvesProvider())],
          child: Theme(
            data: theme,
            child: MediaQuery(
              data: MediaQueryData(size: screen, textScaler: TextScaler.linear(scale)),
              child: const Column(children: [LibraryFilterChips(), ShelvesFilterChips()]),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(pillHeight('Contents'), pillHeight('Status'));
      expect(pillHeight('Name (A-Z)'), pillHeight('Last read'));
      if (theme == eink) {
        for (final chip in tester.widgetList<ActionChip>(find.byType(ActionChip))) {
          expect(chip.side, theme.chipTheme.side);
          expect(chip.shape, const RoundedRectangleBorder());
        }
      }
      expect(
        tester.getSize(find.byType(ShelvesFilterChips)).height,
        tester.getSize(find.byType(LibraryFilterChips)).height,
      );
    }
  });
}
