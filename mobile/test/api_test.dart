import 'dart:convert';
import 'package:connectx/api.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a friend can read a sealed message, a stranger cannot', () async {
    final a = Api(''), b = Api(''), c = Api('');
    for (final x in [a, b, c]) {
      x.keys = await X25519().newKeyPair();
    }
    Future<String> public(Api x) async =>
        base64Encode((await x.keys.extractPublicKey()).bytes);

    final box = await a.seal({'text': 'hello'}, await a.chatKey(await public(b)));
    final read = await b.unseal(box, await b.chatKey(await public(a)));
    expect(read['text'], 'hello');
    final wrong = await c.chatKey(await public(a));
    await expectLater(c.unseal(box, wrong), throwsA(isA<SecretBoxAuthenticationError>()));
  });
}
