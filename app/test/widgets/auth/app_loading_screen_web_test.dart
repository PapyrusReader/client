@TestOn('browser')
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/widgets/auth/app_loading_screen.dart';
import 'package:papyrus/widgets/auth/auth_branding.dart';
import 'package:web/web.dart' as web;

void main() {
  testWidgets('keeps the original logo through session restore and sign-in', (tester) async {
    final startup = web.document.createElement('div')..id = 'papyrus-startup';
    web.document.body!.appendChild(startup);
    addTearDown(() => startup.remove());

    for (final step in ['restore', 'sign-in']) {
      await tester.pumpWidget(MaterialApp(home: AppLoadingScreen(key: ValueKey(step))));
      expect(startup.hasAttribute('data-retained'), isTrue);
      expect(startup.isConnected, isTrue);
      expect(find.byType(AuthBranding), findsNothing);
    }

    await tester.pumpWidget(const SizedBox.shrink());
    expect(startup.isConnected, isFalse);
  });
}
