import 'package:connectx/filters.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('filters stay on one line and scroll sideways', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    var groups = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(
        body: FilterRow(selected: 'All', onSelected: (_) {}, onGroups: () => groups++))));

    expect(tester.getCenter(find.text('Groups')).dy, tester.getCenter(find.text('All')).dy);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(-600, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Groups'));
    expect(groups, 1);
    expect(tester.takeException(), isNull);
  });
}
