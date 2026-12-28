import 'package:flutter/material.dart';
import 'api.dart';
import 'home.dart';
import 'theme.dart';

/// Shown once, between login and chats, until a username is chosen.
class UsernamePage extends StatefulWidget {
  const UsernamePage(this.api, {super.key});
  final Api api;
  @override
  State<UsernamePage> createState() => _UsernameState();
}

class _UsernameState extends State<UsernamePage> {
  final name = TextEditingController();
  String error = '';
  bool busy = false;

  Future<void> save() async {
    if (busy) return;
    setState(() { busy = true; error = ''; });
    try {
      await widget.api.post('username', {'username': name.text.trim()});
      widget.api.needsName = false;
      widget.api.name = name.text.trim().toLowerCase();
      widget.api.linkUsername();
      if (!mounted) return;
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => HomePage(widget.api)));
    } catch (e) {
      if (mounted) setState(() { error = '$e'.replaceFirst('Exception: ', ''); busy = false; });
    }
  }

  @override
  Widget build(BuildContext context) => GlassScaffold(
        body: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(24), child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Glass(child: Padding(padding: const EdgeInsets.all(20), child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Choose your username', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text('Other people find you by this name.'),
            const SizedBox(height: 20),
            TextField(controller: name, autofocus: true, maxLength: 20, onSubmitted: (_) => save(),
                decoration: const InputDecoration(labelText: 'Username', prefixIcon: Icon(Icons.alternate_email))),
            if (error.isNotEmpty) Text(error, style: const TextStyle(color: Colors.red)),
            const SizedBox(height: 12),
            FilledButton(onPressed: busy ? null : save, child: const Text('Continue')),
          ]))),
        ))),
      );
}
