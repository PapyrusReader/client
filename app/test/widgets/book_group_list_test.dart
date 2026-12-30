import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papyrus/widgets/shared/book_group_list.dart';

import '../helpers/test_helpers.dart';

void main() {
  testWidgets('grouped rows build lazily and collapsing skips the whole group', (tester) async {
    final built = <int>{};

    await tester.pumpWidget(
      createTestApp(
        child: BookGroupList<int>(
          groups: {
            'first': List.generate(10000, (i) => i),
            'last': [10000],
          },
          itemLabel: 'note',
          onClearFilters: () {},
          itemBuilder: (number) {
            built.add(number);
            return SizedBox(height: 60, child: Text('Row $number'));
          },
        ),
      ),
    );

    expect(built.length, lessThan(30));
    expect(find.text('Row 0'), findsOneWidget);
    await tester.tap(find.text('10000 notes'));
    await tester.pumpAndSettle();
    expect(find.text('Row 0'), findsNothing);
    expect(find.text('Row 10000'), findsOneWidget);
    await tester.tap(find.text('10000 notes'));
    await tester.pumpAndSettle();
    expect(find.text('Row 0'), findsOneWidget);
    expect(built.length, lessThan(30));
  });
}
