// The whale launch (lib/launch/whale_motion.dart has its story and timeline), painted.
//
// Everything is drawn straight onto the canvas each frame: gradients, a few paths and clips, no
// layers but a letter's fade. The one blur (the whale's shadow under the water) is a mask filter
// on a single path. The whale becoming the mark is a contour morph: both outlines sampled to the
// same points (whale_motion.dart) and blended, the fills clipped to the blend.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../launch/custom_launch.dart';
import '../../launch/whale_motion.dart';
import '../../state/app_info.dart';
import '../shell/koda_painter.dart';
import '../theme/theme.dart';

typedef _W = WhaleMotion;

/// What the whale launch keeps between frames: its colours, the system's icon, and the
/// wordmark's letters laid out once, in [text]'s family (the theme's body style: what a Text
/// would inherit). [dispose] when the launch screen goes.
class WhaleScene {
  WhaleScene({required this.dark, this.icon, TextStyle? text})
    : colours = dark ? WhaleColours.dark : WhaleColours.light,
      _style = (text ?? const TextStyle()).merge(
        AppType.wordmark(size: WhaleMotion.wordmarkSize, color: dark ? LaunchColors.paper : LaunchColors.ink),
      ) {
    _letters = [for (final ch in AppInfo.name.split('')) _letter(ch, _style)..layout()];
    _sheened = List.filled(_letters.length, null);
  }

  final bool dark;

  /// The icon as the system's launch window drew it (with its plate), or null when it drew none.
  final ui.Image? icon;

  final WhaleColours colours;
  final TextStyle _style;
  late final List<TextPainter> _letters;

  /// The letters again, under the light that follows the sweep: laid out each frame it crosses.
  late final List<TextPainter?> _sheened;

  static TextPainter _letter(String ch, TextStyle style) => TextPainter(
    text: TextSpan(text: ch, style: style),
    textDirection: TextDirection.ltr,
    textScaler: TextScaler.noScaling,
  );

  /// Letter [i] with the sheen's centre [at] (from the letter's left) across it. Painted at its
  /// own origin, so the light falls in the same place however the engine places a shader on text.
  TextPainter _sheen(int i, double at) {
    final word = _style.color!;
    final light = Color.lerp(word, colours.sheen, colours.sheenMix)!;
    final style = _style.copyWith(
      foreground: Paint()
        ..shader = ui.Gradient.linear(Offset(at - 26, 0), Offset(at + 26, 0), [word, light, word], const [0, 0.5, 1]),
    );
    final letter = _sheened[i] ??= _letter(AppInfo.name[i], style);
    return letter
      ..text = TextSpan(text: AppInfo.name[i], style: style)
      ..layout();
  }

  void dispose() {
    for (final letter in [..._letters, ..._sheened]) {
      letter?.dispose();
    }
  }
}

/// The launch at [progress] (0 → 1 over [WhaleMotion.total]), the stage centred on [cover]:
/// the system's icon square on the screen.
class WhalePainter extends CustomPainter {
  WhalePainter({required this.scene, required this.cover, required this.progress}) : super(repaint: progress);

  final WhaleScene scene;
  final Rect cover;
  final Animation<double> progress;

  WhaleColours get _c => scene.colours;

  @override
  void paint(Canvas canvas, Size size) {
    final t = WhaleMotion.total.inMilliseconds * progress.value;
    // The stage at the system icon's size, smaller on a short (landscape) screen so the leap fits.
    final sc = math.min(cover.width / WhaleMotion.icon, size.height / 620);
    final view = Rect.fromLTRB(
      WhaleMotion.cx - cover.center.dx / sc,
      WhaleMotion.cy - cover.center.dy / sc,
      WhaleMotion.cx + (size.width - cover.center.dx) / sc,
      WhaleMotion.cy + (size.height - cover.center.dy) / sc,
    );
    canvas
      ..save()
      ..translate(cover.center.dx, cover.center.dy)
      ..scale(sc)
      ..translate(-WhaleMotion.cx, -WhaleMotion.cy);
    _scene(canvas, t, view, cover.width / sc);
    canvas.restore();
  }

