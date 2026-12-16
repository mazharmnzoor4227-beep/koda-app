import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// KODA geometric "K" monogram renderer (white + electric blue on obsidian).
/// Used across BrandMark, Launch Intro, Chat Activity Indicator, and Chat-Box Pet.
/// No mascot: the mark is a sharp geometric K inside a subtle blue ring; the
/// ring pulses while the agent is actively working.
abstract final class KodaArt {
  static const kodaBlue = Color(0xFF3B82F6);
  static const kodaBlueDark = Color(0xFF60A5FA);
  static const kodaCyan = Color(0xFF38BDF8);
  static const kodaMint = Color(0xFF34D399);
  static const kodaAmber = Color(0xFFF59E0B);
  static const kodaRed = Color(0xFFEF4444);
  static const obsidian = Color(0xFF0B0F19);

  /// Draws the static KODA brand emblem (or launcher tile) inside [size].
  static void drawMark(
    Canvas canvas,
    Size size, {
    required bool dark,
    bool tile = false,
    Color? monoColor,
  }) {
    final side = math.min(size.width, size.height);
    final center = Offset(size.width / 2, size.height / 2);

    if (tile) {
      final tileRect = Rect.fromCenter(center: center, width: side, height: side);
      final tileRRect = RRect.fromRectAndRadius(tileRect, Radius.circular(side * 0.24));
      canvas.drawRRect(
        tileRRect,
        Paint()
          ..shader = ui.Gradient.linear(
            tileRect.topLeft,
            tileRect.bottomRight,
            const [Color(0xFF111827), obsidian],
          ),
      );
      canvas.drawRRect(
        tileRRect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1.0, side * 0.02)
          ..color = kodaBlue.withValues(alpha: 0.45),
      );
      drawBot(canvas, center, side / 118.0, timeSec: 0.0, mood: 'idle', dark: true, monoColor: monoColor);
      return;
    }

    drawBot(canvas, center, side / 96.0, timeSec: 0.0, mood: 'idle', dark: dark, monoColor: monoColor);
  }

  /// The geometric K with its activity ring. [mood] only changes the ring:
  /// idle/sleeping stay quiet, working moods pulse, error/notification tint it.
  static void drawBot(
    Canvas canvas,
    Offset center,
    double scale, {
    required double timeSec,
    required String mood,
    bool dark = true,
    double wakeProgress = 1.0,
    Color? monoColor,
  }) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(scale, scale);

    if (monoColor != null) {
      _drawK(canvas, stem: monoColor, arm: monoColor, leg: monoColor);
      canvas.restore();
      return;
    }

    final wake = wakeProgress.clamp(0.0, 1.0);
    final active = mood != 'idle' && mood != 'sleeping' && mood != 'waking';
    final ringColor = switch (mood) {
      'error' => kodaRed,
      'notification' || 'attention' => kodaAmber,
      'sleeping' => const Color(0xFF475569),
      _ => kodaBlue,
    };

    // Dark glass badge.
    final badge = RRect.fromRectAndRadius(const Rect.fromLTWH(-42, -42, 84, 84), const Radius.circular(24));
    canvas.drawRRect(
      badge,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(-42, -42),
          const Offset(42, 42),
          dark ? const [Color(0xFF131B2E), obsidian] : const [Color(0xFF1E293B), Color(0xFF0F172A)],
        ),
    );

    // Subtle blue ring; pulses while the agent works.
    final pulse = active ? 0.55 + 0.45 * math.sin(timeSec * 4.2) : 0.0;
    canvas.drawRRect(
      badge.deflate(1.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..color = ringColor.withValues(alpha: (0.35 + 0.55 * pulse) * wake),
    );
    if (active) {
      canvas.drawRRect(
        badge.inflate(3 + 3 * pulse),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = ringColor.withValues(alpha: 0.28 * (1 - pulse) * wake),
      );
    }

    final dim = mood == 'sleeping' ? 0.55 : 1.0;
    _drawK(
      canvas,
      stem: Colors.white.withValues(alpha: dim * wake),
      arm: Colors.white.withValues(alpha: dim * wake),
      leg: kodaBlue.withValues(alpha: dim * wake),
    );
    canvas.restore();
  }

  /// Sharp geometric K in a 96-unit box centred on the origin:
  /// white stem + upper arm, electric-blue lower leg.
  static void _drawK(Canvas canvas, {required Color stem, required Color arm, required Color leg}) {
    // Stem.
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(-24, -30, 13, 60), const Radius.circular(2.5)),
      Paint()..color = stem,
    );
    // Upper arm: diagonal bar from the stem's waist up to the right.
    final armPath = Path()
      ..moveTo(-7, -6)
      ..lineTo(13, -30)
      ..lineTo(27, -30)
      ..lineTo(3, -1)
      ..close();
    canvas.drawPath(armPath, Paint()..color = arm);
    // Lower leg: diagonal bar from the waist down to the right.
    final legPath = Path()
      ..moveTo(-4, 2)
      ..lineTo(7, 2)
      ..lineTo(28, 30)
      ..lineTo(13, 30)
      ..close();
    canvas.drawPath(legPath, Paint()..color = leg);
  }
}
