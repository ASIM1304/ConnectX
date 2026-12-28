import 'package:flutter/material.dart';
import 'theme.dart';

/// Message bar: emoji, text, attach and camera, then one button for mic or send.
class Composer extends StatelessWidget {
  const Composer({super.key, required this.input, this.focus, this.recording = false, this.onChanged,
      required this.onEmoji, required this.onMenu, required this.onCamera, required this.onVoice, required this.onSend});
  final TextEditingController input;
  final FocusNode? focus;
  final bool recording;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String> onMenu;
  final VoidCallback onEmoji, onCamera, onVoice, onSend;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(8),
        child: ValueListenableBuilder<TextEditingValue>(
          valueListenable: input,
          child: TextField(controller: input, focusNode: focus, minLines: 1, maxLines: 5, onChanged: onChanged,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'Message', isDense: true,
                  contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12))),
          builder: (context, value, field) {
            final empty = value.text.trim().isEmpty;
            return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(child: Glass(radius: 28, padding: const EdgeInsets.all(4), child: IconButtonTheme(
                data: const IconButtonThemeData(style: ButtonStyle(visualDensity: VisualDensity.compact)),
                child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  IconButton(icon: const Icon(Icons.emoji_emotions_outlined), tooltip: 'Emoji', onPressed: onEmoji),
                  Expanded(child: field!),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.attach_file), tooltip: 'Attach', onSelected: onMenu,
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'file', child: Text('Document')),
                      PopupMenuItem(value: 'image', child: Text('Photo')),
                      PopupMenuItem(value: 'video', child: Text('Video')),
                      PopupMenuItem(value: 'sticker', child: Text('Sticker')),
                      PopupMenuItem(value: 'template', child: Text('Quick reply')),
                      PopupMenuItem(value: 'schedule', child: Text('Schedule message')),
                    ],
                  ),
                  if (empty) IconButton(icon: const Icon(Icons.camera_alt), tooltip: 'Camera', onPressed: onCamera),
                ]),
              ))),
              const SizedBox(width: 6),
              IconButton.filled(
                tooltip: recording ? 'Stop and send' : empty ? 'Voice message' : 'Send',
                onPressed: recording || empty ? onVoice : onSend,
                icon: Icon(recording ? Icons.stop : empty ? Icons.mic : Icons.send),
              ),
            ]);
          },
        ),
      );
}
