import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

class Api {
  Api(this.base);
  final String base;
  /// Accounts signed in since the app was opened, kept in memory only.
  static final accounts = <Api>[];
  String name = '';
  String token = '';
  int myId = 0;
  bool isNew = false;
  late SimpleKeyPair keys;
  final cipher = AesGcm.with256bits();

  // The password never leaves the device: one value logs in, another makes the key.
  Future<List<int>> _derive(String pass, String salt) async {
    final k = await Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 100000, bits: 256)
        .deriveKeyFromPassword(password: pass, nonce: utf8.encode(salt));
    return k.extractBytes();
  }

  bool needsName = false;

  // Kept in memory only, to set up username sign-in once the username is known
  String? _pass;
  String _login = '';
  List<int> _seed = [];

  /// Lets an email or phone account also sign in with its username.
  Future<void> linkUsername() async {
    final pass = _pass, user = name;
    if (pass == null || user == _login || user.startsWith('user_')) return;
    try {
      final wrap = SecretKey(await _derive(pass, 'connectx-wrap:$user'));
      await post('alias', {
        'current': base64Encode(await _derive(pass, 'connectx-auth:$_login')),
        'password': base64Encode(await _derive(pass, 'connectx-auth:$user')),
        'wrapped': await seal({'seed': base64Encode(_seed)}, wrap),
      });
    } catch (_) {} // signing in with email or phone still works
  }

  Future<void> signIn(String path, String user, String pass, [Map extra = const {}]) async {
    var name = user.trim().toLowerCase();
    if (RegExp(r'^\+?[0-9 \-]+$').hasMatch(name)) name = name.replaceAll(RegExp(r'[ \-]'), '');
    if (pass.length < 8) throw Exception('Password needs 8 or more characters');
    var seed = await _derive(pass, 'connectx-key:$name');
    keys = await X25519().newKeyPairFromSeed(seed);
    final data = await post(path, {
      ...extra,
      'username': name,
      'password': base64Encode(await _derive(pass, 'connectx-auth:$name')),
      'publicKey': base64Encode((await keys.extractPublicKey()).bytes),
    });
    // Signed in by username: the server returns the account's own key, still encrypted
    final wrapped = data['wrapped'];
    if (wrapped != null) {
      final wrap = SecretKey(await _derive(pass, 'connectx-wrap:$name'));
      seed = base64Decode((await unseal(wrapped, wrap))['seed']);
      keys = await X25519().newKeyPairFromSeed(seed);
    }
    _pass = wrapped == null ? pass : null;
    _login = name;
    _seed = seed;
    token = data['token'];
    myId = data['user']['id'];
    this.name = '${data['user']['username']}';
    needsName = '${data['user']['username']}'.startsWith('user_');
    linkUsername(); // runs in the background
  }

  Map<String, String> get _headers =>
      {'content-type': 'application/json', 'authorization': 'Bearer $token'};

  dynamic _read(http.Response r) {
    dynamic data;
    try {
      data = jsonDecode(r.body);
    } on FormatException {
      throw Exception('No ConnectX server at $base. Start 2-start-server.bat.');
    }
    if (r.statusCode >= 300) throw Exception(data['error']);
    return data;
  }

  Future<dynamic> get(String path) async =>
      _read(await http.get(Uri.parse('$base/$path'), headers: _headers));
  Future<dynamic> post(String path, Map body) async =>
      _read(await http.post(Uri.parse('$base/$path'), headers: _headers, body: jsonEncode(body)));

  Future<dynamic> put(String path, Map body) async =>
      _read(await http.put(Uri.parse('$base/$path'), headers: _headers, body: jsonEncode(body)));

  Future<dynamic> delete(String path) async =>
      _read(await http.delete(Uri.parse('$base/$path'), headers: _headers));

  Future<SecretKey> chatKey(String theirPublicKey) async {
    final shared = await X25519().sharedSecretKey(
        keyPair: keys,
        remotePublicKey: SimplePublicKey(base64Decode(theirPublicKey), type: KeyPairType.x25519));
    return Hkdf(hmac: Hmac.sha256(), outputLength: 32)
        .deriveKey(secretKey: shared, info: utf8.encode('connectx-chat'));
  }

  Future<String> seal(Map data, SecretKey key) async => base64Encode(
      (await cipher.encrypt(utf8.encode(jsonEncode(data)), secretKey: key)).concatenation());

  Future<Map> unseal(String box, SecretKey key) async {
    final b = SecretBox.fromConcatenation(base64Decode(box), nonceLength: 12, macLength: 16);
    return jsonDecode(utf8.decode(await cipher.decrypt(b, secretKey: key)));
  }
}
