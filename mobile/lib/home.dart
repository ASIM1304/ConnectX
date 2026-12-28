import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import 'api.dart';
import 'chat.dart';
import 'filters.dart';
import 'extras.dart';
import 'logo.dart';
import 'theme.dart';
import 'store.dart';
import 'groups.dart';
import 'settings.dart';
import 'notify.dart';
import 'main.dart';

class HomePage extends StatefulWidget {
  const HomePage(this.api, {super.key});
  final Api api;
  @override
  State<HomePage> createState() => _HomeState();
}

class _HomeState extends State<HomePage> {
  bool showLocked = false;
  int tab = 0;
  String filter = 'All';
  final lastId = <dynamic, int>{};
  final lastGroup = <dynamic, int>{};
  final previews = <dynamic, (String, String)>{};
  final replied = <dynamic, DateTime>{};
  bool ready = false;

  Future<void> smartReply(dynamic u, String text) async {
    final last = replied[u['id']];
    if (last != null && DateTime.now().difference(last).inMinutes < 10) return;
    replied[u['id']] = DateTime.now();
    final t = text.toLowerCase();
    bool has(String words) => RegExp('\\b($words)\\b').hasMatch(t);
    final reply = has('good morning') ? 'Good morning! I will text you soon.'
        : has('good night') ? 'Good night! Talk tomorrow.'
        : has('thanks|thank you') ? "You're welcome!"
        : has('hi|hii|hello|hey') ? 'Hello! I will text you soon.'
        : has('busy|free') ? 'I am busy right now. I will reply soon.'
        : t.contains('?') ? 'I saw your question. I will answer soon.'
        : 'Got your message. I will reply soon.';
    await api.post('messages', {
      'to': u['id'], 'ttl': 0, 'clientId': 'auto${DateTime.now().microsecondsSinceEpoch}',
      'box': await api.seal({'type': 'text', 'text': '🤖 $reply', 'auto': true}, await api.chatKey(u['public_key'])),
    });
  }