  void _scene(Canvas canvas, double t, Rect view, double coverSide) {
    final totalMs = WhaleMotion.total.inMilliseconds.toDouble().clamp(1.0, 10000.0);
    final p = (t / totalMs).clamp(0.0, 1.0);
    final rise = Curves.easeOutCubic.transform((p / 0.55).clamp(0.0, 1.0));
    final wake = ((p - 0.18) / 0.35).clamp(0.0, 1.0);

    final glowPaint = Paint()
      ..shader = ui.Gradient.radial(
        Offset(_W.cx, _W.cy - _W.rise * 0.4),
        190,
        [
          KodaArt.kodaBlue.withValues(alpha: scene.dark ? 0.24 : 0.16),
          Colors.transparent,
        ],
      );
    canvas.drawCircle(Offset(_W.cx, _W.cy - _W.rise * 0.4), 190, glowPaint);

    final s = _W.settled(t);
    final lockScale = 1 - (1 - _W.lockScale) * s;
    canvas
      ..save()
      ..translate(_W.cx, _W.cy - _W.rise * s)
      ..scale(lockScale)
      ..translate(-_W.cx, -_W.cy);

    KodaArt.drawBot(
      canvas,
      Offset(_W.cx, _W.cy + (1 - rise) * 44.0),
      1.15 * (0.78 + 0.22 * rise),
      timeSec: t / 1000.0,
      mood: 'idle',
      dark: scene.dark,
      wakeProgress: wake,
    );
    _wordmark(canvas, t, 1.0);
    canvas.restore();
  }

  // ── The wordmark's letters coming up through the line, one by one ──

  void _wordmark(Canvas canvas, double t, double lineAlpha) {
    if (t < _W.letters) return;
    final letters = scene._letters;
    final total = letters.fold<double>(0, (sum, l) => sum + l.width);
    final sh = span(t, _W.sheen);
    final sheen = sh > 0 && sh < 1 ? _W.cx - total * 0.78 + _W.sweepCurve.transform(sh) * total * 1.56 : null;
    final rings = <(double, double)>[];
    canvas
      ..save()
      ..clipRect(Rect.fromLTRB(-1e4, -1e4, 1e4, _W.baseline + 5.2));
    var x = _W.cx - total / 2;
    for (var i = 0; i < letters.length; i++) {
      final letter = letters[i];
      final at = _W.letters + i * _W.letterGap;
      if (AppInfo.name[i] != ' ') {
        rings.add((x + letter.width / 2, at));
        final p = span(t, (at, at + 460));
        if (p > 0) {
          final top =
              _W.baseline +
              30 * (1 - easeOutBack(p, 2.15)) -
              letter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
          final alpha = clamp01(p * 3.2);
          if (alpha < 1) {
            canvas.saveLayer(
              Rect.fromLTWH(x - 2, top - 2, letter.width + 4, letter.height + 4),
              Paint()..color = Color.fromRGBO(0, 0, 0, alpha),
            );
          }
          if (sheen != null) {
            canvas
              ..save()
              ..translate(x, top);
            scene._sheen(i, sheen - x).paint(canvas, Offset.zero);
            canvas.restore();
          } else {
            letter.paint(canvas, Offset(x, top));
          }
          if (alpha < 1) canvas.restore();
        }
      }
      x += letter.width;
    }
    canvas.restore();
    // A small ring on the line where each letter breaks through.
    if (lineAlpha <= 0.02) return;
    for (final (rx, at) in rings) {
      final tp = (t - at) / 280;
      if (tp <= 0 || tp >= 1) continue;
      final r = 2 + 12 * easeOutCubic(tp);
      canvas.drawOval(
        Rect.fromCenter(center: Offset(rx, _W.baseline + 5), width: 2 * r, height: 2 * r * 0.22),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1
          ..color = _c.water.withValues(alpha: 0.55 * math.pow(1 - tp, 1.5).toDouble() * lineAlpha),
      );
    }
  }


  @override
  bool shouldRepaint(WhalePainter old) => old.scene != scene || old.cover != cover || old.progress != progress;
}

/// The whale launch's colours, for the system's light or dark launch window.
class WhaleColours {
  const WhaleColours({
    required this.back,
    required this.belly,
    required this.under,
    required this.groove,
    required this.mouth,
    required this.eye,
    required this.rim,
    required this.knob,
    required this.markBack,
    required this.markBelly,
    required this.finJoint,
    required this.water,
    required this.waterLine,
    required this.waterFill,
    required this.drop,
    required this.mist,
    required this.sweep,
    required this.sheen,
    required this.sheenMix,
    required this.glow,
    required this.glowInner,
    required this.glowPeak,
    this.eyeAlpha = 1,
  });

  /// The whale: its back (top → flank), belly, the undersides of fluke and flipper, its markings.
  final List<Color> back;
  final List<Color> belly;
  final List<Color> under;
  final Color groove;
  final Color mouth;
  final Color eye;
  final Color rim;
  final Color knob;
  final double eyeAlpha;

