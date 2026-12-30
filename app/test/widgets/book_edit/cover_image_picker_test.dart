import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/utils/image_utils.dart';
import 'package:papyrus/widgets/book/private_book_cover.dart';
import 'package:papyrus/widgets/book_edit/cover_image_picker.dart';

import '../../helpers/support_file_picker.dart';

void main() {
  testWidgets('oversized covers are rejected even when the picker understates their size', (tester) async {
    final original = FilePickerPlatform.instance;
    final picker = SupportFilePicker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = original);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CoverImagePicker(
            coverWidth: 140,
            onUrlChanged: (_) => fail('The existing cover must stay selected'),
            onFileChanged: (_) => fail('An oversized cover must not reach the editor'),
          ),
        ),
      ),
    );
    for (final file in [
      SupportPlatformFile(name: 'large.jpg', size: maxCoverBytes + 1),
      SupportPlatformFile(
        name: 'large.jpg',
        size: 1,
        readStream: Stream.fromIterable([
          Uint8List(maxCoverBytes),
          [1],
        ]),
      ),
    ]) {
      picker.result = [file];
      final button = tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Upload'));
      await tester.runAsync(button.onPressed! as Future<void> Function());
      await tester.pump();
      expect(find.text('Choose an image up to 5 MB.'), findsOneWidget);
    }
  });

  testWidgets('server-backed cover uses the private media renderer', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: CoverImagePicker(
          bookId: 'book-1',
          mediaId: 'cover-1',
          coverWidth: 200,
          onUrlChanged: (_) {},
          onFileChanged: (_) {},
        ),
      ),
    );

    final cover = tester.widget<CoverImage>(find.byType(CoverImage));
    expect(cover.bookId, 'book-1');
    expect(cover.mediaId, 'cover-1');
  });
}
