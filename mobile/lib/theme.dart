import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter/material.dart';

const mint = Color(0xFFF0F9F8), teal = Color(0xFF0F766E), snap = Color(0xFFFBBF24);

final dark = ValueNotifier<bool>(false);
final photoWall = ValueNotifier<Uint8List?>(null);
final wall = ValueNotifier<Color>(mint);
final accent = ValueNotifier<Color>(teal);

ThemeData appTheme() => ThemeData(
  colorScheme: ColorScheme.fromSeed(seedColor: accent.value, surface: dark.value ? const Color(0xFF0E1716) : mint,
      brightness: dark.value ? Brightness.dark : Brightness.light),
  appBarTheme: const AppBarTheme(backgroundColor: Colors.transparent, scrolledUnderElevation: 0),
  inputDecorationTheme: InputDecorationTheme(
    filled: true,
    fillColor: Colors.white.withValues(alpha: dark.value ? .08 : .6),
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
  ),
);

/// Frosted panel: blur, a light tint and a bright rim.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.child, this.radius = 24, this.tint = Colors.white,
      this.padding = const EdgeInsets.all(8)});
  final Widget child;
  final double radius;
  final Color tint;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: dark.value ? Colors.white24 : Colors.white, width: 1.2),
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                  colors: [for (final a in [.7, .35]) (dark.value ? Color.lerp(tint, Colors.black, .72)! : tint).withValues(alpha: a)]),
            ),
            child: Material(type: MaterialType.transparency,
                child: Padding(padding: padding, child: child)),
          ),
        ),
      );
}

/// Mint background with soft colour pools, so the glass has something to blur.
class GlassScaffold extends StatelessWidget {
  const GlassScaffold({super.key, this.appBar, required this.body});
  final PreferredSizeWidget? appBar;
  final Widget body;

  Widget pool(Color color, double size) => Container(width: size, height: size,
      decoration: BoxDecoration(shape: BoxShape.circle,
          gradient: RadialGradient(colors: [color.withValues(alpha: .35), color.withValues(alpha: 0)])));

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Color>(
        valueListenable: wall,
        builder: (_, w, child) => ColoredBox(
            color: dark.value ? Color.alphaBlend(w.withValues(alpha: .08), const Color(0xFF0E1716)) : w, child: child),
        child: Stack(children: [
          Positioned.fill(child: ValueListenableBuilder<Uint8List?>(valueListenable: photoWall,
              builder: (_, p, __) => p == null ? const SizedBox() : Image.memory(p, fit: BoxFit.cover,
                  color: dark.value ? Colors.black54 : null, colorBlendMode: BlendMode.darken))),
          Positioned(top: -80, left: -100, child: ValueListenableBuilder<Color>(
              valueListenable: accent, builder: (_, c, __) => pool(c, 420))),
          Positioned(bottom: -60, right: -90, child: pool(snap, 320)),
          Positioned.fill(child: Scaffold(backgroundColor: Colors.transparent, appBar: appBar, body: body)),
        ]),
      );
}