  /// The mark's own tail and belly colours (brand_glyph.g.dart), which the whale's go halfway to
  /// as its outline becomes the mark's; the small fin's, where it joins the tail.
  final List<Color> markBack;
  final List<Color> markBelly;
  final Color finJoint;

  final Color water;
  final double waterLine;
  final double waterFill;
  final Color drop;
  final Color mist;
  final double sweep;

  /// The wordmark's ink under the light: [sheenMix] of the way to [sheen].
  final Color sheen;
  final double sheenMix;

  /// The light along the mark's edge (outer, inner) and inside it at its brightest.
  final Color glow;
  final Color glowInner;
  final double glowPeak;

  /// [flat] of the way to the mark's colours, the markings at [keep] (by default, as much as the
  /// colours are left).
  WhaleColours toward(double flat, [double? keep]) {
    final k = keep ?? 1 - flat;
    if (flat <= 0 && k >= 1) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, flat)!;
    Color fade(Color c) => c.withValues(alpha: c.a * k);
    return WhaleColours(
      back: [mix(back[0], markBack[0]), mix(back[1], markBack[1]), mix(back[2], markBack[1])],
      belly: [mix(belly[0], markBelly[0]), mix(belly[1], markBelly[1])],
      under: [mix(under[0], markBack[1]), mix(under[1], markBack[1])],
      groove: fade(groove),
      mouth: fade(mouth),
      rim: fade(rim),
      knob: fade(knob),
      eye: eye,
      eyeAlpha: k,
      markBack: markBack,
      markBelly: markBelly,
      finJoint: finJoint,
      water: water,
      waterLine: waterLine,
      waterFill: waterFill,
      drop: drop,
      mist: mist,
      sweep: sweep,
      sheen: sheen,
      sheenMix: sheenMix,
      glow: glow,
      glowInner: glowInner,
      glowPeak: glowPeak,
    );
  }

  static const light = WhaleColours(
    back: [Color(0xFF2F4BB5), Color(0xFF4A72D4), Color(0xFF6A97E5)],
    belly: [Color(0xFFE4E9FB), Color(0xFFC3CEF4)],
    under: [Color(0xFFC9D4F6), Color(0xFFEEF1FD)],
    groove: Color.fromRGBO(118, 136, 212, 0.55),
    mouth: Color.fromRGBO(34, 46, 112, 0.5),
    eye: Color(0xFF141C52),
    rim: Color.fromRGBO(255, 255, 255, 0.48),
    knob: Color.fromRGBO(255, 255, 255, 0.55),
    markBack: [Color(0xFF4261CD), Color(0xFF5E93E1)],
    markBelly: [Color(0xFF7B8DE0), Color(0xFF7075D2)],
    finJoint: Color(0xFF4E68CE),
    water: Color.fromRGBO(123, 141, 224, 1),
    waterLine: 0.58,
    waterFill: 0.22,
    drop: Color(0xFF6B8EE0),
    mist: Color.fromRGBO(155, 180, 242, 1),
    sweep: 0.38,
    sheen: Color(0xFF6C84D8),
    sheenMix: 0.42,
    glow: Color.fromRGBO(112, 145, 232, 1),
    glowInner: Color(0xFFFFFFFF),
    glowPeak: 0.42,
  );

  static const dark = WhaleColours(
    back: [Color(0xFF7895EE), Color(0xFFA0BBF7), Color(0xFFCFE0FC)],
    belly: [Color(0xFFF5F6FF), Color(0xFFDCE3FB)],
    under: [Color(0xFFE6ECFD), Color(0xFFFFFFFF)],
    groove: Color.fromRGBO(140, 160, 230, 0.58),
    mouth: Color.fromRGBO(30, 42, 100, 0.52),
    eye: Color(0xFF1B2560),
    rim: Color.fromRGBO(255, 255, 255, 0.58),
    knob: Color.fromRGBO(255, 255, 255, 0.62),
    markBack: [Color(0xFF8FAFFA), Color(0xFFDDEEFD)],
    markBelly: [Color(0xFFCCD8FB), Color(0xFFECEAFE)],
    finJoint: Color(0xFF8EADFB),
    water: Color.fromRGBO(166, 195, 250, 1),
    waterLine: 0.54,
    waterFill: 0.16,
    drop: Color(0xFFB9CEFA),
    mist: Color.fromRGBO(205, 220, 255, 1),
    sweep: 0.48,
    sheen: Color(0xFFFFFFFF),
    sheenMix: 0.65,
    glow: Color.fromRGBO(175, 204, 255, 1),
    glowInner: Color.fromRGBO(235, 244, 255, 1),
    glowPeak: 0.30,
  );
}
