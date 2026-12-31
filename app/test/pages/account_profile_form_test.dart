import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image/image.dart' as image;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/auth/auth_models.dart';
import 'package:papyrus/widgets/profile/account_profile_form.dart';
import 'package:papyrus/widgets/profile/account_settings_section.dart';
import 'package:papyrus/providers/auth_provider.dart';
import 'package:papyrus/themes/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/pending_verification_test.dart' as http_auth;
import '../providers/auth_provider_test.dart' show FakeAuthRepository;
import '../helpers/support_file_picker.dart';

const _securityStatus = {
  'has_password': true,
  'two_factor': false,
  'recovery_codes_left': 0,
  'sessions': [],
};

class _Repository extends FakeAuthRepository {
  _Repository() : super(apiClient: http_auth.repository((_) async => http_auth.response(_securityStatus)).apiClient);

  static const _avatarUrl = '/users/me/avatar/11111111-1111-1111-1111-111111111111';

  String? savedName;
  bool fail = false;
  Uint8List? savedPhoto;
  int photoDownloads = 0;

  @override
  Future<PapyrusUser> updateCurrentUser({String? displayName, String? avatarUrl}) async {
    if (fail) {
      throw StateError('Offline');
    }

    savedName = displayName;

    if (avatarUrl == '') {
      savedPhoto = null;
    }

    return _user(
      displayName!,
      avatarUrl: savedPhoto == null ? null : _avatarUrl,
    );
  }

  @override
  Future<PapyrusUser> uploadProfilePhoto(Uint8List bytes, {required String displayName}) async {
    if (fail) {
      throw StateError('Offline');
    }

    savedName = displayName;
    savedPhoto = bytes;
    return _user(displayName, avatarUrl: _avatarUrl);
  }

  @override
  Future<Uint8List> downloadProfilePhoto(String avatarUrl) async {
    photoDownloads++;
    return savedPhoto!;
  }
}

PapyrusUser _user(String name, {String? avatarUrl}) => PapyrusUser(
  userId: 'reader',
  email: 'reader@example.com',
  displayName: name,
  avatarUrl: avatarUrl,
  emailVerified: true,
  createdAt: null,
  lastLoginAt: null,
);

