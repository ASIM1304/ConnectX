import 'package:connectx/composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final width in [320.0, 360.0, 412.0]) {
    testWidgets('message box stays wide on a ${width.toInt()} px phone', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 700);
      addTearDown(tester.view.reset);
      final input = TextEditingController();
      var sent = 0, voice = 0;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Align(
          alignment: Alignment.bottomCenter,
          child: Composer(input: input, onEmoji: () {}, onMenu: (_) {}, onCamera: () {},
              onVoice: () => voice++, onSend: () => sent++)))));

      expect(tester.getSize(find.byType(TextField)).width, greaterThan(100));
      expect(find.byIcon(Icons.camera_alt), findsOneWidget);
      await tester.tap(find.byIcon(Icons.mic));
      expect(voice, 1);

      await tester.enterText(find.byType(TextField), 'A long message that has to wrap onto more lines ' * 4);
      await tester.pump();
      expect(find.byIcon(Icons.camera_alt), findsNothing);
      await tester.tap(find.byIcon(Icons.send));
      expect(sent, 1);
      expect(tester.takeException(), isNull);
    });
  }
}
