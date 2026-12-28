import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'api.dart';
import 'notify.dart';
import 'store.dart';
import 'theme.dart';

class Settings extends StatefulWidget {
  const Settings(this.section, this.api, this.me, this.users, this.reload, {super.key});
  final String section;
  final Api api;
  final Map me;
  final List<dynamic> users;
  final Future<void> Function() reload;
  @override
  State<Settings> createState() => _SettingsState();
}

class _SettingsState extends State<Settings> {
  Future<dynamic>? devices;
  void warn(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Widget privacy(String title, String key) => ListTile(title: Text(title), trailing: DropdownButton<String>(
        value: widget.me[key] ?? 'contacts',
        items: const [
          DropdownMenuItem(value: 'everyone', child: Text('Everyone')),
          DropdownMenuItem(value: 'contacts', child: Text('My contacts')),
          DropdownMenuItem(value: 'nobody', child: Text('Nobody')),
        ],
        onChanged: (v) async {
          try {
            await widget.api.post('privacy', {'key': key, 'value': v});
            await widget.reload();
          } catch (e) {
            warn('$e');
          }
        },
      ));

  Future<void> photo() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
    final bytes = r?.files.single.bytes;
    if (bytes == null) return;
    if (bytes.length > 1500000) return warn('Choose a photo under 1.5 MB');
    await Store.setPhoto(bytes);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        if (widget.section == 'Security') ...[
          const ListTile(title: Text('Logged-in devices')),
          FutureBuilder(future: devices ??= widget.api.get('devices'), builder: (_, snap) => Column(children: [
            if (snap.hasError) const Text('Could not load devices'),
            for (final d in (snap.data as List?) ?? [])
              ListTile(leading: const Icon(Icons.devices),
                  title: Text(d['current'] == true ? 'This device' : 'Other login'),
                  subtitle: Text('${d['agent']}', maxLines: 2, overflow: TextOverflow.ellipsis),
                  trailing: d['current'] == true ? null : TextButton(child: const Text('Sign out'), onPressed: () async {
                    try {
                      await widget.api.delete('devices/${d['sid']}');
                      if (mounted) setState(() => devices = null);
                    } catch (e) {
                      warn('$e');
                    }
                  })),
          ])),
        ],
        if (widget.section == 'Privacy') ...[
        privacy('Who sees my photo and banner', 'photo_vis'),
        privacy('Who sees my bio', 'about_vis'),
        privacy('Who sees my last seen', 'seen_vis'),
        ],
        if (widget.section == 'Chats') ...[
        SwitchListTile(title: const Text('Dark theme'), value: dark.value,
            onChanged: (v) async {
              await Store.setDark(v);
              if (mounted) setState(() {});
            }),
        Wrap(spacing: 12, children: [
          for (final c in Store.accents)
            InkWell(onTap: () async {
              await Store.setAccent(c);
              if (mounted) setState(() {});
            }, child: CircleAvatar(backgroundColor: c,
                child: accent.value == c ? const Icon(Icons.check, color: Colors.white) : null)),
        ]),
        TextButton.icon(onPressed: photo, icon: const Icon(Icons.image), label: const Text('Photo wallpaper')),
        TextButton(onPressed: () => Store.setPhoto(null), child: const Text('Remove photo wallpaper')),
        ],
        if (widget.section == 'Notifications') ...[
        ListTile(leading: const Icon(Icons.notifications_active), title: const Text('Allow desktop notifications'),
            subtitle: const Text('Works on localhost or HTTPS while ConnectX is open'),
            onTap: () async => warn(await askNotify() ? 'Notifications allowed' : 'Not allowed by this browser or address')),
        SwitchListTile(title: const Text('New message alerts'), value: Store.alerts,
            onChanged: (v) async {
              await Store.setAlerts(v);
              if (mounted) setState(() {});
            }),
        SwitchListTile(title: const Text('Show message previews'), value: Store.previews,
            onChanged: (v) async {
              await Store.setPreviews(v);
              if (mounted) setState(() {});
            }),
        for (final u in widget.users.where((u) => u['status'] == 'friends'))
          SwitchListTile(title: Text('Mute ${u['username']}'), value: Store.muted.contains('${u['id']}'),
              onChanged: (_) async {
                await Store.flip('muted', Store.muted, '${u['id']}');
                if (mounted) setState(() {});
              }),
        ],
        if (widget.section == 'Chats') ...[
        const ListTile(title: Text('Sticker packs')),
        for (final name in Store.packs.keys)
          SwitchListTile(title: Text(name), subtitle: Text(Store.packs[name]!),
              value: !Store.removed.contains(name),
              onChanged: (_) async {
                await Store.flip('removed', Store.removed, name);
                if (mounted) setState(() {});
              }),
        ],
      ]);
}
