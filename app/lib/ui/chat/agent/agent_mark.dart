// An external agent's mark: its real brand mark (lobe-icons, MIT, and the
// Freebuff/Cline/Free Pi marks from their official sites; see
// third_party_licenses.dart) on a quiet rounded tile, or its initials when it
// has none (a custom agent). The marks in assets/agents/ are 192 px, trimmed
// and scaled so each reads the same size; the one-colour ones (OpenCode, Pi,
// Goose, Cline) are masks drawn in the text colour, so they turn with the theme.

import 'package:flutter/material.dart';

import '../../theme/theme.dart';
import '../empty_actions.dart' show quietCardRim, quietChipFill;

/// The asset of [id]'s mark, and whether it is a one-colour mask; null when
/// the agent has none. A custom agent named Goose gets Goose's.
({String asset, bool mono})? agentMarkOf(String id, {String label = ''}) {
  // KODA itself wears the panda, not the old DeepSeek whale.
  if (id == AgentMark.dshId) return (asset: 'assets/whale/panda.png', mono: false);
  final name = switch (id) {
    'claude' => 'claude',
    'codex' => 'codex',
    'acp:agy' => 'antigravity',
    'acp:gemini' => 'gemini',
    'acp:qwen' => 'qwen',
    'acp:opencode' => 'opencode',
    'acp:freebuff' => 'freebuff',
    'acp:cline' => 'cline',
    'acp:freepi' => 'freepi',
    'acp:pi' => 'pi',
    _ when label.trim().toLowerCase() == 'goose' => 'goose',
    _ when label.trim().toLowerCase() == 'freebuff' => 'freebuff',
    _ when label.trim().toLowerCase() == 'cline' => 'cline',
    _ when const {'free pi', 'freepi', 'free-pi'}.contains(label.trim().toLowerCase()) => 'freepi',
    _ => null,
  };
  if (name == null) return null;
  return (asset: 'assets/agents/$name.png', mono: const {'opencode', 'pi', 'goose', 'cline'}.contains(name));
}

/// An agent's mark on a [size] tile: the host sheet's rows use 30, the new
/// agent chat's welcome a larger [quiet] one.
class AgentMark extends StatelessWidget {
  const AgentMark({super.key, required String this.id, required String this.label, this.size = 30, this.quiet = false})
    : icon = null;

  /// KODA itself: its panda mark on the same tile, so it sits in the list
  /// beside the agents as one of them.
  const AgentMark.dsh({super.key, this.size = 30, this.quiet = false}) : id = dshId, label = null, icon = null;

  /// The same tile around an app icon (「更多」, 自定义 Agent).
  const AgentMark.icon(IconData this.icon, {super.key, this.size = 30, this.quiet = false}) : id = null, label = null;

  /// The id [AgentMark.dsh] stands for.
  static const dshId = 'dsh';

  final String? id;
  final String? label;
  final IconData? icon;
  final double size;

  /// On the page rather than on a sheet's card: the suggestion cards' faint
  /// fill and hairline, so it sits on a wallpaper as they do.
  final bool quiet;

  /// Up to two capitals of [label]'s Latin letters, else its first character.
  static String lettersFor(String label) => switch (label.replaceAll(RegExp(r'[^A-Za-z]'), '')) {
    '' => label.trim().isEmpty ? '?' : label.trim().characters.first,
    final latin => latin.padRight(2).substring(0, 2).trim().toUpperCase(),
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final themeStyle = DshThemeStyle.of(context);
    final radius = size * 0.3;
    final side = quiet
        ? BorderSide(color: quietCardRim(theme), width: 0.5)
        : BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5), width: 0.5);
    final mark = id == null ? null : agentMarkOf(id!, label: label ?? '');
    final Widget child;
    if (icon != null) {
      child = Icon(icon, size: size * 0.57, color: scheme.onSurfaceVariant);
    } else if (mark != null) {
      child = Image.asset(
        mark.asset,
        width: size * 0.74,
        height: size * 0.74,
        filterQuality: FilterQuality.medium,
        color: mark.mono ? scheme.onSurface : null,
        colorBlendMode: mark.mono ? BlendMode.srcIn : null,
        excludeFromSemantics: true,
      );
    } else {
      final letters = lettersFor(label ?? '');
      child = Text(
        letters,
        textScaler: TextScaler.noScaling,
        style: AppType.tabular(
          theme.textTheme.labelMedium!.copyWith(
            fontSize: size * (letters.length > 1 ? 0.4 : 0.46),
            height: 1,
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.2,
          ),
        ),
      );
    }
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: quiet ? quietChipFill(theme) : scheme.surfaceContainerHighest,
          shape: themeStyle.pack == null
              ? Squircle.border(radius, side: side)
              : themeStyle.shapeFor(BorderRadius.all(Radius.circular(themeStyle.scaleRadius(radius))), side),
        ),
        child: SizedBox.square(
          dimension: size,
          child: Center(child: child),
        ),
      ),
    );
  }
}

/// The FREE / PAID label every agent row carries, in English: green for an
/// agent that needs no account or key, quiet amber for one that runs on the
/// user's own paid account or API key.
class AgentPriceBadge extends StatelessWidget {
  const AgentPriceBadge({super.key, required this.free});

  final bool free;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final ink = free ? (dark ? const Color(0xFF7BD88F) : const Color(0xFF1E7B34)) : (dark ? const Color(0xFFE3B341) : const Color(0xFF8A6100));
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: ink.withValues(alpha: 0.14),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(6),
          side: BorderSide(color: ink.withValues(alpha: 0.45), width: 0.5),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(
          free ? 'FREE' : 'PAID',
          textScaler: TextScaler.noScaling,
          style: theme.textTheme.labelSmall?.copyWith(color: ink, height: 1.2, fontWeight: FontWeight.w700, letterSpacing: 0.4),
        ),
      ),
    );
  }
}

/// An agent's mark without its tile, [size] high, for a capsule or a line of
/// text; its initials where it has none. [color] tints a one-colour mark and
/// the initials (on a filled capsule).
class AgentGlyph extends StatelessWidget {
  const AgentGlyph({super.key, required this.id, required this.label, this.size = 16, this.color});

  final String id;
  final String label;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ink = color ?? theme.colorScheme.onSurface;
    final mark = agentMarkOf(id, label: label);
    if (mark == null) {
      return Text(
        AgentMark.lettersFor(label),
        textScaler: TextScaler.noScaling,
        style: theme.textTheme.labelMedium?.copyWith(
          fontSize: size * 0.72,
          height: 1,
          color: ink,
          fontWeight: FontWeight.w600,
        ),
      );
    }
    return Image.asset(
      mark.asset,
      width: size,
      height: size,
      filterQuality: FilterQuality.medium,
      color: mark.mono ? ink : null,
      colorBlendMode: mark.mono ? BlendMode.srcIn : null,
      excludeFromSemantics: true,
    );
  }
}
