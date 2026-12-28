import 'package:connectx/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('login page shows its buttons', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginPage()));
    expect(find.text('ConnectX'), findsOneWidget);
    expect(find.text('Log in'), findsOneWidget);
    expect(find.text('Create account'), findsOneWidget);
  });

  test('password rule', () {
    expect(strongPassword('Test@123'), isTrue);
    expect(strongPassword('password'), isFalse);
    expect(strongPassword('pass1234'), isFalse);
    expect(strongPassword('a@1'), isFalse);
  });
}
