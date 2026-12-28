import 'dart:math';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'theme.dart';

/// Moving ribbons of light on black.
class Aurora extends StatefulWidget {
  const Aurora({super.key, required this.child});
  final Widget child;
  @override
  State<Aurora> createState() => _AuroraState();
}

class _AuroraState extends State<Aurora> with SingleTickerProviderStateMixin {
  late final anim = AnimationController(vsync: this, duration: const Duration(seconds: 10))..repeat();
  @override
  void dispose() {
    anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: _Ribbons(anim)))),
        Positioned.fill(child: widget.child),
      ]);
}

class _Ribbons extends CustomPainter {
  _Ribbons(this.anim) : super(repaint: anim);
  final Animation<double> anim;

  @override
  void paint(Canvas c, Size s) {
    c.drawRect(Offset.zero & s, Paint()..color = Colors.black);
    final t = anim.value * 2 * pi, w = s.width, h = s.height;
    const sides = [
      [Color(0xFF00E5FF), Color(0xFF2979FF), Color(0xFF00E676)],
      [Color(0xFFFF1493), Color(0xFFD500F9), Color(0xFFFF4081)],
    ];
    for (var side = 0; side < 2; side++) {
      c.save();
      if (side == 1) {
        c.translate(w, 0);
        c.scale(-1, 1); // mirror for the right half
      }
      for (var i = 0; i < 18; i++) {
        final a = sin(t + i * .55 + side), b = cos(t + i * .35), y = h * (.12 + i * .045);
        final path = Path()
          ..moveTo(-20, y + a * h * .08)
          ..cubicTo(w * (.18 + b * .08), y - h * .28 * a, w * (.1 + a * .08), h * .5 + h * .3 * b,
              w * .36, h * .5 + (i - 9) * h * .012 + a * 20)
          ..cubicTo(w * (.24 + b * .05), h * (.65 + a * .12), w * .1, h * (.8 + b * .1),
              w * (.2 + a * .06), h + 20);
        final paint = Paint()
          ..style = PaintingStyle.stroke
          ..blendMode = BlendMode.plus
          ..color = sides[side][i % 3].withValues(alpha: .35)
          ..strokeWidth = i % 6 == 0 ? 10 : 1.4;
        if (i % 6 == 0) paint.maskFilter = const MaskFilter.blur(BlurStyle.normal, 10);
        c.drawPath(path, paint);
      }
      c.restore();
    }
  }

  @override
  bool shouldRepaint(_Ribbons old) => false;
}

/// Clear frosted card with a bright rim, tinted #F0F9F8.
class LiquidGlass extends StatelessWidget {
  const LiquidGlass({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
          child: Container(
            padding: const EdgeInsets.all(32),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: mint.withValues(alpha: .55), width: 1.4),
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                  colors: [mint.withValues(alpha: .24), mint.withValues(alpha: .06), mint.withValues(alpha: .14)]),
            ),
            child: Material(type: MaterialType.transparency, child: child),
          ),
        ),
      );
}
