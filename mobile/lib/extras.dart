import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api.dart';

/// Unsent text of each chat, encrypted with that chat's key before it is saved.
class Drafts {
  static String _name(Api api, int friend) => 'draft${api.myId}_$friend';

  static Future<Map?> read(Api api, int friend, SecretKey key) async {
    final saved = (await SharedPreferences.getInstance()).getString(_name(api, friend));
    if (saved == null) return null;
    try {
      return await api.unseal(saved, key);
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(Api api, int friend, SecretKey key, String text, String? reply, int? replyId) async {
    final p = await SharedPreferences.getInstance();
    if (text.trim().isEmpty && reply == null) {
      await p.remove(_name(api, friend));
    } else {
      await p.setString(_name(api, friend), await api.seal({'text': text, 'reply': reply, 'replyId': replyId}, key));
    }
  }
}

/// Messages not yet accepted by the server. They are already encrypted.
class Outbox {
  static final _all = <int, List<Map<String, dynamic>>>{};

  static final _loaded = <int>{};

  static List<Map<String, dynamic>> of(Api api) => _all[api.myId] ??= [];

  static Future<void> load(Api api) async {
    if (_loaded.contains(api.myId)) return;
    final saved = (await SharedPreferences.getInstance()).getString('outbox${api.myId}');
    if (!_loaded.add(api.myId) || saved == null) return;
    of(api).insertAll(0, [
      for (final m in jsonDecode(saved) as List) {...Map<String, dynamic>.from(m), 'failed': true},
    ]);
  }

  // Large files stay in memory only: browsers have little storage
  static Future<void> save(Api api) async => (await SharedPreferences.getInstance()).setString(
      'outbox${api.myId}', jsonEncode([for (final m in of(api)) if ('${m['box']}'.length < 100000) m]));
}

/// Date and time picker. Null if cancelled.
Future<DateTime?> pickWhen(BuildContext context, [DateTime? from]) async {
  final now = DateTime.now();
  final start = from != null && from.isAfter(now) ? from : now.add(const Duration(minutes: 5));
  final date = await showDatePicker(context: context, initialDate: start,
      firstDate: DateTime(now.year, now.month, now.day), lastDate: now.add(const Duration(days: 365)));
  if (date == null || !context.mounted) return null;
  final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(start));
  if (time == null) return null;
  return DateTime(date.year, date.month, date.day, time.hour, time.minute);
}

String stamp(BuildContext context, String iso) {
  final d = DateTime.parse(iso).toLocal();
  return '${d.day}/${d.month}/${d.year}  ${TimeOfDay.fromDateTime(d).format(context)}';
}

String _words(Map? data) => data == null ? 'Attachment'
    : data['type'] == 'text' || data['type'] == 'sticker' ? '${data['text']}' : '${data['name'] ?? 'Voice message'}';

Future<Map?> _open(Api api, dynamic box, SecretKey key) async {
  if (box == null) return null;
  try {
    return await api.unseal(box, key);
  } catch (_) {
    return null;
  }
}

/// Pinned or bookmarked messages of one chat. Returns the id to jump to.
class MarkedPage extends StatelessWidget {
  const MarkedPage(this.api, this.friend, this.secret, {super.key, required this.pinned});
  final Api api;
  final int friend;
  final SecretKey secret;
  final bool pinned;

  Future<List<(int, String, String)>> load() async => [
        for (final m in await api.get('marked/$friend') as List)
          if (m[pinned ? 'pinned' : 'starred'] == true)
            (m['id'] as int, _words(await _open(api, m['box'], secret)), '${m['created_at']}'),
      ];

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(pinned ? 'Pinned messages' : 'Bookmarked messages')),
        body: FutureBuilder(future: load(), builder: (context, s) {
          if (s.hasError) return Center(child: Text('${s.error}'));
          if (!s.hasData) return const Center(child: CircularProgressIndicator());
          if (s.data!.isEmpty) return const Center(child: Text('Nothing here yet'));
          return ListView(children: [
            for (final (id, text, at) in s.data!)
              ListTile(title: Text(text, maxLines: 3, overflow: TextOverflow.ellipsis),
                  subtitle: Text(stamp(context, at)), onTap: () => Navigator.pop(context, id)),
          ]);
        }),
      );
}

/// Waiting scheduled messages of one chat: edit or cancel.
class ScheduledPage extends StatefulWidget {
  const ScheduledPage(this.api, this.friend, this.secret, {super.key});
  final Api api;
  final int friend;
  final SecretKey secret;
  @override
  State<ScheduledPage> createState() => _ScheduledState();
}

class _ScheduledState extends State<ScheduledPage> {
  List<(Map, Map?)>? items;

  @override
  void initState() {
    super.initState();
    load();
  }

  void warn(Object e) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
  }

  Future<void> load() async {
    try {
      final list = <(Map, Map?)>[
        for (final m in await widget.api.get('scheduled/${widget.friend}') as List)
          (m as Map, await _open(widget.api, m['box'], widget.secret)),
      ];
      if (mounted) setState(() => items = list);
    } catch (e) {
      warn(e);
    }
  }

  Future<void> edit(Map m, Map? data) async {
    final input = TextEditingController(text: '${data?['text'] ?? ''}');
    final text = await showDialog<String>(context: context, builder: (c) => AlertDialog(
          title: const Text('Edit scheduled message'),
          content: TextField(controller: input, maxLength: 4000, minLines: 1, maxLines: 5),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, input.text.trim()), child: const Text('Choose time')),
          ],
        ));
    if (text == null || text.isEmpty || !mounted) return;
    final at = await pickWhen(context, DateTime.parse(m['send_at']).toLocal());
    if (at == null) return;
    try {
      await widget.api.put('scheduled/${m['id']}',
          {'box': await widget.api.seal({...?data, 'type': 'text', 'text': text}, widget.secret), 'at': at.toUtc().toIso8601String()});
    } catch (e) {
      warn(e);
    }
    await load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Scheduled messages')),
        body: items == null
            ? const Center(child: CircularProgressIndicator())
            : items!.isEmpty
                ? const Center(child: Text('Nothing scheduled'))
                : ListView(children: [
                    for (final (m, data) in items!)
                      ListTile(
                        title: Text(_words(data), maxLines: 3, overflow: TextOverflow.ellipsis),
                        subtitle: Text('Sends ${stamp(context, m['send_at'])}'),
                        onTap: () => edit(m, data),
                        trailing: IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Cancel message',
                            onPressed: () async {
                              try {
                                await widget.api.delete('scheduled/${m['id']}');
                              } catch (e) {
                                warn(e);
                              }
                              await load();
                            }),
                      ),
                  ]),
      );
}
