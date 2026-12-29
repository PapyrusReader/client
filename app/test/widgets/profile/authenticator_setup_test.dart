import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/auth/account_security.dart';
import 'package:papyrus/auth/auth_api_client.dart';
import 'package:papyrus/widgets/profile/authenticator_setup.dart';
import 'package:papyrus/widgets/profile/two_factor_settings.dart';
import 'package:papyrus/widgets/shared/app_progress_indicator.dart';
import 'package:qr_flutter/qr_flutter.dart';

const setup = (
  ticket: 'fixture',
  key: 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567',
  uri:
      'otpauth://totp/Papyrus:reader%40example.org?secret=ABCDEFGHIJKLMNOPQRSTUVWXYZ234567&issuer=Papyrus&digits=6&period=30',
);

class _Security implements AccountSecurity {
  final confirmation = Completer<AuthenticatorSetup?>();
  AuthApiException? verificationError;
  final attempts = <String>[];

  @override
  Future<AuthenticatorSetup?> googleSetup([Uri? callback]) => confirmation.future;

  @override
  Future<AuthenticatorSetup> start(SetupMethod method, String? proof) async {
    expect(method, SetupMethod.password);
    expect(proof, 'password');
    return setup;
  }

  @override
  Future<RecoveryCodes?> verify(AuthenticatorSetup pairing, String code) async {
    expect(pairing, setup);
    attempts.add(code);
    if (verificationError case final error?) throw error;
    expect(code, '123456');
    return (ticket: 'verified', codes: ['recovery-code']);
  }

  bool confirmed = false;

  @override
  Future<void> confirm(RecoveryCodes recovery) async {
    expect(recovery.ticket, 'verified');
    confirmed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _settings(_Security security, {bool hasPassword = false, VoidCallback? onChanged, String query = ''}) =>
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 320,
          child: TwoFactorSettings(
            security: security,
            uri: Uri.parse('/profile/account/two-factor$query'),
            onChanged: onChanged ?? () {},
            status: SecurityStatus.fromJson({
              'has_password': hasPassword,
              'two_factor': false,
              'recovery_codes_left': 0,
              'sessions': [],
            }),
          ),
        ),
      ),
    );

void main() {
  testWidgets('Set up starts Google verification directly and Cancel dismisses only pairing', _startGoogle);
  testWidgets('returning from Google resumes pairing without another Set up tap', _returnFromGoogle);
  testWidgets('pairing shows code errors on the field and preserves input on connection failure', _verifyCode);
  testWidgets('password setup refreshes settings only after recovery codes are confirmed', _confirmCodes);
  testWidgets('manual setup stays grouped with the QR code and can switch back', _manualSetup);
}

Future<void> _startGoogle(WidgetTester tester) async {
  final security = _Security();
  await tester.pumpWidget(_settings(security));
  expect(find.text('Cancel'), findsNothing);
  final button = find.byType(FilledButton);
  final bounds = tester.getRect(button);
  await tester.tap(find.text('Set up'));
  await tester.pump();
  expect(tester.widget<FilledButton>(button).onPressed, isNull);
  expect(find.byType(AlertDialog), findsNothing);
  await tester.pump(const Duration(milliseconds: 200));
  expect(find.byType(AppCircularProgressIndicator), findsNothing);
  expect(tester.getRect(button), bounds);
  await tester.pump(const Duration(milliseconds: 150));
  expect(find.byType(AppCircularProgressIndicator), findsOneWidget);
  expect(tester.getRect(button), bounds);

  security.confirmation.complete(setup);
  await tester.pumpAndSettle();
  expect(find.byType(AuthenticatorPairing), findsOneWidget);
  await tester.tap(find.text('Cancel'));
  await tester.pumpAndSettle();
  expect(find.byType(AlertDialog), findsNothing);
  expect(find.text('Set up'), findsOneWidget);
}

Future<void> _returnFromGoogle(WidgetTester tester) async {
  final security = _Security()..confirmation.complete(setup);
  await tester.pumpWidget(_settings(security, query: '?code=fixture'));
  await tester.pumpAndSettle();
  expect(find.byType(AuthenticatorPairing), findsOneWidget);
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
  expect(find.text('Set up'), findsOneWidget);
  expect(find.byType(AlertDialog), findsNothing);
}

