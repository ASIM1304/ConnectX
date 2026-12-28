import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:audioplayers/audioplayers.dart';
import 'package:record/record.dart';
import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import 'package:video_player/video_player.dart';
import 'api.dart';
import 'camera.dart';
import 'composer.dart';
import 'extras.dart';
import 'theme.dart';
import 'store.dart';

const maxBytes = 5 * 1024 * 1024, maxMedia = 25 * 1024 * 1024;
const templates = [
  'Hello, thank you for your message. I will reply soon.',
  'I am in a meeting. I will get back to you.',
  'Your request is received. We will update you shortly.',
  'Please share the document.',
  'Thank you for your business!',
];
const timers = {0: 'Off', -1: 'When chat is closed', 30: '30 seconds', 60: '1 minute', 300: '5 minutes', 3600: '1 hour', 86400: '1 day', 604800: '7 days'};
bool get isPhone => !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

class ChatPage extends StatefulWidget {
  const ChatPage(this.api, this.other, {super.key, this.onClose});
  final VoidCallback? onClose;
  final Api api;
  final dynamic other;
  @override
  State<ChatPage> createState() => _ChatState();
}

class _ChatState extends State<ChatPage> {
  bool info = false;
  Map friend = {};
  final input = TextEditingController();
  List<dynamic> messages = [];
  final plain = <int, Map>{};
  SecretKey? key;
  final recorder = AudioRecorder();
  final player = AudioPlayer();
  bool recording = false, online = false, typing = false;
  Timer? typingOff;
  int ttl = -1;
  late final io.Socket socket;
  late final Timer clock;
  Api get api => widget.api;
  int get friendId => widget.other['id'];
  final anchors = <int, GlobalKey>{};
  final picked = <int>{}; // selected for forwarding
  bool deep = false; // older messages loaded
  int? replyId, flash;
  Timer? draftTimer;
  bool restored = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) inputFocus.requestFocus();
    });
    restore();
    Outbox.load(api).then((_) {
      if (mounted) setState(() {});
    });
    socket = io.io(api.base, io.OptionBuilder().setTransports(['websocket'])
        .setAuth({'token': api.token}).enableForceNew().disableAutoConnect().build());
    socket.onConnect((_) {
      socket.emit('chat', widget.other['id']);
      load();
    });
    socket.on('changed', (_) => load());
    socket.on('typing', (id) {
      if (id != widget.other['id'] || !mounted) return;
      setState(() => typing = true);
      typingOff?.cancel();
      typingOff = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => typing = false);
      });
    });
    socket.connect();
    clock = Timer.periodic(const Duration(seconds: 1), (t) {
      if (t.tick % 5 == 0) presence();
      if (messages.any(expired)) setState(() {
        for (final m in messages.where(expired)) {
          plain.remove(m['id']);
        }
        messages.removeWhere(expired);
      });
    });
  }

  bool expired(dynamic m) =>
      m['expires_at'] != null && DateTime.parse(m['expires_at']).isBefore(DateTime.now());

  void warn(Object e) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
  }

  Future<void> presence() async {
    try {
      final list = await api.get('users') as List;
      final u = list.firstWhere((x) => x['id'] == widget.other['id']);
      if (mounted) {
        setState(() {
          friend = u;
          online = u['online'] == true;
        });
      }
    } catch (_) {}
  }

  Future<void> load() async {
    presence();
    try {
      key ??= await api.chatKey(widget.other['public_key']);
      ttl = (await api.get('timer/${widget.other['id']}'))['ttl'];
      final list = await api.get('messages/${widget.other['id']}${deep ? '?deep=1' : ''}');
      for (final m in list) {
        if (m['deleted'] == true) plain.remove(m['id']);
        if (m['box'] == null) continue;
        try {
          plain[m['id']] = await api.unseal(m['box'], key!);
        } catch (_) {
          plain[m['id']] = {'type': 'text', 'text': 'Cannot decrypt this message'};
        }
      }
      if (firstUnread == null && unread > 0) {
        final incoming = [for (final m in list) if (m['sender_id'] != api.myId) m['id'] as int];
        if (incoming.isNotEmpty) firstUnread = incoming[incoming.length > unread ? incoming.length - unread : 0];
      }
      if (mounted) setState(() => messages = list);
    } catch (e) {
      warn(e);
    }
  }

  Future<bool> send(Map data, {bool once = false}) async {
    try {
      key ??= await api.chatKey(widget.other['public_key']);
      await Outbox.load(api);
      final item = <String, dynamic>{
        'to': friendId, 'box': await api.seal(data, key!),
        'clientId': '${DateTime.now().microsecondsSinceEpoch}', 'ttl': ttl, 'viewOnce': once,
      };
      Outbox.of(api).add(item);
      await Outbox.save(api);
      return await deliver(item);
    } catch (e) {
      warn(e);
      return false;
    }
  }

  // A retry uses the same clientId, so the server never stores it twice
  Future<bool> deliver(Map<String, dynamic> item) async {
    item['failed'] = false;
    if (mounted) setState(() {});
    try {
      await api.post('messages', {...item}..remove('failed')).timeout(const Duration(seconds: 90));
      Outbox.of(api).remove(item);
      await Outbox.save(api);
      if (mounted) {
        setState(() {});
        load();
      }
      return true;
    } catch (e) {
      item['failed'] = true;
      if (mounted) setState(() {});
      warn(e);
      return false;
    }
  }

  Widget waiting(Map<String, dynamic> item) {
    final failed = item['failed'] == true;
    return Align(alignment: Alignment.centerRight, child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: ListTile(
        dense: true,
        leading: Icon(failed ? Icons.error_outline : Icons.schedule, color: failed ? Colors.red : null),
        title: FutureBuilder<Map>(
            future: api.unseal(item['box'], key!),
            builder: (_, s) => Text('${s.data?['text'] ?? s.data?['name'] ?? 'Message'}',
                maxLines: 2, overflow: TextOverflow.ellipsis)),
        subtitle: Text(failed ? 'Not sent. Tap to retry' : 'Sending…'),
        onTap: failed ? () => deliver(item) : null,
        trailing: failed ? IconButton(icon: const Icon(Icons.close), tooltip: 'Discard', onPressed: () async {
          setState(() => Outbox.of(api).remove(item));
          await Outbox.save(api);
        }) : null,
      ),
    ));
  }

  Future<void> restore() async {
    try {
      key ??= await api.chatKey(widget.other['public_key']);
      final draft = await Drafts.read(api, friendId, key!);
      if (!mounted) return;
      if (draft != null && input.text.isEmpty) {
        input.text = '${draft['text'] ?? ''}';
        input.selection = TextSelection.collapsed(offset: input.text.length);
        setState(() {
          replyTo = draft['reply'];
          replyId = draft['replyId'];
        });
      }
      restored = true;
      input.addListener(keepDraft);
    } catch (_) {}
  }

  void keepDraft() {
    draftTimer?.cancel();
    draftTimer = Timer(const Duration(milliseconds: 400), saveDraft);
  }

  void saveDraft() {
    if (restored && key != null) Drafts.write(api, friendId, key!, input.text, replyTo, replyId);
  }

  // Scroll to a message and highlight it
  Future<void> jump(int id) async {
    if (!messages.any((m) => m['id'] == id) && !deep) {
      deep = true;
      await load();
    }
    if (!mounted) return;
    if (!messages.any((m) => m['id'] == id)) return warn('That message is no longer here');
    setState(() {
      find = null;
      flash = id;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = anchors[id]?.currentContext;
      if (target != null && target.mounted) {
        Scrollable.ensureVisible(target, alignment: 0.5, duration: const Duration(milliseconds: 300));
      }
    });
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted && flash == id) setState(() => flash = null);
    });
  }

  Future<void> mark(String kind, dynamic m, bool on) async {
    try {
      await api.post('$kind/${m['id']}', {'on': on});
      await load();
    } catch (e) {
      warn(e);
    }
  }

  Future<void> forward() async {
    try {
      final friends = (await api.get('users') as List)
          .where((u) => u['status'] == 'friends' && !Store.locked.contains(u['id'])).toList();
      if (!mounted) return;
      final to = await showDialog<dynamic>(context: context, builder: (c) => SimpleDialog(
          title: const Text('Forward to'),
          children: [
            for (final u in friends)
              SimpleDialogOption(onPressed: () => Navigator.pop(c, u), child: Text('${u['username']}')),
          ]));
      if (to == null) return;
      final theirKey = await api.chatKey(to['public_key']);
      final int timer = (await api.get('timer/${to['id']}'))['ttl'];
      var sent = 0, skipped = 0;
      for (final m in messages.where((m) => picked.contains(m['id'])).toList()) {
        if (m['view_once'] == true || m['deleted'] == true) {
          skipped++;
          continue;
        }
        final data = plain[m['id']] ?? await api.unseal((await api.get('files/${m['id']}'))['box'], key!);
        // Only the content goes on: not the quote or who wrote it
        final copy = {...data, 'forwarded': true}..remove('reply')..remove('replyId')..remove('auto');
        await api.post('messages', {
          'to': to['id'], 'box': await api.seal(copy, theirKey), 'ttl': timer,
          'clientId': 'fwd${DateTime.now().microsecondsSinceEpoch}', 'viewOnce': false,
        });
        sent++;
      }
      if (!mounted) return;
      setState(picked.clear);
      warn('Forwarded $sent to ${to['username']}${skipped > 0 ? '. $skipped could not be forwarded' : ''}');
    } catch (e) {
      warn(e);
    }
  }

  Future<void> schedule() async {
    final text = input.text.trim();
    if (text.isEmpty || text.length > 4000) return warn('Type the message first, then schedule it');
    final at = await pickWhen(context);
    if (at == null || !mounted) return;
    try {
      key ??= await api.chatKey(widget.other['public_key']);
      await api.post('scheduled', {
        'to': friendId, 'ttl': ttl, 'at': at.toUtc().toIso8601String(),
        'clientId': 'sch${DateTime.now().microsecondsSinceEpoch}',
        'box': await api.seal({'type': 'text', 'text': text, if (replyTo != null) 'reply': replyTo,
            if (replyId != null) 'replyId': replyId}, key!),
      });
      if (!mounted) return;
      setState(() {
        replyTo = null;
        replyId = null;
      });
      input.clear();
      warn('Scheduled. See it under ⋮, Scheduled messages');
    } catch (e) {
      warn(e);
    }
  }

  Future<void> menu(String choice) async {
    if (choice == 'lock') return lockChat();
    if (choice == 'code') return safetyCode();
    key ??= await api.chatKey(widget.other['public_key']);
    if (!mounted) return;
    final id = await Navigator.of(context, rootNavigator: true).push<int>(MaterialPageRoute(
        builder: (_) => choice == 'scheduled'
            ? ScheduledPage(api, friendId, key!)
            : MarkedPage(api, friendId, key!, pinned: choice == 'pinned')));
    if (id != null && mounted) await jump(id);
  }

  Future<void> attach(String type, [ImageSource from = ImageSource.gallery]) async {
    String name;
    Uint8List bytes;
    if (type == 'file') {
      final r = await FilePicker.platform.pickFiles(withData: true,
          type: FileType.custom, allowedExtensions: ['pdf', 'doc', 'docx', 'txt']);
      if (r == null) return;
      name = r.files.first.name;
      bytes = r.files.first.bytes!;
    } else {
      final picker = ImagePicker();
      final x = type == 'video'
          ? await picker.pickVideo(source: from, maxDuration: const Duration(seconds: 30))
          : await picker.pickImage(source: from, imageQuality: 70, maxWidth: 1600);
      if (x == null) return;
      if (type == 'video') {
        final limit = from == ImageSource.camera ? 30 : 120;
        final probe = kIsWeb
            ? VideoPlayerController.networkUrl(Uri.parse(x.path))
            : VideoPlayerController.file(File(x.path));
        try {
          await probe.initialize();
          if (probe.value.duration.inSeconds > limit) return warn('Video limit is $limit seconds');
        } catch (_) {
          return warn('Could not read the video length');
        } finally {
          probe.dispose();
        }
      }
      name = x.name;
      bytes = await x.readAsBytes();
    }
    final max = type == 'video' ? maxMedia : maxBytes;
    if (bytes.length > max) return warn('This file is over ${max ~/ (1024 * 1024)} MB');
    await send({'type': type, 'name': name, 'data': base64Encode(bytes)}, once: type != 'file');
  }

  Future<void> shoot() async {
    final shot = await Navigator.of(context, rootNavigator: true)
        .push<(String, XFile)>(MaterialPageRoute(builder: (_) => const CameraPage()));
    if (shot == null || !mounted) return;
    final (type, x) = shot;
    final bytes = await x.readAsBytes();
    if (bytes.length > (type == 'video' ? maxMedia : maxBytes)) return warn('File is too large');
    if (!mounted) return;
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
          title: Text('Send $type as view once?'),
          content: type == 'image' ? Image.memory(bytes, height: 240) : const Icon(Icons.videocam, size: 64),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Discard')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Send')),
          ],
        ));
    if (ok != true) return;
    await send({'type': type, 'name': type, 'data': base64Encode(bytes),
        'mime': x.mimeType ?? (type == 'image' ? 'image/jpeg' : kIsWeb ? 'video/webm' : 'video/mp4')}, once: true);
  }

  Future<void> tap(dynamic m) async {
    if (m['deleted'] == true || plain[m['id']]?['type'] == 'sticker') return;
    try {
      if (m['view_once']) {
        if (m['sender_id'] == api.myId || m['opened']) return;
        final r = await api.post('open/${m['id']}', {});
        final data = await api.unseal(r['box'], key!);
        if (mounted) {
          await Navigator.of(context, rootNavigator: true)
              .push(MaterialPageRoute(builder: (_) => Viewer(data)));
        }
      } else {
        final data = plain[m['id']] ??
            await api.unseal((await api.get('files/${m['id']}'))['box'], key!);
        if (data['type'] == 'audio') {
          final bytes = base64Decode(data['data']);
          if (kIsWeb) {
            await player.play(UrlSource(Uri.dataFromBytes(bytes, mimeType: data['mime']).toString()));
          } else {
            final f = File('${(await getTemporaryDirectory()).path}/voice.m4a');
            await f.writeAsBytes(bytes);
            await player.play(DeviceFileSource(f.path));
          }
        } else if (data['type'] == 'file') {
          await FilePicker.platform.saveFile(
              fileName: data['name'], bytes: base64Decode(data['data']));
        } else if (data['type'] != 'text') {
          warn('Old photos and videos can no longer be opened');
        }
      }
    } catch (e) {
      warn(e);
    }
  }

  bool startsDay(dynamic m) {
    final i = messages.indexOf(m);
    return i == 0 || day(messages[i - 1]['created_at']) != day(m['created_at']);
  }

  String label(dynamic m) {
    if (m['deleted'] == true) return '🚫 This message was deleted';
    if (m['view_once']) return m['opened'] ? 'Viewed' : 'View once photo or video';
    final d = plain[m['id']];
    if (d == null) return 'Attachment (tap to open)';
    if (d['type'] == 'audio') return '🎤 Voice message (tap to play)';
    return d['type'] == 'text' || d['type'] == 'sticker' ? d['text'] : '📄 ${d['name']}';
  }

  Future<void> remove(dynamic m) async {
    final old = plain[m['id']];
    final mine = m['sender_id'] == api.myId;
    final gone = m['deleted'] == true;
    final isText = mine && old != null && old['type'] == 'text';
    final edit = TextEditingController(text: isText ? old['text'] : '');
    final yes = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
        title: const Text('Message'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          if (!gone) Wrap(children: [
            for (final e in ['👍', '❤️', '😂', '😮', '😢', '🙏'])
              IconButton(onPressed: () async {
                Navigator.pop(c, false);
                try {
                  await api.post('react/${m['id']}', {'emoji': e});
                  await load();
                } catch (x) {
                  warn(x);
                }
              }, icon: Text(e, style: const TextStyle(fontSize: 22))),
          ]),
          if (isText) TextField(controller: edit, maxLength: 4000, minLines: 1, maxLines: 4),
          if (!gone && !m['view_once']) ...[
            TextButton.icon(icon: const Icon(Icons.forward), label: const Text('Forward or select'), onPressed: () {
              Navigator.pop(c, false);
              setState(() => picked.add(m['id']));
            }),
            TextButton.icon(icon: const Icon(Icons.push_pin_outlined),
                label: Text(m['pinned'] == true ? 'Unpin' : 'Pin'), onPressed: () {
              Navigator.pop(c, false);
              mark('pin', m, m['pinned'] != true);
            }),
            TextButton.icon(icon: const Icon(Icons.bookmark_border),
                label: Text(m['starred'] == true ? 'Remove bookmark' : 'Bookmark'), onPressed: () {
              Navigator.pop(c, false);
              mark('star', m, m['starred'] != true);
            }),
          ],
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          if (isText)
            TextButton(onPressed: () async {
              Navigator.pop(c, false);
              final text = edit.text.trim();
              if (text.isEmpty) return;
              try {
                await api.put('messages/${m['id']}', {'box': await api.seal({...old, 'text': text}, key!)});
                await load();
              } catch (e) {
                warn(e);
              }
            }, child: const Text('Save edit')),
          if (!gone) TextButton(onPressed: () {
            Navigator.pop(c, false);
            setState(() {
              replyTo = label(m);
              replyId = m['id'];
            });
            keepDraft();
            inputFocus.requestFocus();
          }, child: const Text('Reply')),
          TextButton(onPressed: () async {
            Navigator.pop(c, false);
            try {
              await api.post('hide/${m['id']}', {});
              await load();
            } catch (e) {
              warn(e);
            }
          }, child: const Text('Delete for me')),
          if (mine && !gone)
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete for everyone')),
        ]));
    if (yes != true) return;
    try {
      await api.delete('messages/${m['id']}');
      plain.remove(m['id']);
      await load();
    } catch (e) {
      warn(e);
    }
  }

  Future<void> setTimer(int v) async {
    try {
      await api.post('timer/${widget.other['id']}', {'ttl': v});
      if (mounted) setState(() => ttl = v);
    } catch (e) {
      warn(e);
    }
  }

  void profile() {
    if (MediaQuery.sizeOf(context).width > 1000) {
      setState(() => info = !info);
    } else {
      showModalBottomSheet(context: context, isScrollControlled: true, useSafeArea: true,
          builder: (_) => contactInfo());
    }
  }

  Future<void> clear(bool hide) async {
    try {
      await api.post('clear/${widget.other['id']}', {'hide': hide});
      plain.clear();
      if (!mounted) return;
      if (MediaQuery.sizeOf(context).width <= 1000) Navigator.pop(context);
      if (hide) {
        widget.onClose != null ? widget.onClose!() : Navigator.pop(context);
      } else {
        await load();
      }
    } catch (e) {
      warn(e);
    }
  }

  Future<void> report() async {
    final text = TextEditingController();
    var category = 'Other';
    final complaint = await showDialog<String>(context: context, builder: (c) => StatefulBuilder(builder: (c, set) => AlertDialog(
        title: const Text('Block and report'),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButton<String>(value: category, isExpanded: true, onChanged: (v) => set(() => category = v!), items: [
            for (final x in ['Spam', 'Harassment', 'Impersonation', 'Fake account', 'Scam or suspicious link', 'Abusive profile', 'Other'])
              DropdownMenuItem(value: x, child: Text(x)),
          ]),
          TextField(controller: text, maxLength: 1000, minLines: 3, maxLines: 6,
              decoration: const InputDecoration(hintText: 'Write your complaint for the admin')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, text.text.trim()), child: const Text('Send and block')),
        ])));
    if (complaint == null || complaint.isEmpty) return;
    try {
      await api.post('report/${widget.other['id']}', {'text': complaint, 'category': category});
      await api.post('friends/${widget.other['id']}', {'action': 'block'});
      warn('Complaint sent and contact blocked');
    } catch (e) {
      warn(e);
    }
  }

  Widget contactInfo() {
    final u = friend.isEmpty ? widget.other : friend;
    final docs = messages.where((m) => plain[m['id']]?['type'] == 'file').toList();
    return ListView(padding: const EdgeInsets.all(20), children: [
      if (u['banner'] != null) Image.memory(base64Decode(u['banner']), height: 120, fit: BoxFit.cover),
      const SizedBox(height: 12),
      Center(child: CircleAvatar(radius: 64, backgroundColor: snap,
          backgroundImage: u['avatar'] == null ? null : MemoryImage(base64Decode(u['avatar'])))),
      const SizedBox(height: 12),
      Text('@${u['username']}', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall),
      Text(online ? 'Online' : 'Offline', textAlign: TextAlign.center),
      const Divider(height: 32),
      ListTile(leading: const Icon(Icons.info_outline), title: const Text('Bio'), subtitle: Text(u['bio'] ?? '')),
      const ListTile(leading: Icon(Icons.photo_library), title: Text('Photos and videos'),
          subtitle: Text('View once, so none are kept here')),
      ExpansionTile(leading: const Icon(Icons.mic), title: const Text('Voice messages'), children: [
        for (final m in messages.where((m) => plain[m['id']]?['type'] == 'audio'))
          ListTile(leading: const Icon(Icons.play_arrow), title: Text(day(m['created_at'])), onTap: () => tap(m)),
      ]),
      ExpansionTile(leading: const Icon(Icons.link), title: const Text('Links'), children: [
        for (final m in messages.where((m) => plain[m['id']]?['type'] == 'text' && '${plain[m['id']]!['text']}'.contains('http')))
          ListTile(title: SelectableText('${plain[m['id']]!['text']}')),
      ]),
      ExpansionTile(leading: const Icon(Icons.description), title: Text('Documents (${docs.length})'), children: [
        for (final m in docs) ListTile(title: Text(plain[m['id']]!['name']), onTap: () => tap(m)),
      ]),
      ListTile(leading: const Icon(Icons.timer), title: const Text('Disappearing messages'),
          subtitle: Text(timers[ttl] ?? 'Off'),
          trailing: PopupMenuButton<int>(onSelected: setTimer, itemBuilder: (_) => [
            for (final t in timers.entries) PopupMenuItem(value: t.key, child: Text(t.value))])),
      ListTile(leading: const Icon(Icons.lock), title: const Text('Encryption'),
          subtitle: const Text('Tap to compare safety codes'), onTap: safetyCode),
      ListTile(leading: const Icon(Icons.report, color: Colors.red),
          title: const Text('Block and report', style: TextStyle(color: Colors.red)), onTap: report),
      ListTile(leading: const Icon(Icons.cleaning_services), title: const Text('Clear chat'), onTap: () => clear(false)),
      ListTile(leading: const Icon(Icons.delete, color: Colors.red), title: const Text('Delete chat'), onTap: () => clear(true)),
      ListTile(leading: const Icon(Icons.block, color: Colors.red),
          title: const Text('Block contact', style: TextStyle(color: Colors.red)),
          onTap: () async {
            try {
              await api.post('friends/${widget.other['id']}', {'action': 'block'});
              if (!mounted) return;
              if (MediaQuery.sizeOf(context).width <= 1000) Navigator.pop(context);
              widget.onClose != null ? widget.onClose!() : Navigator.pop(context);
            } catch (e) {
              warn(e);
            }
          }),
    ]);
  }

  // Tap once to record, tap again to send. No time limit.
  Future<void> voice() async {
    try {
      if (!recording) {
        if (!await recorder.hasPermission()) return warn('Allow the microphone');
        final aac = await recorder.isEncoderSupported(AudioEncoder.aacLc);
        final path = kIsWeb ? '' : '${(await getTemporaryDirectory()).path}/note.m4a';
        await recorder.start(
            RecordConfig(encoder: aac ? AudioEncoder.aacLc : AudioEncoder.opus, bitRate: 32000), path: path);
        if (mounted) setState(() => recording = true);
      } else {
        final path = await recorder.stop();
        if (mounted) setState(() => recording = false);
        if (path == null) return;
        final bytes = await XFile(path).readAsBytes();
        if (bytes.length > maxMedia) return warn('Recording is over 25 MB');
        final aac = await recorder.isEncoderSupported(AudioEncoder.aacLc);
        await send({'type': 'audio', 'name': 'voice', 'mime': aac ? 'audio/mp4' : 'audio/webm',
            'data': base64Encode(bytes)});
      }
    } catch (e) {
      warn(e);
    }
  }

  String time(dynamic m) =>
      TimeOfDay.fromDateTime(DateTime.parse(m['created_at']).toLocal()).format(context);

  Future<void> safetyCode() async {
    final mine = base64Encode((await api.keys.extractPublicKey()).bytes);
    final both = [mine, widget.other['public_key'] as String]..sort();
    final h = await Sha256().hash(utf8.encode(both.join()));
    final code = h.bytes.take(12).map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
    if (!mounted) return;
    showDialog(context: context, builder: (_) => AlertDialog(
        title: const Text('Safety code'),
        content: Text('$code\n\nIf your friend sees the same code, your chat is private.')));
  }

  @override
  void dispose() {
    // Also runs when the back button is pressed
    api.post('leave/${widget.other['id']}', {}).catchError((_) => null);
    draftTimer?.cancel();
    saveDraft(); // before the text box is disposed
    recorder.dispose();
    player.dispose();
    typingOff?.cancel();
    clock.cancel();
    socket.dispose();
    input.dispose();
    inputFocus.dispose();
    super.dispose();
  }

  late final inputFocus = FocusNode(onKeyEvent: (_, e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.enter ||
        HardwareKeyboard.instance.isShiftPressed) return KeyEventResult.ignored;
    sendText();
    return KeyEventResult.handled;
  });

  void addEmoji(String e) {
    final s = input.selection, t = input.text;
    final a = s.isValid ? s.start : t.length, b = s.isValid ? s.end : t.length;
    input.value = TextEditingValue(text: t.replaceRange(a, b, e),
        selection: TextSelection.collapsed(offset: a + e.length));
  }

  void emojis() => showModalBottomSheet(context: context, builder: (c) => SizedBox(height: 260,
      child: GridView.extent(maxCrossAxisExtent: 52, children: [
        for (final e in '😀 😂 🤣 😊 😍 😘 😎 🤔 😴 😢 😭 😡 🥳 🤝 👍 👎 👏 🙏 💪 👋 ❤️ 💔 🔥 ✨ 🎉 🎂 🌹 ☕ 🍕 ⚽ 📚 ✅'.split(' '))
          InkWell(onTap: () => addEmoji(e), child: Center(child: Text(e, style: const TextStyle(fontSize: 28)))),
      ])));

  void quickReplies() => showModalBottomSheet(context: context, builder: (c) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        for (final t in templates) ListTile(title: Text(t), onTap: () {
          Navigator.pop(c);
          input.text = t;
        }),
      ])));

  String? replyTo;
  late int unread = widget.other['unread'] ?? 0;
  int? firstUnread;
  String? find; // null while search is closed

  Future<void> lockChat() async {
    if (!await Store.unlock(context)) return;
    await Store.toggle(widget.other['id']);
    if (!mounted) return;
    setState(() {});
    warn(Store.locked.contains(widget.other['id']) ? 'Chat locked. Open it with the lock button on your chat list.' : 'Chat unlocked');
  }

  void stickers() => showModalBottomSheet(context: context, builder: (c) => SizedBox(height: 260,
      child: GridView.extent(maxCrossAxisExtent: 96, children: [
        for (final e in [for (final p in Store.packs.entries) if (!Store.removed.contains(p.key)) ...p.value.split(' ')])
          InkWell(onTap: () {
            Navigator.pop(c);
            send({'type': 'sticker', 'text': e});
          }, child: Center(child: Text(e, style: const TextStyle(fontSize: 56)))),
      ])));

  Future<void> sendText() async {
    final text = input.text.trim();
    if (text.isEmpty || text.length > 4000) return;
    final quoted = replyTo, quotedId = replyId;
    setState(() {
      replyTo = null;
      replyId = null;
    });
    input.clear();
    inputFocus.requestFocus();
    // If it fails it stays in the chat with a retry button
    await send({'type': 'text', 'text': text, if (quoted != null) 'reply': quoted, if (quotedId != null) 'replyId': quotedId});
  }

  @override
  Widget build(BuildContext context) {
    final chat = GlassScaffold(
      appBar: AppBar(titleSpacing: 0, leading: widget.onClose == null ? null : BackButton(onPressed: widget.onClose),
          title: InkWell(onTap: profile, child: Row(children: [
        CircleAvatar(radius: 18, backgroundColor: snap,
            backgroundImage: widget.other['avatar'] == null ? null : MemoryImage(base64Decode(widget.other['avatar'])),
            child: widget.other['avatar'] == null ? Text('${widget.other['username']}'[0].toUpperCase()) : null),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.other['username'], overflow: TextOverflow.ellipsis),
          Text(typing ? 'typing…' : online ? '🟢 online' : 'offline', style: Theme.of(context).textTheme.labelSmall),
        ])),
      ])), actions: picked.isNotEmpty ? [
        IconButton(icon: const Icon(Icons.forward), tooltip: 'Forward ${picked.length}', onPressed: forward),
        IconButton(icon: const Icon(Icons.close), tooltip: 'Cancel selection', onPressed: () => setState(picked.clear)),
      ] : [
        IconButton(icon: Icon(find == null ? Icons.search : Icons.search_off), tooltip: 'Search messages',
            onPressed: () => setState(() => find = find == null ? '' : null)),
        PopupMenuButton<String>(
          onSelected: menu,
          itemBuilder: (_) => [
            PopupMenuItem(value: 'lock', child: Text(Store.locked.contains(widget.other['id']) ? 'Unlock chat' : 'Lock chat')),
            const PopupMenuItem(value: 'pinned', child: Text('Pinned messages')),
            const PopupMenuItem(value: 'starred', child: Text('Bookmarked messages')),
            const PopupMenuItem(value: 'scheduled', child: Text('Scheduled messages')),
            const PopupMenuItem(value: 'code', child: Text('Safety code')),
          ],
        ),
      ]),
      body: SafeArea(child: Column(children: [
        PopupMenuButton<int>(
          onSelected: (v) => setTimer(v),
          itemBuilder: (_) => [for (final t in timers.entries) PopupMenuItem(value: t.key, child: Text(t.value))],
          child: Chip(avatar: const Icon(Icons.timer, size: 18), label: Text('Disappearing messages: ${timers[ttl]}  ▾')),
        ),
        if (find != null)
          Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: TextField(autofocus: true,
              onChanged: (v) => setState(() => find = v.toLowerCase()),
              decoration: const InputDecoration(hintText: 'Search this chat', prefixIcon: Icon(Icons.search)))),
        Expanded(child: SingleChildScrollView(reverse: true, padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
          for (final m in messages.reversed.where((m) => find == null || label(m).toLowerCase().contains(find!))) ...[
            Align(
              key: anchors.putIfAbsent(m['id'], () => GlobalKey()),
              alignment: m['sender_id'] == api.myId ? Alignment.centerRight : Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: Glass(
                    radius: 20,
                    padding: EdgeInsets.zero,
                    tint: picked.contains(m['id']) || flash == m['id'] ? Colors.amber : m['view_once'] ? snap : m['sender_id'] == api.myId ? const Color(0xFF99E2D6) : Colors.white,
                    child: InkWell(
                      onTap: () => picked.isEmpty
                          ? tap(m)
                          : setState(() => picked.contains(m['id']) ? picked.remove(m['id']) : picked.add(m['id'])),
                      onLongPress: () => remove(m),
                      onSecondaryTap: () => remove(m),
                      child: Padding(padding: const EdgeInsets.all(12), child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (plain[m['id']]?['forwarded'] == true)
                            Text('↪ Forwarded', style: Theme.of(context).textTheme.labelSmall),
                          if (plain[m['id']]?['reply'] != null)
                            GestureDetector(
                                onTap: () {
                                  final int? original = plain[m['id']]?['replyId'];
                                  if (original != null) jump(original);
                                },
                                child: Container(padding: const EdgeInsets.only(left: 8), decoration: const BoxDecoration(
                                    border: Border(left: BorderSide(color: teal, width: 3))),
                                    child: Text(plain[m['id']]!['reply'], maxLines: 2, overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context).textTheme.bodySmall))),
                          if (m['reaction'] != null) Text(m['reaction']),
                          Text(label(m), style: plain[m['id']]?['type'] == 'sticker' ? const TextStyle(fontSize: 56) : null),
                          if (m['sender_id'] == api.myId)
                            Icon(m['read'] == true || m['delivered'] == true ? Icons.done_all : Icons.done,
                                size: 16, color: m['read'] == true ? Colors.blue : Colors.grey),
                          Text('${m['pinned'] == true ? '📌 ' : ''}${m['starred'] == true ? '🔖 ' : ''}${m['edited'] == true && m['deleted'] != true ? 'edited  ' : ''}${time(m)}${m['expires_at'] != null ? '  ⏳' : ''}',
                              style: Theme.of(context).textTheme.labelSmall),
                        ],
                      )),
                    ),
                  ),
                ),
              ),
            ),
            if (m['id'] == firstUnread) const Center(child: Chip(label: Text('Unread messages'))),
            if (startsDay(m)) Center(child: Chip(label: Text(day(m['created_at'])))),
          ],
        ].reversed.followedBy([
          if (key != null)
            for (final item in Outbox.of(api).where((i) => i['to'] == friendId)) waiting(item),
        ]).toList()))),
        if (replyTo != null)
          ListTile(dense: true, leading: const Icon(Icons.reply),
              title: Text(replyTo!, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(icon: const Icon(Icons.close), onPressed: () {
                setState(() {
                  replyTo = null;
                  replyId = null;
                });
                keepDraft();
              })),
        Composer(input: input, focus: inputFocus, recording: recording,
            onChanged: (_) => socket.emit('typing', widget.other['id']),
            onEmoji: emojis, onCamera: shoot, onVoice: voice, onSend: sendText,
            onMenu: (v) => v == 'schedule' ? schedule() : v == 'sticker' ? stickers() : v == 'template' ? quickReplies() : attach(v)),
      ])),
    );
    if (!info || MediaQuery.sizeOf(context).width <= 1000) return chat;
    return Row(children: [
      Expanded(child: chat),
      SizedBox(width: 340, child: Material(color: Theme.of(context).colorScheme.surface, child: Column(children: [
        ListTile(leading: CloseButton(onPressed: () => setState(() => info = false)),
            title: const Text('Contact info')),
        Expanded(child: contactInfo()),
      ]))),
    ]);
  }
}