  Future<void> logout() async {
    final choice = await showDialog<String>(context: context, builder: (c) => AlertDialog(
        title: const Text('Log out?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(c, 'add'), child: const Text('Add account')),
          FilledButton(onPressed: () => Navigator.pop(c, 'out'), child: const Text('Log out')),
        ]));
    if (!mounted) return;
    if (choice == 'add') addAccount();
    if (choice == 'out') {
      Api.accounts.remove(api);
      if (Api.accounts.isNotEmpty) {
        switchTo(Api.accounts.last);
        return;
      }
      Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const LoginPage()), (_) => false);
    }
  }

  void addAccount() =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => const LoginPage(adding: true)));

  void switchTo(Api other) => Navigator.of(context)
      .pushAndRemoveUntil(MaterialPageRoute(builder: (_) => HomePage(other)), (_) => false);

  List<Widget> accountTiles() => [
        for (final other in Api.accounts.where((a) => a != api))
          ListTile(leading: const Icon(Icons.switch_account), title: Text(other.name),
              subtitle: const Text('Tap to switch'), onTap: () => switchTo(other)),
        ListTile(leading: const Icon(Icons.person_add_alt_1), title: const Text('Add account'), onTap: addAccount),
      ];

  String? section; // open settings page
  static const sections = [
    (Icons.laptop, 'General', 'Auto reply'),
    (Icons.account_circle_outlined, 'Profile', 'Photo, banner, bio'),
    (Icons.key, 'Account', 'Recovery code'),
    (Icons.lock_outline, 'Privacy', 'Last seen, photo, read receipts'),
    (Icons.chat_outlined, 'Chats', 'Theme, wallpaper, stickers'),
    (Icons.notifications_none, 'Notifications', 'Messages, mute'),
    (Icons.shield_outlined, 'Security', 'Encryption, locked chats'),
    (Icons.help_outline, 'Help', 'About and privacy'),
  ];

  void openChat(dynamic u) {
    if (MediaQuery.sizeOf(context).width > 700) {
      setState(() {
        open = u;
        tab = 0;
      });
    } else {
      Navigator.push(context, MaterialPageRoute(builder: (_) => ChatPage(api, u)));
    }
  }
  List<dynamic> users = [];
  Map me = {};
  dynamic open;
  String query = '';
  final bio = TextEditingController();
  final auto = TextEditingController(text: templates.first);
  int synced = -1;
  late final io.Socket socket;
  Api get api => widget.api;

  @override
  void initState() {
    super.initState();
    // A second login to the same account replaces the first
    Api.accounts.removeWhere((a) => a != api && a.base == api.base && a.myId == api.myId);
    if (!Api.accounts.contains(api)) Api.accounts.add(api);
    Store.load(api.myId).then((_) {
      if (mounted) setState(() {});
    });
    socket = io.io(api.base, io.OptionBuilder().setTransports(['websocket'])
        .setAuth({'token': api.token}).enableForceNew().disableAutoConnect().build());
    socket.on('changed', (_) => load());
    socket.onConnect((_) => load());
    socket.connect();
    if (api.isNew) {
      api.isNew = false; // show the recovery code once, not after every switch
      WidgetsBinding.instance.addPostFrameCallback((_) => recovery());
    }
  }

  Future<void> recovery() => run(() async {
        final r = await api.post('recovery', {});
        if (!mounted) return;
        await showDialog(context: context, barrierDismissible: false, builder: (c) => AlertDialog(
              title: const Text('Save your recovery code'),
              content: SelectableText('${r['code']}\n\nIt is the only way to reset a forgotten password. It is shown once.'),
              actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('I saved it'))],
            ));
      });

  @override
  void dispose() {
    socket.dispose();
    bio.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() job) async {
    try {
      await job();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> load() => run(() async {
        final list = await api.get('users') as List<dynamic>;
        final mine = await api.get('me') as Map;
        if (!mounted) return;
        for (final m in await api.get('last') as List) {
          final u = list.where((u) => u['id'] == m['friend']).firstOrNull;
          if (u == null) continue;
          Map? data;
          try {
            if (m['box'] != null) data = await api.unseal(m['box'], await api.chatKey(u['public_key']));
          } catch (_) {}
          final text = m['deleted'] == true ? 'Message deleted' : m['view_once'] == true ? 'Photo or video'
              : data == null ? 'Attachment' : data['type'] == 'text' || data['type'] == 'sticker' ? '${data['text']}' : '${data['name'] ?? 'Voice message'}';
          final before = lastId[u['id']];
          lastId[u['id']] = m['id'];
          previews[u['id']] = (text, m['created_at']);
          if (!ready || m['sender_id'] == api.myId || m['id'] <= (before ?? 0) || Store.locked.contains(u['id'])) continue;
          if (Store.alerts && open?['id'] != u['id'] && !Store.muted.contains('${u['id']}') && mounted) {
            final body = Store.previews ? text : 'New message';
            if (!notify(u['username'], body, () {
              if (mounted) openChat(u);
            }, u['avatar'])) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${u['username']}: $body')));
            }
          }
          if (Store.smart && data?['type'] == 'text' && data?['auto'] != true) await smartReply(u, '${data!['text']}');
        }
        for (final g in await api.get('groups') as List) {
          final int last = g['last_id'] ?? 0;
          final before = lastGroup[g['id']];
          lastGroup[g['id']] = last;
          if (!ready || last <= (before ?? 0) || g['last_sender'] == api.myId || !Store.alerts || !mounted ||
              Store.openGroup == g['id'] || Store.muted.contains('g${g['id']}')) continue;
          if (!notify(g['name'], 'New group message', () {
            if (mounted) setState(() => tab = 3);
          }, g['photo'])) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('New message in ${g['name']}')));
          }
        }
        ready = true;
        if (!mounted) return;
        api.name = '${mine['username']}';
        setState(() {
          if (me.isEmpty) bio.text = mine['bio'];
          users = list;
          me = mine;
        });
        // Keep the auto reply encrypted for every current friend
        final count = list.where((u) => u['status'] == 'friends').length;
        if (mine['auto_self'] != null && count != synced) {
          if (synced == -1) {
            final own = await api.chatKey(mine['public_key']);
            auto.text = (await api.unseal(mine['auto_self'], own))['text'];
          }
          synced = count;
          await setAuto(true);
        }
      });

  Future<void> friend(dynamic u, String action) => run(() async {
        await api.post('friends/${u['id']}', {'action': action});
        await load();
      });

  Future<void> setAuto(bool on) async {
    final data = {'type': 'text', 'text': auto.text.trim()};
    final boxes = <String, String>{};
    for (final u in users.where((u) => on && u['status'] == 'friends')) {
      boxes['${u['id']}'] = await api.seal(data, await api.chatKey(u['public_key']));
    }
    await api.post('auto', {
      'self': on ? await api.seal(data, await api.chatKey(me['public_key'])) : null,
      'boxes': boxes,
    });
  }

  Future<void> save([Map change = const {}]) => run(() async {
        await api.post('me', {'bio': bio.text, 'avatar': me['avatar'], 'banner': me['banner'],
            'receipts': me['receipts'], 'show_online': me['show_online'], ...change});
        await load();
      });

  Widget face(dynamic u, [double r = 20]) => CircleAvatar(
        radius: r,
        backgroundColor: snap,
        backgroundImage: u['avatar'] == null ? null : MemoryImage(base64Decode(u['avatar'])),
        child: u['avatar'] == null ? Text('${u['username'] ?? '?'}'.substring(0, 1).toUpperCase()) : null,
      );

  Widget row(dynamic u) {
    final status = u['status'];
    return Material(
        color: open?['id'] == u['id'] ? Theme.of(context).colorScheme.secondaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: ListTile(
          minVerticalPadding: 14,
          leading: face(u, 24),
          title: Text(u['username'], maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: status == 'received'
              ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Wants to be your friend'),
                  Wrap(spacing: 8, children: [
                    FilledButton(onPressed: () => friend(u, 'accept'), child: const Text('Accept')),
                    TextButton(onPressed: () => friend(u, 'remove'), child: const Text('Reject')),
                  ]),
                ])
              : Text(status == 'friends' ? previews[u['id']]?.$1 ?? u['bio'] ?? '' : status == 'sent' ? 'Request sent' : '',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: status != 'friends' ? null : () => openChat(u),
          trailing: status == 'received' ? null : Row(mainAxisSize: MainAxisSize.min, children: [
            if (status == 'friends')
              Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                if (previews[u['id']] != null)
                  Text(day(previews[u['id']]!.$2) == 'Today'
                      ? TimeOfDay.fromDateTime(DateTime.parse(previews[u['id']]!.$2).toLocal()).format(context)
                      : day(previews[u['id']]!.$2), style: Theme.of(context).textTheme.labelSmall),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  if (Store.muted.contains('${u['id']}')) const Icon(Icons.notifications_off, size: 16),
                  if (u['pinned'] == true) const Icon(Icons.push_pin, size: 16),
                  if ((u['unread'] ?? 0) > 0) Badge(label: Text('${u['unread']}')),
                ]),
              ]),
            if (status == 'friends')
              PopupMenuButton<String>(
                onSelected: (v) => v == 'remove' ? friend(u, 'remove') : run(() async {
                  if (v == 'mute') {
                    await Store.flip('muted', Store.muted, '${u['id']}');
                    if (mounted) setState(() {});
                    return;
                  }
                  if (v == 'lock') {
                    if (await Store.unlock(context)) await Store.toggle(u['id']);
                    if (mounted) setState(() => open = null);
                    return;
                  }
                  if (v == 'delete' || v == 'clear') {
                    final yes = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
                        title: Text(v == 'delete' ? 'Delete this chat?' : 'Clear this chat?'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes')),
                        ]));
                    if (yes != true) return;
                  }
                  if (v == 'clear' || v == 'delete') {
                    await api.post('clear/${u['id']}', {'hide': v == 'delete'});
                    if (v == 'delete' && open?['id'] == u['id']) setState(() => open = null);
                    return load();
                  }
                  await api.post('prefs/${u['id']}', {
                    'pinned': v == 'pin' ? u['pinned'] != true : u['pinned'] == true,
                    'archived': v == 'archive' ? u['archived'] != true : u['archived'] == true,
                  });
                  await load();
                }),
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'pin', child: Text(u['pinned'] == true ? 'Unpin' : 'Pin')),
                  PopupMenuItem(value: 'archive', child: Text(u['archived'] == true ? 'Unarchive' : 'Archive')),
                  PopupMenuItem(value: 'mute', child: Text(Store.muted.contains('${u['id']}') ? 'Unmute notifications' : 'Mute notifications')),
                  PopupMenuItem(value: 'lock', child: Text(Store.locked.contains(u['id']) ? 'Unlock chat' : 'Lock chat')),
                  const PopupMenuItem(value: 'clear', child: Text('Clear chat')),
                  const PopupMenuItem(value: 'delete', child: Text('Delete chat')),
                  const PopupMenuItem(value: 'remove', child: Text('Remove friend')),
                ],
              ),
            if (status == 'blocked') TextButton(onPressed: () => friend(u, 'unblock'), child: const Text('Unblock')),
            if (status == 'none') TextButton(onPressed: () => friend(u, 'add'), child: const Text('Add friend')),
            if (status == 'sent') TextButton(onPressed: () => friend(u, 'remove'), child: const Text('Cancel')),
          ]),
        ),
    );
  }

  Future<void> pick(String field, double width) => run(() async {
        final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: width, imageQuality: 60);
        if (x != null) await save({field: base64Encode(await x.readAsBytes())});
      });

  Widget welcome() {
    Widget action(IconData icon, String label, int to) => Padding(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            IconButton.filledTonal(iconSize: 32, onPressed: () => setState(() => tab = to), icon: Icon(icon)),
            Text(label),
          ]),
        );
    return GlassScaffold(body: Center(child: SingleChildScrollView(child: Column(children: [
      const Logo(96),
      const SizedBox(height: 16),
      Text('Welcome, ${me['username'] ?? ''}', style: Theme.of(context).textTheme.headlineMedium),
      const Text('Private chats. No calls, no status, no time wasted.'),
      const SizedBox(height: 24),
      Wrap(alignment: WrapAlignment.center, children: [
        action(Icons.person_add, 'Add friend', 1),
        action(Icons.mark_email_unread, 'Requests', 2),
        action(Icons.bolt, 'Auto reply', 5),
      ]),
      const SizedBox(height: 24),
      const Text('🔒 End-to-end encrypted'),
    ]))));
  }

  Future<void> rename() async {
    final input = TextEditingController(text: me['username']);
    final name = await showDialog<String>(context: context, builder: (c) => AlertDialog(
        title: const Text('Username'),
        content: TextField(controller: input, maxLength: 20),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, input.text), child: const Text('Save')),
        ]));
    if (name == null) return;
    await run(() async {
      await api.post('username', {'username': name});
      api.name = name.trim().toLowerCase();
      await api.linkUsername();
      await load();
    });
  }

  Widget profile() => ListView(padding: const EdgeInsets.all(16), children: [
        if (me['banner'] != null)
          Image.memory(base64Decode(me['banner']), height: 140, width: double.infinity, fit: BoxFit.cover),
        TextButton(onPressed: () => pick('banner', 800), child: const Text('Change banner')),
        Center(child: face(me, 48)),
        TextButton(onPressed: () => pick('avatar', 256), child: const Text('Change photo')),
        ListTile(leading: const Icon(Icons.alternate_email), title: Text('${me['username'] ?? ''}'),
            subtitle: const Text('Username. Tap to change'), onTap: rename),
        TextField(controller: bio, maxLength: 160, decoration: const InputDecoration(labelText: 'Bio')),
        FilledButton(onPressed: () async {
          await save();
          if (me['auto_self'] != null) await run(() => setAuto(true));
        }, child: const Text('Save')),
        const Divider(),
        ...accountTiles(),
        TextButton.icon(onPressed: logout, icon: const Icon(Icons.logout, color: Colors.red),
            label: const Text('Log out', style: TextStyle(color: Colors.red))),
        if (me['stats'] != null)
          Glass(child: ListTile(
              title: const Text('Owner dashboard'),
              subtitle: Text('Accounts created: ${me['stats']['created']}\nActive in last 24 hours: ${me['stats']['active']}'))),
      ]);

  Widget settings() {
    if (section == null) {
      return ListView(padding: const EdgeInsets.all(12), children: [
        ListTile(leading: face(me, 30), title: Text('${me['username'] ?? ''}'), subtitle: Text('${me['bio'] ?? ''}'),
            onTap: () => setState(() => tab = 4)),
        ...accountTiles(),
        const Divider(),
        for (final (icon, name, about) in sections)
          ListTile(leading: Icon(icon), title: Text(name), subtitle: Text(about), minVerticalPadding: 14,
              onTap: () => setState(() => name == 'Profile' ? tab = 4 : section = name)),
        ListTile(
            leading: const Icon(Icons.logout, color: Colors.red),
            title: const Text('Log out', style: TextStyle(color: Colors.red)),
            onTap: logout),
      ]);
    }
    return ListView(padding: const EdgeInsets.all(12), children: [
      ListTile(leading: const Icon(Icons.arrow_back), title: Text(section!),
          onTap: () => setState(() => section = null)),
      Settings(section!, api, me, users, load),
      if (section == 'General') ...[
        SwitchListTile(title: const Text('Smart replies'), subtitle: const Text('Replies to common messages while ConnectX is open'),
            value: Store.smart,
            onChanged: (v) => run(() async {
                  if (v) await setAuto(false);
                  await Store.setSmart(v);
                  await load();
                })),
        TextField(controller: auto, maxLength: 500, maxLines: 2,
            decoration: const InputDecoration(labelText: 'Auto reply message')),
        SwitchListTile(title: const Text('Auto reply'), subtitle: const Text('Once per friend every 12 hours'),
            value: me['auto_self'] != null,
            onChanged: (v) => run(() async {
                  if (v) await Store.setSmart(false);
                  await setAuto(v);
                  await load();
                })),
      ],
      if (section == 'Account') FilledButton(onPressed: recovery, child: const Text('Get a new recovery code')),
      if (section == 'Privacy') ...[
        SwitchListTile(title: const Text('Show when I am online'), value: me['show_online'] != false,
            onChanged: (v) => save({'show_online': v})),
        SwitchListTile(title: const Text('Read receipts'), value: me['receipts'] != false,
            onChanged: (v) => save({'receipts': v})),
      ],
      if (section == 'Chats') ...[
        const ListTile(title: Text('Chat wallpaper')),
        Wrap(spacing: 12, alignment: WrapAlignment.center, children: [
          for (final c in Store.walls)
            InkWell(onTap: () async {
              await Store.setWall(c);
              if (mounted) setState(() {});
            }, child: CircleAvatar(backgroundColor: Colors.black26, child: CircleAvatar(radius: 18,
                backgroundColor: c, child: wall.value == c ? const Icon(Icons.check, color: teal) : null))),
        ]),
      ],
      if (section == 'Security')
        const ListTile(title: Text('End-to-end encryption'),
            subtitle: Text('Compare safety codes inside a chat. Locked chats use a PIN saved on this device.')),
      if (section == 'Help')
        const ListTile(title: Text('About ConnectX'),
            subtitle: Text('Private messaging with no calls, status or location sharing. Message contents are encrypted on your device.')),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    // Locked chats belong to the Chats page only: leaving it locks them again
    if (tab != 0 && showLocked) {
      showLocked = false;
      open = null;
    }
    final shown = users.where((u) => u['username'].contains(query) &&
        Store.locked.contains(u['id']) == (showLocked && tab == 0) &&
        (tab == 1 || tab > 2 || (tab == 0 ? u['status'] == 'friends' && u['hidden'] != true && switch (filter) {
          'Unread' => (u['unread'] ?? 0) > 0,
          'Pinned' => u['pinned'] == true,
          'Archived' => u['archived'] == true,
          _ => u['archived'] != true,
        } : ['sent', 'received'].contains(u['status'])))).toList();
    shown.sort((a, b) => (b['pinned'] == true ? 1 : 0) - (a['pinned'] == true ? 1 : 0));
    final pending = users.where((u) => u['status'] == 'received').length;
    final list = GlassScaffold(
      appBar: tab == 3 ? null : AppBar(title: Text(['ConnectX', 'People', 'Requests', 'Groups', 'Profile', 'Settings'][tab]), actions: [
        if (tab == 0) IconButton(
          icon: Icon(showLocked ? Icons.lock_open : Icons.lock),
          tooltip: showLocked ? 'Close locked chats' : 'Locked chats',
          onPressed: () async {
            if (!showLocked && !await Store.unlock(context)) return;
            if (mounted) {
              setState(() {
                showLocked = !showLocked;
                open = null;
              });
            }
          },
        ),
      ]),
      body: Column(children: [
        Expanded(child: tab == 3 ? GroupsPage(api, users.where((u) => u['status'] == 'friends').toList())
            : tab == 4 ? profile() : tab == 5 ? settings() : ListView(padding: const EdgeInsets.all(12), children: [
          TextField(onChanged: (v) => setState(() => query = v.toLowerCase()),
              decoration: const InputDecoration(hintText: 'Search', prefixIcon: Icon(Icons.search))),
          if (tab == 0) FilterRow(selected: filter, onSelected: (f) => setState(() => filter = f),
              onGroups: () => setState(() => tab = 3)),
          if (shown.isEmpty)
            Padding(padding: const EdgeInsets.all(24), child: Text(
                tab == 0 && filter == 'All' ? 'Add friends in People to start chatting' : 'Nothing here yet',
                textAlign: TextAlign.center)),
          for (final u in shown) row(u),
        ])),
        if (MediaQuery.sizeOf(context).width <= 700) NavigationBar(
            selectedIndex: tab >= 4 ? 4 : tab,
            onDestinationSelected: (i) => setState(() {
              tab = i == 4 ? 5 : i;
              section = null;
            }),
            destinations: [
          const NavigationDestination(icon: Icon(Icons.chat_outlined), label: 'Chats'),
          const NavigationDestination(icon: Icon(Icons.person_search), label: 'People'),
          NavigationDestination(label: 'Requests',
              icon: Badge(isLabelVisible: pending > 0, label: Text('$pending'), child: const Icon(Icons.person_add_alt))),
          const NavigationDestination(icon: Icon(Icons.groups_outlined), label: 'Groups'),
          const NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'Settings'),
        ]),
      ]),
    );
    if (MediaQuery.sizeOf(context).width <= 700) return list;
    return Row(children: [
      Material(color: Theme.of(context).colorScheme.surface, child: NavigationRail(
          selectedIndex: tab, labelType: NavigationRailLabelType.all,
          onDestinationSelected: (i) => setState(() {
            tab = i;
            section = null;
          }),
          destinations: [
            const NavigationRailDestination(icon: Icon(Icons.chat), label: Text('Chats')),
            const NavigationRailDestination(icon: Icon(Icons.people), label: Text('People')),
            NavigationRailDestination(label: const Text('Requests'),
                icon: Badge(isLabelVisible: pending > 0, label: Text('$pending'), child: const Icon(Icons.person_add))),
            const NavigationRailDestination(icon: Icon(Icons.groups_outlined), label: Text('Groups')),
            const NavigationRailDestination(icon: Icon(Icons.person), label: Text('Profile')),
            const NavigationRailDestination(icon: Icon(Icons.settings_outlined), label: Text('Settings')),
          ])),
      SizedBox(width: 340, child: list),
      Expanded(child: open == null
          ? welcome()
          : ChatPage(api, open, key: ValueKey(open['id']), onClose: () => setState(() => open = null))),
    ]);
  }
}
