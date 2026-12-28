import 'dart:async';
import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'api.dart';
import 'store.dart';
import 'package:image_picker/image_picker.dart';
import 'theme.dart';

Future<String> myPublicKey(Api api) async => base64Encode((await api.keys.extractPublicKey()).bytes);

/// Seals the group key so that only this person can open it.
Future<String> sealFor(Api api, String publicKey, String groupKey) async =>
    api.seal({'key': groupKey}, await api.chatKey(publicKey));

class GroupsPage extends StatefulWidget {
  const GroupsPage(this.api, this.friends, {super.key});
  final Api api;
  final List<dynamic> friends;
  @override
  State<GroupsPage> createState() => _GroupsState();
}

class _GroupsState extends State<GroupsPage> {
  List<dynamic> groups = [];
  Timer? timer;

  @override
  void initState() {
    super.initState();
    load();
    timer = Timer.periodic(const Duration(seconds: 4), (_) => load());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  void warn(Object e) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
  }

  Future<void> load() async {
    try {
      final list = await widget.api.get('groups') as List;
      if (mounted) setState(() => groups = list);
    } catch (e) {
      warn(e);
    }
  }

  Future<void> create() async {
    final name = TextEditingController();
    final chosen = <dynamic>{};
    final ok = await showDialog<bool>(context: context, builder: (c) => StatefulBuilder(builder: (c, set) => AlertDialog(
        title: const Text('New group'),
        content: SizedBox(width: 320, child: ListView(shrinkWrap: true, children: [
          TextField(controller: name, maxLength: 40, decoration: const InputDecoration(hintText: 'Group name')),
          for (final f in widget.friends)
            CheckboxListTile(title: Text(f['username']), value: chosen.contains(f),
                onChanged: (v) => set(() => v! ? chosen.add(f) : chosen.remove(f))),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Create')),
        ])));
    if (ok != true || name.text.trim().isEmpty) return;
    try {
      final key = base64Encode(await (await AesGcm.with256bits().newSecretKey()).extractBytes());
      final keys = <String, String>{'${widget.api.myId}': await sealFor(widget.api, await myPublicKey(widget.api), key)};
      for (final f in chosen) {
        keys['${f['id']}'] = await sealFor(widget.api, f['public_key'], key);
      }
      await widget.api.post('groups', {'name': name.text.trim(), 'keys': keys});
      await load();
    } catch (e) {
      warn(e);
    }
  }

  @override
  Widget build(BuildContext context) => GlassScaffold(
        appBar: AppBar(title: const Text('Groups'), actions: [
          IconButton(onPressed: create, tooltip: 'New group', icon: const Icon(Icons.group_add)),
        ]),
        body: ListView(children: [
          if (groups.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('No groups yet', textAlign: TextAlign.center)),
          for (final g in groups)
            ListTile(leading: CircleAvatar(
                backgroundImage: g['photo'] == null ? null : MemoryImage(base64Decode(g['photo'])),
                child: g['photo'] == null ? const Icon(Icons.group) : null), title: Text(g['name']),
                subtitle: Text('${(g['members'] as List).length} members'),
                onTap: () async {
                  await Navigator.push(context, MaterialPageRoute(builder: (_) => GroupChat(widget.api, g, widget.friends)));
                  load();
                }),
        ]),
      );
}

class GroupChat extends StatefulWidget {
  const GroupChat(this.api, this.group, this.friends, {super.key});
  final Api api;
  final Map group;
  final List<dynamic> friends;
  @override
  State<GroupChat> createState() => _GroupChatState();
}

class _GroupChatState extends State<GroupChat> {
  final input = TextEditingController();
  final focus = FocusNode();
  List<(Map, String)> messages = [];
  late final Set<dynamic> members = {...widget.group['members'] as List};
  String? rawKey;
  SecretKey? key;
  Timer? timer;
  String get path => 'groups/${widget.group['id']}';
  bool get owner => widget.group['owner'] == widget.api.myId;

  @override
  void initState() {
    super.initState();
    Store.openGroup = widget.group['id'];
    load();
    timer = Timer.periodic(const Duration(seconds: 3), (_) => load());
  }

  @override
  void dispose() {
    Store.openGroup = null;
    timer?.cancel();
    input.dispose();
    focus.dispose();
    super.dispose();
  }

  Future<bool> run(Future<void> Function() job) async {
    try {
      await job();
      return true;
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      return false;
    }
  }

  Future<void> load() => run(() async {
        if (key == null) {
          final opened = await widget.api.unseal(widget.group['key_box'], await widget.api.chatKey(widget.group['owner_key']));
          rawKey = opened['key'];
          key = SecretKey(base64Decode(rawKey!));
        }
        final list = <(Map, String)>[];
        for (final m in await widget.api.get('$path/messages') as List) {
          list.add((m, (await widget.api.unseal(m['box'], key!))['text']));
        }
        if (mounted) setState(() => messages = list);
      });

  Future<void> send() async {
    final text = input.text.trim();
    if (text.isEmpty || key == null) return;
    input.clear();
    focus.requestFocus();
    final ok = await run(() async {
      await widget.api.post('$path/messages', {'box': await widget.api.seal({'type': 'text', 'text': text}, key!)});
      await load();
    });
    if (!ok && mounted) input.text = text;
  }

  Future<void> changePhoto() => run(() async {
        final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 256, maxHeight: 256, imageQuality: 60);
        if (x == null) return;
        await widget.api.post('$path/photo', {'photo': base64Encode(await x.readAsBytes())});
      });

  void manage() => showDialog(context: context, builder: (c) => StatefulBuilder(builder: (c, set) => AlertDialog(
      title: Text(widget.group['name']),
      content: SizedBox(width: 320, child: ListView(shrinkWrap: true, children: [
        SwitchListTile(title: const Text('Mute notifications'), value: Store.muted.contains('g${widget.group['id']}'),
            onChanged: (_) async {
              await Store.flip('muted', Store.muted, 'g${widget.group['id']}');
              if (c.mounted) set(() {});
            }),
        if (owner) TextButton.icon(onPressed: changePhoto, icon: const Icon(Icons.photo_camera), label: const Text('Group photo')),
        if (owner)
          for (final f in widget.friends)
            CheckboxListTile(title: Text(f['username']), value: members.contains(f['id']),
                onChanged: (v) async {
                  final ok = await run(() async {
                    if (v!) {
                      await widget.api.post('$path/members', {'user': f['id'], 'box': await sealFor(widget.api, f['public_key'], rawKey!)});
                    } else {
                      await widget.api.delete('$path/members/${f['id']}');
                    }
                  });
                  if (ok && c.mounted) set(() => v! ? members.add(f['id']) : members.remove(f['id']));
                }),
        TextButton(onPressed: () async {
          if (await run(() => widget.api.delete('$path/members/${widget.api.myId}')) && mounted && c.mounted) {
            Navigator.pop(c);
            Navigator.pop(context);
          }
        }, child: Text(owner ? 'Delete group for everyone' : 'Leave group')),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))])));

  @override
  Widget build(BuildContext context) => GlassScaffold(
        appBar: AppBar(title: Text(widget.group['name']), actions: [
          IconButton(onPressed: manage, tooltip: 'Group info', icon: const Icon(Icons.info_outline)),
        ]),
        body: SafeArea(child: Column(children: [
          Expanded(child: ListView(reverse: true, padding: const EdgeInsets.all(12), children: [
            for (final (m, text) in messages.reversed)
              Align(
                alignment: m['sender_id'] == widget.api.myId ? Alignment.centerRight : Alignment.centerLeft,
                child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 320), child: Card(child: ListTile(
                  title: Text(text),
                  subtitle: Text(m['username']),
                  onLongPress: m['sender_id'] != widget.api.myId ? null : () async {
                    final yes = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
                        title: const Text('Delete for everyone?'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
                        ]));
                    if (yes == true && await run(() => widget.api.delete('$path/messages/${m['id']}'))) load();
                  },
                ))),
              ),
          ])),
          Padding(padding: const EdgeInsets.all(8), child: Row(children: [
            Expanded(child: TextField(controller: input, focusNode: focus, minLines: 1, maxLines: 5,
                textInputAction: TextInputAction.send, onEditingComplete: send,
                decoration: const InputDecoration(hintText: 'Message'))),
            IconButton.filled(onPressed: send, icon: const Icon(Icons.send)),
          ])),
        ])),
      );
}
