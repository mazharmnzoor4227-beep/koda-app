import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Crisp, resolution-independent vector KODA Panda mark.
///
/// Renders in full-color palette when [color] is null, or a clean
/// single-tint silhouette with true cutout eye patches and nose when [color]
/// is provided (never collapsing into an opaque solid blob).
class PandaMark extends StatelessWidget {
  const PandaMark({super.key, this.size = 32, this.color});

  final double size;
  final Color? color;

  /// Paints the crisp vector KODA Panda mark into [size] on any [canvas].
  static void paintPanda(Canvas canvas, Size size, {required bool dark, Color? monoColor}) =>
      _PandaMarkPainter(dark: dark, monoColor: monoColor).paint(canvas, size);

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _PandaMarkPainter(dark: dark, monoColor: color),
      ),
    );
  }
}

class _PandaMarkPainter extends CustomPainter {
  const _PandaMarkPainter({required this.dark, this.monoColor});

  final bool dark;
  final Color? monoColor;

  @override
  void paint(Canvas canvas, Size size) {
    final s = math.min(size.width, size.height);
    if (s <= 0) return;
    canvas.save();
    canvas.translate((size.width - s) / 2, (size.height - s) / 2);
    canvas.scale(s / 100.0, s / 100.0);

    final mono = monoColor;
    if (mono != null) {
      _paintMono(canvas, mono);
    } else {
      _paintColor(canvas);
    }
    canvas.restore();
  }

  void _paintMono(Canvas canvas, Color color) {
    final ears = Path()
      ..addOval(Rect.fromCircle(center: const Offset(23.5, 26.5), radius: 13.5))
      ..addOval(Rect.fromCircle(center: const Offset(76.5, 26.5), radius: 13.5));
    final head = Path()..addOval(Rect.fromCenter(center: const Offset(50, 56), width: 72, height: 59));
    final outer = Path.combine(PathOperation.union, head, ears);

    final cutouts = Path()..fillType = PathFillType.evenOdd;
    cutouts.addPath(outer, Offset.zero);
    cutouts.addPath(_tiltedOval(const Offset(34.5, 53.5), 9.2, 11.8, -0.34), Offset.zero);
    cutouts.addPath(_tiltedOval(const Offset(65.5, 53.5), 9.2, 11.8, 0.34), Offset.zero);
    cutouts.addOval(Rect.fromCircle(center: const Offset(35.8, 51.5), radius: 3.4));
    cutouts.addOval(Rect.fromCircle(center: const Offset(64.2, 51.5), radius: 3.4));
    cutouts.addOval(Rect.fromCenter(center: const Offset(50, 66.5), width: 12.0, height: 7.8));

    canvas.drawPath(cutouts, Paint()..color = color);
  }

  void _paintColor(Canvas canvas) {
    const ink = Color(0xFF151922);
    const inkSoft = Color(0xFF232938);
    final furLight = dark ? const Color(0xFFF3F6FA) : const Color(0xFFFFFFFF);
    final furShade = dark ? const Color(0xFFDDE4EE) : const Color(0xFFE7EDF5);

    // Ears behind head
    final earPaint = Paint()..color = ink;
    canvas.drawCircle(const Offset(23.5, 26.5), 13.2, earPaint);
    canvas.drawCircle(const Offset(76.5, 26.5), 13.2, earPaint);
    final innerEarPaint = Paint()..color = inkSoft;
    canvas.drawCircle(const Offset(24.0, 27.0), 6.2, innerEarPaint);
    canvas.drawCircle(const Offset(76.0, 27.0), 6.2, innerEarPaint);

    // Chubby panda head with subtle radial depth + clean hairline border
    final headRect = Rect.fromCenter(center: const Offset(50, 56.5), width: 72, height: 59);
    final headPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.2, -0.35),
        radius: 0.95,
        colors: [furLight, furShade],
      ).createShader(headRect);
    canvas.drawOval(headRect, headPaint);

    canvas.drawOval(
      headRect,
      Paint()
        ..color = dark ? const Color(0x33FFFFFF) : const Color(0x1F0F172A)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );

    // Signature tilted eye patches
    final patchPaint = Paint()..color = ink;
    canvas.drawPath(_tiltedOval(const Offset(34.5, 53.5), 9.0, 11.6, -0.34), patchPaint);
    canvas.drawPath(_tiltedOval(const Offset(65.5, 53.5), 9.0, 11.6, 0.34), patchPaint);

    // Bright eyes with cool slate-cyan catchlight
    final sclera = Paint()..color = const Color(0xFFF8FAFC);
    canvas.drawCircle(const Offset(36.0, 51.6), 3.3, sclera);
    canvas.drawCircle(const Offset(64.0, 51.6), 3.3, sclera);
    final glint = Paint()..color = const Color(0xFF7DD3FC);
    canvas.drawCircle(const Offset(37.1, 50.4), 1.35, glint);
    canvas.drawCircle(const Offset(65.1, 50.4), 1.35, glint);

    // Sculpted nose & subtle calm smile
    final nosePath = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: const Offset(50, 64.5), width: 11.4, height: 7.2),
          const Radius.circular(3.6),
        ),
      );
    canvas.drawPath(nosePath, Paint()..color = ink);

    final mouthPaint = Paint()
      ..color = inkSoft
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.1
      ..strokeCap = StrokeCap.round;
    final mouth = Path()
      ..moveTo(50, 68.0)
      ..lineTo(50, 71.2)
      ..moveTo(43.2, 72.2)
      ..quadraticBezierTo(46.6, 75.2, 50, 71.2)
      ..quadraticBezierTo(53.4, 75.2, 56.8, 72.2);
    canvas.drawPath(mouth, mouthPaint);
  }

  static Path _tiltedOval(Offset center, double rx, double ry, double angleRad) {
    final matrix = Matrix4.identity()
      ..translateByDouble(center.dx, center.dy, 0, 1)
      ..rotateZ(angleRad);
    final oval = Path()..addOval(Rect.fromCenter(center: Offset.zero, width: rx * 2, height: ry * 2));
    return oval.transform(matrix.storage);
  }

  @override
  bool shouldRepaint(_PandaMarkPainter old) => old.dark != dark || old.monoColor != monoColor;
}
