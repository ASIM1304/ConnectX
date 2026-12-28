import 'package:flutter/material.dart';

/// A speech bubble holding an hourglass: messages that don't stay forever.
class Logo extends StatelessWidget {
  const Logo(this.size, {super.key});
  final double size;
  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _Logo());
}

class _Logo extends CustomPainter {
  @override
  void paint(Canvas c, Size s) {
    c.scale(s.width / 100);
    final teal = Paint()..color = const Color(0xFF0F766E);
    c.drawRRect(RRect.fromLTRBR(6, 8, 94, 80, const Radius.circular(28)), teal);
    c.drawPath(Path()..moveTo(20, 68)..lineTo(14, 96)..lineTo(48, 78)..close(), teal);
    c.drawPath(
        Path()..moveTo(34, 26)..lineTo(66, 26)..lineTo(34, 62)..lineTo(66, 62)..close(),
        Paint()..color = const Color(0xFFFBBF24));
  }

  @override
  bool shouldRepaint(_) => false;
}