class Viewer extends StatefulWidget {
  const Viewer(this.data, {super.key});
  final Map data;
  @override
  State<Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<Viewer> {
  VideoPlayerController? video;
  File? temp;

  @override
  void initState() {
    super.initState();
    if (widget.data['type'] == 'video') play();
  }

  Future<void> play() async {
    if (kIsWeb) {
      video = VideoPlayerController.networkUrl(
          Uri.dataFromBytes(base64Decode(widget.data['data']), mimeType: widget.data['mime'] ?? 'video/mp4'));
    } else {
      final dir = await getTemporaryDirectory();
      temp = File('${dir.path}/once.mp4');
      await temp!.writeAsBytes(base64Decode(widget.data['data']));
      video = VideoPlayerController.file(temp!);
    }
    await video!.initialize();
    await video!.play();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    video?.dispose();
    if (temp?.existsSync() ?? false) temp!.deleteSync();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Media')),
        body: Center(
          child: widget.data['type'] == 'image'
              ? Image.memory(base64Decode(widget.data['data']))
              : video?.value.isInitialized == true
                  ? AspectRatio(aspectRatio: video!.value.aspectRatio, child: VideoPlayer(video!))
                  : const CircularProgressIndicator(),
        ),
      );
}

String day(String iso) {
  final d = DateTime.parse(iso).toLocal(), now = DateTime.now();
  final days = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(d.year, d.month, d.day)).inDays;
  return days == 0 ? 'Today' : days == 1 ? 'Yesterday' : '${d.day}/${d.month}/${d.year}';
}
