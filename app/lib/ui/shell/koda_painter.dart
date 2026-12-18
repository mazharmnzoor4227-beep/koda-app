import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'brand_glyph.g.dart';

/// The DSH Go whale bot mark, drawn from the original brand glyph paths
/// (`brand_glyph.g.dart`). Used across BrandMark and the Launch Intro.
/// The animated bot above the message box is the real pet sprite
/// (`pet_sprite.dart`, deepy-whale sheets) — not drawn here.
abstract final class KodaArt {
  static const kodaBlue = Color(0xFF4D6BFE);
  static const kodaBlueDark = Color(0xFF7A98FB);
  static const kodaCyan = Color(0xFF38BDF8);
  static const kodaMint = Color(0xFF34D399);
  static const kodaAmber = Color(0xFFF59E0B);
  static const kodaRed = Color(0xFFEF4444);
  static const obsidian = Color(0xFF0B0F19);

  /// Draws the whale glyph (or launcher tile) inside [size].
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
            const [Color(0xFF9AB0E8), Color(0xFF405AAD)],
          ),
      );
      _glyph(canvas, center, side / 108.0, dark: true, monoColor: monoColor ?? Colors.white);
      return;
    }
    _glyph(canvas, center, side / 72.0, dark: dark, monoColor: monoColor);
  }

  /// The whale bot with a gentle bob; [mood] only tints/speeds the bob.
  /// Kept for the launch intro and other static spots.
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
    final wake = wakeProgress.clamp(0.0, 1.0);
    final speed = switch (mood) {
      'thinking' || 'typing' || 'coding' => 3.0,
      'working' || 'building' || 'conducting' => 4.2,
      'sleeping' => 1.2,
      _ => 2.2,
    };
    final bob = mood == 'sleeping' ? 4.0 : math.sin(timeSec * speed) * 3.0;
    canvas.save();
    canvas.translate(0, bob * scale);
    _glyph(
      canvas,
      center,
      scale * (0.8 + 0.2 * wake),
      dark: dark,
      monoColor: monoColor,
      alpha: wake,
    );
    canvas.restore();
  }

  /// Glyph paths live in the launcher's 108 grid; centre them on [center]
  /// at [unit] logical pixels per grid unit.
  static void _glyph(
    Canvas canvas,
    Offset center,
    double unit, {
    required bool dark,
    Color? monoColor,
    double alpha = 1.0,
  }) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(unit, unit);
    canvas.translate(-BrandGlyph.centroid.dx, -BrandGlyph.centroid.dy);
    if (alpha < 1) {
      canvas.saveLayer(const Rect.fromLTRB(0, 0, 108, 108), Paint()..color = Color.fromRGBO(0, 0, 0, alpha));
    }
    if (monoColor != null) {
      final p = Paint()..color = monoColor;
      canvas.drawPath(BrandGlyph.body, p);
      canvas.drawPath(BrandGlyph.bubble, p);
    } else {
      canvas
        ..drawPath(BrandGlyph.body, Paint()..shader = dark ? BrandGlyph.tailDark : BrandGlyph.tailLight)
        ..drawPath(BrandGlyph.fin, Paint()..shader = dark ? BrandGlyph.finDark : BrandGlyph.finLight)
        ..drawPath(BrandGlyph.belly, Paint()..shader = dark ? BrandGlyph.bellyDark : BrandGlyph.bellyLight)
        ..drawPath(BrandGlyph.bubble, Paint()..shader = dark ? BrandGlyph.bubbleDark : BrandGlyph.bubbleLight);
    }
    if (alpha < 1) canvas.restore();
    canvas.restore();
  }
}
