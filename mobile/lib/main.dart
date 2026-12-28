import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'api.dart';
import 'aurora.dart';
import 'home.dart';
import 'theme.dart';
import 'username.dart';
import 'notify.dart';

void main() => runApp(ListenableBuilder(
    listenable: Listenable.merge([dark, accent]),
    builder: (_, __) => MaterialApp(
    title: 'ConnectX',
    debugShowCheckedModeBanner: false,
    theme: appTheme(),
    home: const LoginPage())));

// The Android emulator reaches your computer at 10.0.2.2
String defaultServer() {
  const address = String.fromEnvironment('SERVER');
  // The server delivers the web app itself, so use whatever address opened it
  if (kIsWeb && (Uri.base.port == 5000 || Uri.base.scheme == 'https')) return Uri.base.origin;
  if (address.isNotEmpty) return address;
  return !kIsWeb && defaultTargetPlatform == TargetPlatform.android
      ? 'http://10.0.2.2:5000'
      : 'http://localhost:5000';
}

bool strongPassword(String p) =>
    p.length >= 8 && RegExp(r'[0-9]').hasMatch(p) && RegExp(r'[^A-Za-z0-9]').hasMatch(p);

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, this.adding = false});
  final bool adding; // opened from "Add account"
  @override
  State<LoginPage> createState() => _LoginState();
}

class _LoginState extends State<LoginPage> {
  final server = TextEditingController(text: defaultServer());
  final user = TextEditingController();
  final pass = TextEditingController();
  String error = '';
  bool busy = false;

  void enter(Api api) => Navigator.pushAndRemoveUntil(context,
      MaterialPageRoute(builder: (_) => api.needsName ? UsernamePage(api) : HomePage(api)), (_) => false);

  Future<void> go(String path) async {
    if (busy) return;
    final p = pass.text;
    // The admin signs in from this same page and is sent to the admin screen
    if (path == 'login' && user.text.contains('@')) {
      try {
        final api = Api(server.text.trim());
        final email = user.text.trim();
        final check = await api.post('admin/check', {'email': email});
        if (check['admin'] == true) {
          // With 2FA on, the admin page asks for the code itself
          if (check['twofa'] == true) {
            if (!openAdmin('${api.base}/admin')) setState(() => error = 'Open the admin page in a browser');
            return;
          }
          final data = await api.post('admin/login', {'email': email, 'password': p});
          if (!openAdmin('${api.base}/admin#${data['token']}')) {
            setState(() => error = 'Open the admin page in a browser');
          }
          return;
        }
      } catch (e) {
        if (mounted) setState(() => error = '$e');
        return;
      }
    }
    if (path == 'register' &&
        !strongPassword(p)) {
      setState(() => error = 'Password needs 8+ characters, a number and a special character');
      return;
    }
    setState(() { busy = true; error = ''; });
    try {
      final api = Api(server.text.trim());
      if (path == 'register' && !user.text.contains('@') && !RegExp(r'^\+?[0-9 \-]{7,}$').hasMatch(user.text.trim())) {
        throw Exception('Sign up with an email or phone number');
      }
      await api.signIn(path, user.text, pass.text);
      api.isNew = path == 'register';
      if (!mounted) return;
      enter(api);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> forgot() async {
    final code = TextEditingController(), fresh = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
          title: const Text('Reset password'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Old messages will be erased.'),
            TextField(controller: code, decoration: const InputDecoration(labelText: 'Recovery code')),
            TextField(controller: fresh, obscureText: true, decoration: const InputDecoration(labelText: 'New password')),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Reset')),
          ],
        ));
    if (ok != true) return;
    if (!strongPassword(fresh.text)) {
      setState(() => error = 'Password needs 8+ characters, a number and a special character');
      return;
    }
    try {
      final api = Api(server.text.trim())..isNew = true;
      await api.signIn('reset', user.text, fresh.text, {'code': code.text});
      if (mounted) enter(api);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  InputDecoration field(String label, IconData icon) => InputDecoration(
        hintText: label,
        hintStyle: const TextStyle(color: mint),
        suffixIcon: Icon(icon, color: mint),
        filled: false,
        enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: mint)),
        focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: mint, width: 2.5)),
      );

  @override
  Widget build(BuildContext context) {
    const white = TextStyle(color: mint);
    final link = TextButton.styleFrom(foregroundColor: mint);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: widget.adding ? AppBar(foregroundColor: mint, title: const Text('Add account')) : null,
      body: Aurora(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: LiquidGlass(
                child: Column(children: [
                  const Text('ConnectX', style: TextStyle(color: mint, fontSize: 32, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 28),
                  TextField(controller: user, autofocus: true, style: white, cursorColor: mint,
                      decoration: field('Username, email or phone number', Icons.person)),
                  const SizedBox(height: 18),
                  TextField(controller: pass, obscureText: true, style: white, cursorColor: mint,
                      onSubmitted: (_) => go('login'), decoration: field('Password', Icons.lock)),
                  Align(alignment: Alignment.centerRight,
                      child: TextButton(style: link, onPressed: forgot, child: const Text('Forgot password?'))),
                  SizedBox(width: double.infinity, height: 46, child: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: mint, foregroundColor: Colors.black87),
                      onPressed: () => go('login'), child: const Text('Log in'))),
                  const SizedBox(height: 14),
                  const Text("Don't have an account?", style: white),
                  TextButton(style: link, onPressed: () => go('register'), child: const Text('Create account')),
                  if (busy) const LinearProgressIndicator(),
                  if (error.isNotEmpty) Text(error, style: white),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