Future<void> _verifyCode(WidgetTester tester) async {
  final security = _Security()..confirmation.complete(setup);
  await tester.pumpWidget(_settings(security, query: '?code=fixture'));
  await tester.pumpAndSettle();
  final field = find.byType(TextField);
  TextField input() => tester.widget<TextField>(field);

  Future<void> verify() async {
    await tester.tap(find.text('Verify code'));
    await tester.pumpAndSettle();
  }

  await tester.enterText(field, '12d3');
  await verify();
  expect(security.attempts, isEmpty);
  expect(input().controller!.text, '123');
  expect(input().decoration!.errorText, 'Enter all 6 digits.');
  expect(input().focusNode!.hasFocus, isTrue);

  security.verificationError = const AuthApiException(
    statusCode: 400,
    code: 'INVALID_AUTHENTICATOR_CODE',
    message: 'Invalid code. Try again.',
  );
  await tester.enterText(field, '012 3456');
  await tester.pumpAndSettle();
  expect(input().decoration!.errorText, isNull);
  await verify();
  expect(security.attempts, ['012345']);
  expect(input().decoration!.errorText, 'Invalid code. Try again.');
  expect(find.text('Invalid code. Try again.'), findsOneWidget);
  expect(input().focusNode!.hasFocus, isTrue);

  security.verificationError = const AuthApiException(statusCode: 0, message: 'Couldn’t connect.');
  await tester.enterText(field, '123456');
  await tester.pumpAndSettle();
  expect(input().decoration!.errorText, isNull);
  await verify();
  expect(input().controller!.text, '123456');
  expect(input().decoration!.errorText, isNull);
  expect(find.text('Couldn’t connect.'), findsOneWidget);
  expect(find.byType(QrImageView), findsOneWidget);

  security.verificationError = null;
  await verify();
  expect(find.text('Save recovery codes'), findsOneWidget);
}

Future<void> _confirmCodes(WidgetTester tester) async {
  final security = _Security();
  int changes = 0;
  await tester.pumpWidget(_settings(security, hasPassword: true, onChanged: () => changes++));
  await tester.tap(find.text('Set up'));
  await tester.pumpAndSettle();
  expect(find.text('Confirm your password'), findsOneWidget);
  await tester.enterText(find.byType(TextField), 'password');
  await tester.tap(find.text('Continue'));
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField), '123456');
  await tester.tap(find.text('Verify code'));
  await tester.pumpAndSettle();
  expect(find.text('Save recovery codes'), findsOneWidget);
  expect(security.confirmed, isFalse);
  expect(changes, 0);
  await tester.tap(find.text('I’ve saved my codes'));
  await tester.pumpAndSettle();
  expect(security.confirmed, isTrue);
  expect(changes, 1);
  expect(find.byType(AlertDialog), findsNothing);
}

Future<void> _manualSetup(WidgetTester tester) async {
  for (final width in [288.0, 568.0]) {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: width,
            child: const AuthenticatorPairing(setup: setup),
          ),
        ),
      ),
    );
    final qr = find.byType(QrImageView);
    final manual = find.widgetWithText(TextButton, 'Enter a setup key instead');
    expect(tester.getCenter(manual).dx, tester.getCenter(qr).dx);
    expect(tester.getTopLeft(manual).dy, greaterThan(tester.getBottomLeft(qr).dy));

    await tester.tap(manual);
    await tester.pumpAndSettle();
    expect(qr, findsNothing);
    final key = tester.widget<SelectableText>(find.byType(SelectableText)).data!;
    expect(key.replaceAll(RegExp(r'\s'), ''), setup.key);

    final buttons = find.bySubtype<OutlinedButton>();
    final copy = find.ancestor(of: find.text('Copy setup key'), matching: buttons);
    final showQr = find.ancestor(of: find.text('Show QR code'), matching: buttons);
    final copyRect = tester.getRect(copy);
    final qrRect = tester.getRect(showQr);
    expect(qrRect.height, copyRect.height);
    if (width == 568) {
      expect(qrRect.top, copyRect.top);
      expect(qrRect.left, greaterThan(copyRect.right));
    } else {
      expect(qrRect.center.dx, copyRect.center.dx);
      expect(qrRect.top, greaterThan(copyRect.bottom));
    }

    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(tester.getRect(showQr), qrRect);
    await tester.tap(showQr);
    await tester.pumpAndSettle();
    expect(qr, findsOneWidget);
  }
}
