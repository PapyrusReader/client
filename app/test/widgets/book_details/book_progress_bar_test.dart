import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/providers/enums/library_reading_status.dart';
import 'package:papyrus/widgets/book_details/book_progress_bar.dart';

import '../../helpers/test_helpers.dart';

void main() {
  group('BookProgressBar', () {
    Widget buildWidget({
      double progress = 0.5,
      LibraryReadingStatus status = LibraryReadingStatus.unread,
      BookFormat? format,
      bool isPhysical = false,
      int? currentPage,
      int? totalPages,
      Map<String, dynamic>? metadata,
      bool showLabel = true,
      VoidCallback? onTap,
    }) {
      return createTestApp(
        child: BookProgressBar(
          book: buildTestBook(
            currentPosition: progress,
            readingStatus: status,
            fileFormat: format,
            isPhysical: isPhysical,
            currentPage: currentPage,
            pageCount: totalPages,
            customMetadata: metadata,
          ),
          showLabel: showLabel,
          onTap: onTap,
        ),
      );
    }

    group('rendering', () {
      testWidgets('displays a LinearProgressIndicator', (tester) async {
        await tester.pumpWidget(buildWidget());
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
      });

      testWidgets('shows percentage label by default', (tester) async {
        await tester.pumpWidget(buildWidget(progress: 0.42));
        expect(find.text('42%'), findsOneWidget);
      });

      testWidgets('estimates from content progress instead of stale screen pages', (tester) async {
        for (final format in [BookFormat.epub, BookFormat.mobi, BookFormat.azw3, BookFormat.txt]) {
          await tester.pumpWidget(buildWidget(format: format, progress: 0.37, currentPage: 150, totalPages: 396));
          expect(find.text('147 / 396 (37%)'), findsOneWidget);
        }
      });

      testWidgets('prioritizes publisher pages and labels the text-based fallback', (tester) async {
        await tester.pumpWidget(
          buildWidget(
            format: BookFormat.epub,
            totalPages: 396,
            metadata: {
              'reader_pages': {'number': 103, 'count': 250, 'estimated': false},
            },
          ),
        );

        expect(find.text('103 / 250 (50%)'), findsOneWidget);

        await tester.pumpWidget(
          buildWidget(
            format: BookFormat.epub,
            metadata: {
              'reader_pages': {'number': 13, 'count': 25, 'estimated': true},
            },
          ),
        );

        expect(find.text('13 / 25 (50%)'), findsOneWidget);
      });

      testWidgets('an existing end position overrides the page at the top of the last screen', (tester) async {
        await tester.pumpWidget(
          buildWidget(
            format: BookFormat.epub,
            progress: 1,
            metadata: {
              'reader_pages': {'number': 333, 'count': 334, 'estimated': true},
            },
          ),
        );

        expect(find.text('334 / 334 (100%)'), findsOneWidget);
      });

      testWidgets('marking a book complete displays the last page even with a partial resume position', (tester) async {
        for (final widget in [
          buildWidget(
            format: BookFormat.epub,
            status: LibraryReadingStatus.completed,
            metadata: {
              'reader_pages': {'number': 13, 'count': 25, 'estimated': false},
            },
          ),
          buildWidget(format: BookFormat.pdf, status: LibraryReadingStatus.completed, currentPage: 13, totalPages: 25),
        ]) {
          await tester.pumpWidget(widget);
          expect(find.text('25 / 25 (100%)'), findsOneWidget);
          final bar = find.byType(LinearProgressIndicator);
          expect(tester.widget<LinearProgressIndicator>(bar).color, Theme.of(tester.element(bar)).colorScheme.tertiary);
        }
      });

      testWidgets('falls back to percentage for invalid page numbers', (tester) async {
        for (final page in [0, 397]) {
          await tester.pumpWidget(
            buildWidget(format: BookFormat.pdf, progress: 0.37, currentPage: page, totalPages: 396),
          );
          expect(find.text('37%'), findsOneWidget);
        }
      });

      testWidgets('shows valid page numbers for PDFs, comics and physical books', (tester) async {
        for (final format in [BookFormat.pdf, BookFormat.cbr, BookFormat.cbz]) {
          await tester.pumpWidget(buildWidget(format: format, currentPage: 150, totalPages: 300));
          expect(find.text('150 / 300 (50%)'), findsOneWidget);
        }

        await tester.pumpWidget(buildWidget(isPhysical: true, currentPage: 150, totalPages: 300));
        expect(find.text('150 / 300 (50%)'), findsOneWidget);
      });

      testWidgets('hides label when showLabel is false', (tester) async {
        await tester.pumpWidget(buildWidget(progress: 0.5, showLabel: false));
        expect(find.text('50%'), findsNothing);
      });
    });

    group('progress formatting', () {
      testWidgets('0% progress', (tester) async {
        await tester.pumpWidget(buildWidget(progress: 0.0));
        expect(find.text('0%'), findsOneWidget);
      });

      testWidgets('100% progress', (tester) async {
        await tester.pumpWidget(buildWidget(progress: 1.0));
        expect(find.text('100%'), findsOneWidget);
        final bar = find.byType(LinearProgressIndicator);
        expect(tester.widget<LinearProgressIndicator>(bar).color, Theme.of(tester.element(bar)).colorScheme.primary);
      });

      testWidgets('rounds to nearest percentage', (tester) async {
        await tester.pumpWidget(buildWidget(progress: 0.335));
        expect(find.text('34%'), findsOneWidget);
      });
    });

    group('onTap', () {
      testWidgets('wraps in GestureDetector when onTap provided', (tester) async {
        var called = false;
        await tester.pumpWidget(buildWidget(onTap: () => called = true));
        expect(find.byType(GestureDetector), findsOneWidget);
        await tester.tap(find.byType(GestureDetector));
        expect(called, true);
      });

      testWidgets('does not wrap in GestureDetector when onTap is null', (tester) async {
        await tester.pumpWidget(buildWidget());
        expect(find.byType(GestureDetector), findsNothing);
      });
    });
  });
}
