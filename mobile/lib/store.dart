import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'theme.dart';

/// Wallpaper, locked chats and PIN, saved on this device for each account.
class Store {
  static const walls = [mint, Color(0xFFF3EEFA), Color(0xFFFFF1E8), Color(0xFFEAF3FF), Color(0xFFEFF5E6)];
  static Set<int> locked = {};
  static int? openGroup;
  static Set<String> muted = {}, removed = {};
  static bool alerts = true, previews = true, smart = false;

  static Future<void> setSmart(bool v) async {
    smart = v;
    (await SharedPreferences.getInstance()).setBool('smart$user', v);
  }

  static Future<void> setPreviews(bool v) async {
    previews = v;
    (await SharedPreferences.getInstance()).setBool('previews$user', v);
  }
  static const accents = [teal, Color(0xFF6D28D9), Color(0xFFBE185D), Color(0xFF1D4ED8), Color(0xFFC2410C)];
  static const packs = {'Smiles': '😂 😍 😭 😎 🥳 🤗', 'Wishes': '🎉 🎂 💐 🙏 ❤️ 🌙', 'Animals': '🐱 🐶 🐼 🦁 🐸 🦋'};

  static Future<void> setDark(bool v) async {
    dark.value = v;
    (await SharedPreferences.getInstance()).setBool('dark$user', v);
  }

  static Future<void> setAccent(Color c) async {
    accent.value = c;
    (await SharedPreferences.getInstance()).setInt('accent$user', c.toARGB32());
  }

  static Future<void> setPhoto(Uint8List? bytes) async {
    photoWall.value = bytes;
    final p = await SharedPreferences.getInstance();
    bytes == null ? await p.remove('photo$user') : await p.setString('photo$user', base64Encode(bytes));
  }

  static Future<void> setAlerts(bool v) async {
    alerts = v;
    (await SharedPreferences.getInstance()).setBool('alerts$user', v);
  }

  static Future<void> flip(String name, Set<String> set, String value) async {
    set.contains(value) ? set.remove(value) : set.add(value);
    (await SharedPreferences.getInstance()).setStringList('$name$user', set.toList());
  }
  static String user = '';

  static Future<void> load(Object id) async {
    user = '$id';
    final p = await SharedPreferences.getInstance();
    locked = (p.getStringList('locked$user') ?? []).map(int.parse).toSet();
    dark.value = p.getBool('dark$user') ?? false;
    accent.value = Color(p.getInt('accent$user') ?? teal.toARGB32());
    final photo = p.getString('photo$user');
    photoWall.value = photo == null ? null : base64Decode(photo);
    alerts = p.getBool('alerts$user') ?? true;
    previews = p.getBool('previews$user') ?? true;
    smart = p.getBool('smart$user') ?? false;
    muted = (p.getStringList('muted$user') ?? []).toSet();
    removed = (p.getStringList('removed$user') ?? []).toSet();
    wall.value = Color(p.getInt('wall$user') ?? mint.toARGB32());
  }

  static Future<void> setWall(Color c) async {
    wall.value = c;
    (await SharedPreferences.getInstance()).setInt('wall$user', c.toARGB32());
  }

  static Future<void> toggle(int id) async {
    locked.contains(id) ? locked.remove(id) : locked.add(id);
    (await SharedPreferences.getInstance()).setStringList('locked$user', [for (final i in locked) '$i']);
  }

  /// Asks for the PIN, or creates one the first time. True if it is correct.
  static Future<bool> unlock(BuildContext context) async {
    final p = await SharedPreferences.getInstance();
    final saved = p.getString('pin$user');
    if (!context.mounted) return false;
    final input = TextEditingController();
    final pin = await showDialog<String>(context: context, builder: (c) => AlertDialog(
        title: Text(saved == null ? 'Create a chat PIN' : 'Enter your chat PIN'),
        content: TextField(controller: input, autofocus: true, obscureText: true, maxLength: 8,
            keyboardType: TextInputType.number, onSubmitted: (v) => Navigator.pop(c, v),
            decoration: const InputDecoration(hintText: 'At least 4 digits')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, input.text), child: const Text('OK')),
        ]));
    if (pin == null) return false;
    final hash = base64Encode((await Sha256().hash(utf8.encode('$user:$pin'))).bytes);
    final ok = saved == null ? pin.length >= 4 : hash == saved;
    if (ok && saved == null) await p.setString('pin$user', hash);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(saved == null ? 'Use at least 4 digits' : 'Wrong PIN')));
    }
    return ok;
  }
}
