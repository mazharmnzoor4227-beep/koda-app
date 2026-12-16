import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Shared KODA Titanium OLED Bot vector/canvas renderer.
/// Used across BrandMark, Launch Intro, Chat Activity Indicator, and Chat-Box Pet.
abstract final class KodaArt {
  static const kodaBlue = Color(0xFF4D6BFE);
  static const kodaBlueDark = Color(0xFF7A98FB);
  static const kodaCyan = Color(0xFF38BDF8);
  static const kodaMint = Color(0xFF34D399);
  static const kodaAmber = Color(0xFFF59E0B);
  static const kodaRed = Color(0xFFEF4444);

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
      final bgPaint = Paint()
        ..shader = ui.Gradient.linear(
          tileRect.topLeft,
          tileRect.bottomRight,
          const [Color(0xFF141824), Color(0xFF090B10)],
        );
      canvas.drawRRect(tileRRect, bgPaint);
      canvas.drawRRect(
        tileRRect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1.0, side * 0.025)
          ..color = Colors.white.withValues(alpha: 0.14),
      );
      drawBot(
        canvas,
        center,
        side / 118.0,
        timeSec: 0.0,
        mood: 'idle',
        dark: true,
        monoColor: monoColor,
      );
      return;
    }

    drawBot(
      canvas,
      center,
      side / 96.0,
      timeSec: 0.0,
      mood: 'idle',
      dark: dark,
      monoColor: monoColor,
    );
  }

  /// Draws the expressive, action-reactive KODA Titanium OLED Bot.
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
      final p = Paint()..color = monoColor;
      final body = RRect.fromRectAndRadius(const Rect.fromLTWH(-38, -34, 76, 64), const Radius.circular(22));
      canvas.drawRRect(body, p);
      canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(-44, -12, 6, 20), const Radius.circular(3)),
        p,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(38, -12, 6, 20), const Radius.circular(3)),
        p,
      );
      canvas.restore();
      return;
    }

    double bob = 0;
    double tilt = 0;
    if (mood == 'idle' || mood == 'waking') {
      bob = math.sin(timeSec * 2.4) * 2.8;
    } else if (mood == 'thinking') {
      bob = math.sin(timeSec * 3.0) * 3.2;
      tilt = math.sin(timeSec * 1.8) * 0.08;
    } else if (mood == 'typing' || mood == 'coding') {
      bob = math.sin(timeSec * 10.0) * 1.4;
      tilt = 0.05;
    } else if (mood == 'working' || mood == 'building' || mood == 'conducting') {
      bob = -math.sin(timeSec * 6.0).abs() * 5.0;
      tilt = math.sin(timeSec * 6.0) * 0.06;
    } else if (mood == 'juggling' || mood == 'carrying') {
      bob = math.sin(timeSec * 4.5) * 3.8;
    } else if (mood == 'notification' || mood == 'attention') {
      bob = -math.sin(timeSec * 5.2).abs() * 6.0;
    } else if (mood == 'error') {
      tilt = math.sin(timeSec * 22.0) * 0.1;
    } else if (mood == 'sleeping') {
      bob = 8.0 + math.sin(timeSec * 1.2) * 1.4;
      tilt = -0.05;
    }

    // Juggling orbs
    if (mood == 'juggling') {
      for (int i = 0; i < 3; i++) {
        final a = timeSec * 4.5 + (i * math.pi * 2) / 3;
        final ox = math.cos(a) * 48;
        final oy = -32 + math.sin(a) * 16;
        final c = i == 0 ? kodaCyan : (i == 1 ? kodaMint : const Color(0xFFA78BFA));
        canvas.drawCircle(Offset(ox, oy), 5.5, Paint()..color = c);
      }
    }

    canvas.save();
    canvas.translate(0, bob);
    canvas.rotate(tilt);

    // Titanium outer shell
    final shellRect = const Rect.fromLTWH(-38, -36, 76, 64);
    final shellRRect = RRect.fromRectAndRadius(shellRect, const Radius.circular(22));
    final shellPaint = Paint()
      ..shader = ui.Gradient.linear(
        shellRect.topLeft,
        shellRect.bottomRight,
        dark
            ? const [Color(0xFF2D354B), Color(0xFF161A26)]
            : const [Color(0xFFE2E8F0), Color(0xFFCBD5E1)],
      );
    canvas.drawRRect(shellRRect, shellPaint);

    // Metallic rim
    canvas.drawRRect(
      shellRRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..color = dark ? Colors.white.withValues(alpha: 0.22) : const Color(0xFF0F172A).withValues(alpha: 0.18),
    );

    // Side ear-pods
    final podColor = (mood == 'notification' || mood == 'attention')
        ? kodaAmber
        : (mood == 'error' ? kodaRed : kodaBlue);
    final podPaint = Paint()..color = podColor;
    canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(-44, -14, 6.5, 20), const Radius.circular(3.2)), podPaint);
    canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(37.5, -14, 6.5, 20), const Radius.circular(3.2)), podPaint);

    // Deep obsidian OLED visor
    final visorRRect = RRect.fromRectAndRadius(const Rect.fromLTWH(-29, -25, 58, 38), const Radius.circular(13));
    canvas.drawRRect(visorRRect, Paint()..color = const Color(0xFF07090F));
    canvas.drawRRect(
      visorRRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = kodaBlueDark.withValues(alpha: 0.38),
    );

    // OLED expressions
    final eyeColor = (mood == 'notification' || mood == 'attention')
        ? const Color(0xFFFBBF24)
        : (mood == 'error' ? kodaRed : kodaCyan);

    if (mood == 'sleeping') {
      final sleepPaint = Paint()
        ..color = const Color(0xFF64748B)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round;
      for (final ex in [-12.0, 12.0]) {
        canvas.drawArc(Rect.fromCenter(center: Offset(ex, -6), width: 11, height: 8), 0.2, math.pi - 0.4, false, sleepPaint);
      }
    } else if (mood == 'typing' || mood == 'coding') {
      final codePaint = Paint()..color = kodaMint;
      for (int r = 0; r < 3; r++) {
        final w = 14.0 + ((r * 11 + (timeSec * 8).floor()) % 20);
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(-21, -17.0 + r * 8.5, w, 3.6), const Radius.circular(1.8)),
          codePaint,
        );
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(11, -12, 8.5, 11.5), const Radius.circular(4)),
        Paint()..color = eyeColor,
      );
    } else if (mood == 'thinking') {
      final activeIdx = (timeSec * 5).floor() % 3;
      for (int i = 0; i < 3; i++) {
        final isHot = i == activeIdx;
        canvas.drawCircle(
          Offset((i - 1) * 13.0, -6.0 + (isHot ? -2.0 : 0.0)),
          isHot ? 4.2 : 3.0,
          Paint()..color = isHot ? Colors.white : kodaBlueDark,
        );
      }
    } else {
      final blink = math.sin(timeSec * 1.6) > 0.97 ? 0.16 : 1.0;
      final eh = math.max(2.2, 14.0 * blink * wakeProgress);
      final look = (mood == 'working' || mood == 'building') ? math.sin(timeSec * 4.0) * 3.0 : 0.0;
      final eyePaint = Paint()..color = eyeColor;
      for (final ex in [-12.0, 12.0]) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(ex + look, -6), width: 9.5, height: eh), const Radius.circular(4.2)),
          eyePaint,
        );
      }
    }

    // Action props / hands
    if (mood == 'typing' || mood == 'coding') {
      canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(-22, 14, 44, 16), const Radius.circular(4)),
        Paint()..color = const Color(0xFF334155),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(-18, 16, 36, 9), const Radius.circular(2)),
        Paint()..color = kodaCyan,
      );
      final dyL = math.sin(timeSec * 22.0) * 3.0;
      final dyR = math.cos(timeSec * 22.0) * 3.0;
      final handPaint = Paint()..color = const Color(0xFFE2E8F0);
      canvas.drawCircle(Offset(-13, 27 + dyL), 5.0, handPaint);
      canvas.drawCircle(Offset(13, 27 + dyR), 5.0, handPaint);
    } else if (mood == 'working' || mood == 'building' || mood == 'conducting') {
      canvas.save();
      canvas.translate(32, -8);
      canvas.rotate(timeSec * 5.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(-7, -7, 14, 14), const Radius.circular(3.5)),
        Paint()
          ..color = kodaCyan
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6,
      );
      canvas.restore();
      canvas.drawCircle(const Offset(26, 11), 5.5, Paint()..color = const Color(0xFFE2E8F0));
    } else if (mood == 'notification' || mood == 'attention') {
      canvas.drawCircle(const Offset(36, -26), 9.5, Paint()..color = kodaAmber);
      canvas.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(34.7, -31.5, 2.6, 7), const Radius.circular(1.3)),
        Paint()..color = const Color(0xFF090B10),
      );
      canvas.drawCircle(const Offset(36, -21.5), 1.5, Paint()..color = const Color(0xFF090B10));
    } else {
      final restHand = Paint()..color = dark ? const Color(0xFF334155) : const Color(0xFF94A3B8);
      canvas.drawCircle(const Offset(-22, 27), 5.0, restHand);
      canvas.drawCircle(const Offset(22, 27), 5.0, restHand);
    }

    canvas.restore();
    canvas.restore();
  }
}
