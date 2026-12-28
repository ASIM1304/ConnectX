import 'dart:js_interop';
import 'package:web/web.dart' as web;

Future<bool> askNotify() async {
  try {
    return (await web.Notification.requestPermission().toDart).toDart == 'granted';
  } catch (_) {
    return false;
  }
}

bool notify(String title, String body, void Function() onTap, [String? avatar]) {
  try {
    if (web.Notification.permission != 'granted') return false;
    final n = web.Notification(title, web.NotificationOptions(body: body, tag: title, icon: avatar == null ? '' : 'data:image/jpeg;base64,$avatar'));
    n.onclick = ((web.Event _) {
      web.window.focus();
      onTap();
      n.close();
    }).toJS;
    return true;
  } catch (_) {
    return false;
  }
}

bool openAdmin(String url) {
  web.window.location.assign(url);
  return true;
}