Future<(Widget, AuthProvider, _Repository)> _showAccount(
  WidgetTester tester, {
  required double width,
  required double scale,
  required bool guest,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({'offline_mode': guest});

  final repository = _Repository()
    ..bootstrapResult = AuthTokens(
      accessToken: 'access',
      refreshToken: 'refresh',
      tokenType: 'Bearer',
      expiresIn: 3600,
      user: _user('Reader'),
    );

  final auth = AuthProvider(
    await SharedPreferences.getInstance(),
    repository: repository,
    bootstrapOnCreate: false,
  );

  await auth.bootstrap();
  addTearDown(auth.dispose);

  final app = ChangeNotifierProvider.value(
    value: auth,
    child: MaterialApp(
      theme: AppTheme.dark.copyWith(visualDensity: VisualDensity.compact),
      home: Scaffold(
        body: SingleChildScrollView(child: AccountSettingsSection(isDesktop: width >= 840)),
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
    ),
  );
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();

  final avatarCrop = find.descendant(of: find.byType(AccountProfileForm), matching: find.byType(ClipOval));
  expect(tester.getSize(avatarCrop), const Size.square(48));
  expect(find.text(guest ? 'AU' : 'R'), findsOneWidget);
  expect(find.text('No email provided'), findsNothing);
  return (app, auth, repository);
}

Future<void> _openEditor(WidgetTester tester, AuthProvider auth) async {
  final edit = find.widgetWithText(TextButton, 'Edit');
  await tester.ensureVisible(edit);
  expect(find.text(auth.profileDisplayName), findsOneWidget);
  expect(find.text('reader@example.com'), auth.isOfflineMode ? findsNothing : findsOneWidget);
  expect(find.byType(TextFormField), findsNothing);
  final avatar = find.descendant(of: find.byType(AccountProfileForm), matching: find.byType(ClipOval));
  final email = find.text('reader@example.com');
  final avatarBounds = tester.getRect(avatar);
  final emailBounds = auth.isOfflineMode ? null : tester.getRect(email);

  await tester.tap(edit);
  await tester.pump();
  final label = tester.element(find.text('Change photo'));
  expect(DefaultTextStyle.of(label).style.color, Theme.of(label).colorScheme.primary);
  await tester.pumpAndSettle();
  expect(tester.getRect(avatar), avatarBounds);

  if (emailBounds != null) {
    expect(tester.getRect(email), emailBounds);
  }

  expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed, isNull);
}

Future<void> _choosePhoto(WidgetTester tester, SupportFilePicker picker) async {
  final changePhoto = find.widgetWithText(TextButton, 'Change photo');
  await tester.ensureVisible(changePhoto);
  await tester.tap(changePhoto);
  await tester.pumpAndSettle();

  final photo = image.encodePng(image.Image(width: 8, height: 8));
  picker.result = [SupportPlatformFile(name: 'photo.png', size: photo.length, bytes: photo)];

  await tester.runAsync(() async {
    await tester.tap(changePhoto);
    await tester.pump();
    while (find.text('Opening photo…').evaluate().isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
  });

  await tester.pumpAndSettle();
}

Future<void> _previewPhoto(WidgetTester tester, Finder avatar) async {
  final preview = find.byTooltip('Preview photo');

  for (var attempt = 0; attempt < 100 && preview.evaluate().isEmpty; attempt++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }

  expect(preview, findsOneWidget);
  final photo = tester.widget<Image>(avatar).image;
  await tester.tap(avatar);
  await tester.pumpAndSettle();
  final enlarged = find.descendant(of: find.byType(Dialog), matching: find.byType(Image));
  expect(tester.widget<Image>(enlarged).image, photo);
  expect(tester.widget<Image>(enlarged).fit, BoxFit.contain);
  expect(tester.getSize(enlarged).width, greaterThan(tester.getSize(avatar).width));
  await tester.tap(find.byType(CloseButton));
  await tester.pumpAndSettle();
  expect(find.byType(Dialog), findsNothing);
}

Future<void> _verifyPhotoRemoval(WidgetTester tester, {required bool guest}) async {
  final (_, auth, repository) = await _showAccount(tester, width: guest ? 320 : 1280, scale: 1, guest: guest);
  final name = auth.profileDisplayName;
  final photo = image.encodePng(image.Image(width: 8, height: 8));
  await auth.updateProfile(displayName: name, photoBytes: photo);
  await tester.pumpAndSettle();
  final avatar = find.descendant(of: find.byType(AccountProfileForm), matching: find.byType(Image));
  final remove = find.byTooltip('Remove photo');
  await _openEditor(tester, auth);
  expect(find.byTooltip('Preview photo'), findsNothing);
  await tester.tap(remove);
  await tester.pumpAndSettle();
  expect(avatar, findsNothing);
  expect(find.text(guest ? 'AU' : 'R'), findsOneWidget);
  expect(guest ? auth.profilePhotoBytes : repository.savedPhoto, photo);
  await tester.tap(find.text('Cancel'));
  await tester.pumpAndSettle();
  expect(avatar, findsOneWidget);

  await _openEditor(tester, auth);
  await tester.tap(remove);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Save'));
  await tester.pumpAndSettle();
  expect(avatar, findsNothing);
  expect(auth.profileDisplayName, name);
  expect(guest ? auth.profilePhotoBytes : repository.savedPhoto, isNull);

  if (guest) {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final restarted = AuthProvider(prefs, repository: _Repository(), bootstrapOnCreate: false);
    addTearDown(restarted.dispose);
    expect(restarted.profilePhotoBytes, isNull);
    expect(restarted.profileDisplayName, name);
  } else {
    expect(auth.user!.avatarUrl, isNull);
  }
}

void main() {
  testWidgets('initials show a click cursor only while the photo picker is available', (tester) async {
    final (_, auth, _) = await _showAccount(tester, width: 1280, scale: 1, guest: false);
    final avatar = find.descendant(of: find.byType(AccountProfileForm), matching: find.byType(ClipOval));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse, pointer: 1);
    await mouse.addPointer(location: tester.getCenter(avatar));
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(tester.binding.mouseTracker.debugDeviceActiveCursor(1), isNot(SystemMouseCursors.click));
    await _openEditor(tester, auth);
    expect(tester.binding.mouseTracker.debugDeviceActiveCursor(1), SystemMouseCursors.click);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.binding.mouseTracker.debugDeviceActiveCursor(1), isNot(SystemMouseCursors.click));
  });

  for (final guest in [false, true]) {
    testWidgets('removing a photo previews initials and persists only on Save, guest $guest', (tester) async {
      await _verifyPhotoRemoval(tester, guest: guest);
    });
  }

  testWidgets('verification from account settings keeps the session and reflects the confirmed address', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    var verified = false;
    var requests = 0;
    final repository = http_auth.repository((request) async {
      if (request.url.path.endsWith('/auth/security')) {
        return http_auth.response(_securityStatus);
      }

      if (request.url.path.endsWith('/users/me')) {
        return http_auth.response(http_auth.tokens(verified: verified)['user']!);
      }

      if (request.url.path.endsWith('/resend-verification')) {
        expect(jsonDecode(request.body), {'email': 'alice@example.com'});
        requests++;
        return http_auth.response({'message': 'Link requested', 'resend_after': 60});
      }

      expect(request.url.path.endsWith('/login'), isTrue);
      return http_auth.response(http_auth.tokens(verified: false));
    });

    final auth = AuthProvider(await SharedPreferences.getInstance(), repository: repository, bootstrapOnCreate: false);
    addTearDown(auth.dispose);
    await auth.login(email: 'alice@example.com', password: 'password');

    final app = ChangeNotifierProvider.value(
      value: auth,
      child: const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: AccountSettingsSection())),
      ),
    );

    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    expect(find.text('Email · Unverified'), findsOneWidget);
    final address = find.text('alice@example.com');
    final send = find.widgetWithText(TextButton, 'Send verification link');
    expect(tester.getTopLeft(send).dx, greaterThan(tester.getTopRight(address).dx));
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(send).dy, greaterThanOrEqualTo(tester.getBottomLeft(address).dy));
    expect(tester.getTopLeft(find.text('Send verification link')).dx, tester.getTopLeft(address).dx);
    expect(tester.getSize(send).height, greaterThanOrEqualTo(48));
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(send, findsNothing);
    expect(find.text('Check your inbox for the verification link.'), findsOneWidget);
    expect(auth.pendingVerification, isNull);
    expect(auth.isSignedIn, isTrue);
    verified = true;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    expect(auth.user!.emailVerified, isTrue);
    expect(find.text('Email · Unverified'), findsNothing);
    expect(send, findsNothing);
  });

  for (final guest in [false, true]) {
    for (final width in [320.0, 390.0, 1280.0]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('Account settings saves inline at $width, scale $scale, guest $guest', (tester) async {
          final (app, auth, repository) = await _showAccount(tester, width: width, scale: scale, guest: guest);
          await _openEditor(tester, auth);
          final name = find.widgetWithText(TextFormField, 'Display name');
          await tester.ensureVisible(name);
          await tester.enterText(name, 'Updated Reader');
          await tester.pump();
          await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
          expect(find.widgetWithText(FilledButton, 'Save').hitTestable(), findsOneWidget);
          final picker = SupportFilePicker();
          final previousPicker = FilePickerPlatform.instance;
          FilePickerPlatform.instance = picker;
          addTearDown(() => FilePickerPlatform.instance = previousPicker);
          await _choosePhoto(tester, picker);
          expect(repository.savedPhoto, isNull);
          await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
          final avatarImage = find.descendant(of: find.byType(AccountProfileForm), matching: find.byType(Image));

          final exerciseCancelAndRetry = width == 390 && scale == 1;

          if (exerciseCancelAndRetry) {
            expect(avatarImage, findsOneWidget);
            await tester.tap(find.text('Cancel'));
            await tester.pumpAndSettle();
            expect(avatarImage, findsNothing);
            expect(auth.profilePhotoBytes, isNull);
            await _openEditor(tester, auth);
            expect(tester.widget<TextFormField>(name).controller!.text, auth.profileDisplayName);
            await tester.enterText(name, 'Updated Reader');
            picker.result = [];
            await _choosePhoto(tester, picker);
          }

          if (!guest && exerciseCancelAndRetry) {
            repository.fail = true;
            await tester.tap(find.widgetWithText(FilledButton, 'Save'));
            await tester.pumpAndSettle();
            expect(repository.savedName, isNull);
            expect(find.text('Updated Reader'), findsOneWidget);
            expect(find.textContaining('Please try again.'), findsOneWidget);
            repository.fail = false;
          }

          final preview = tester.widget<Image>(avatarImage).image;
          await tester.tap(find.widgetWithText(FilledButton, 'Save'));
          await tester.pump();
          expect(tester.widget<Image>(avatarImage).image, preview);
          await tester.pumpAndSettle();
          expect(tester.widget<Image>(avatarImage).image, preview);
          expect(repository.photoDownloads, 0);

          if (guest) {
            expect(repository.savedName, isNull);
            expect(repository.savedPhoto, isNull);
            expect(auth.profileDisplayName, 'Updated Reader');
            expect(image.decodeJpg(auth.profilePhotoBytes!), isNotNull);
            final prefs = await SharedPreferences.getInstance();
            await prefs.reload();
            final restarted = AuthProvider(prefs, repository: _Repository(), bootstrapOnCreate: false);
            addTearDown(restarted.dispose);
            expect(restarted.profileDisplayName, 'Updated Reader');
            expect(restarted.profilePhotoBytes, auth.profilePhotoBytes);
          } else {
            expect(repository.savedName, 'Updated Reader');
            expect(repository.savedPhoto, isNotNull);
            expect(image.decodeJpg(repository.savedPhoto!), isNotNull);
          }

          expect(find.widgetWithText(AccountProfileForm, 'Updated Reader'), findsOneWidget);
          expect(find.widgetWithText(TextButton, 'Edit'), findsOneWidget);
          expect(find.text('Save'), findsNothing);
          await tester.pumpWidget(const SizedBox());
          await tester.pumpWidget(app);
          await tester.pumpAndSettle();
          expect(avatarImage, findsOneWidget);
          await _previewPhoto(tester, avatarImage);
          expect(repository.photoDownloads, guest ? 0 : 1);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
