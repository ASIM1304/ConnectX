import 'dart:async';
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Returns ('image' or 'video', file). Video stops by itself at 30 seconds.
class CameraPage extends StatefulWidget {
  const CameraPage({super.key});
  @override
  State<CameraPage> createState() => _CameraState();
}

class _CameraState extends State<CameraPage> {
  CameraController? camera;
  Timer? timer;
  int seconds = 0;
  bool recording = false;
  String error = '';

  @override
  void initState() {
    super.initState();
    open();
  }

  Future<void> open() async {
    try {
      final c = CameraController((await availableCameras()).first, ResolutionPreset.medium);
      await c.initialize();
      if (!mounted) return await c.dispose();
      setState(() => camera = c);
    } catch (e) {
      if (mounted) setState(() => error = 'Camera not available. Use http://localhost:5000 and allow the camera.\n$e');
    }
  }

  Future<void> photo() async {
    final x = await camera!.takePicture();
    if (mounted) Navigator.pop(context, ('image', x));
  }

  Future<void> video() async {
    if (!recording) {
      await camera!.startVideoRecording();
      setState(() => recording = true);
      timer = Timer.periodic(const Duration(seconds: 1), (_) {
        setState(() => seconds++);
        if (seconds >= 30) video();
      });
    } else {
      timer?.cancel();
      recording = false;
      final x = await camera!.stopVideoRecording();
      if (mounted) Navigator.pop(context, ('video', x));
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    camera?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(recording ? 'Recording $seconds / 30 s' : 'Camera')),
        body: Center(child: camera == null
            ? (error.isEmpty ? const CircularProgressIndicator() : Text(error, textAlign: TextAlign.center))
            : SizedBox.expand(child: FittedBox(fit: BoxFit.cover, clipBehavior: Clip.hardEdge,
                child: SizedBox(height: 1000,
                    width: 1000 * (!kIsWeb && MediaQuery.orientationOf(context) == Orientation.portrait
                        ? 1 / camera!.value.aspectRatio : camera!.value.aspectRatio),
                    child: CameraPreview(camera!))))),
        bottomNavigationBar: camera == null ? null : SafeArea(
          child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            IconButton.filled(iconSize: 36, onPressed: recording ? null : photo, icon: const Icon(Icons.camera_alt)),
            IconButton.filled(iconSize: 36, onPressed: video, color: recording ? Colors.red : null,
                icon: Icon(recording ? Icons.stop : Icons.videocam)),
          ]),
        ),
      );
}
