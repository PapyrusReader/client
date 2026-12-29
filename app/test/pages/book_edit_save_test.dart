import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:papyrus/data/data_store.dart';
import 'package:papyrus/data/repositories/book_repository.dart';
import 'package:papyrus/models/book.dart';
import 'package:papyrus/pages/book_edit_page.dart';
import 'package:provider/provider.dart';

import '../helpers/test_helpers.dart';

class _RetryBooks extends InMemoryBookRepository {
  bool fail = true;

  @override
  Future<void> upsert(Book book) async {
    if (fail) {
      throw StateError('Write failed');
    }

    await super.upsert(book);
  }
}

void main() {
  testWidgets('Save reveals an invalid title and preserves edits across a failed write', _retrySave);
}

Future<void> _retrySave(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 750);
  addTearDown(tester.view.reset);
  final books = _RetryBooks()..replaceAll([buildTestBook(id: 'draft', title: 'Original')]);
  final store = DataStore(bookRepository: books);
  addTearDown(store.dispose);
  final router = GoRouter(
    initialLocation: '/library/edit/draft',
    routes: [
      GoRoute(
        path: '/library',
        builder: (_, _) => const Scaffold(body: Text('Library')),
        routes: [
          bookEditRoute(canStay: (_) => true),
          GoRoute(
            name: 'BOOK_DETAILS',
            path: 'details/:bookId',
            builder: (_, _) => const Scaffold(body: Text('Saved book')),
          ),
        ],
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: store,
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  final title = find.byWidgetPredicate((widget) => widget is TextField && widget.decoration?.labelText == 'Title*');
  await tester.enterText(title, '');
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Series'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Save'));
  await tester.pumpAndSettle();
  expect(tester.widget<TextField>(title).focusNode!.hasFocus, isTrue);
  final error = tester.getRect(find.text('Title is required'));
  expect(error.top, greaterThan(tester.getBottomLeft(find.text('Save')).dy));
  expect(error.bottom, lessThan(tester.view.physicalSize.height));
  expect(find.byType(SnackBar), findsNothing);
  await tester.enterText(title, 'Edited');
  await tester.pumpAndSettle();
  await tester.tap(find.text('Save'));
  await tester.pumpAndSettle();
  expect(find.text('Failed to save book. Please try again.'), findsOneWidget);
  expect(find.text('Edited'), findsOneWidget);
  expect(find.byType(SnackBar), findsNothing);
  await tester.enterText(title, 'Corrected');
  await tester.pumpAndSettle();
  expect(find.text('Failed to save book. Please try again.'), findsNothing);
  books.fail = false;
  await tester.tap(find.text('Save'));
  await tester.pumpAndSettle();
  expect((await books.getById('draft'))?.title, 'Corrected');
  expect(find.text('Saved book'), findsOneWidget);
}
