// Helpers for installing skills from GitHub links sent in chat and automatically
// activating installed skills whenever the user names them in any agent chat.

import 'dart:io';

import '../share_code/guest_fs.dart';
import 'artifacts.dart';

class GithubSkillRequest {
  const GithubSkillRequest({required this.url, this.followUpPrompt});

  final String url;
  final String? followUpPrompt;
}

final _githubUrlRe = RegExp(r'https://github\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+(?:/tree/[A-Za-z0-9._/-]+)?');
final _skillIntentRe = RegExp(
  r'\b(install|add|setup|use|load|enable|import|fetch|download|make|create|render|video)\b',
  caseSensitive: false,
);
final _videoSkillIntentRe = RegExp(
  r'\b(motion\s+graphic|motion\s+graphics|roblox[\s_-]*style|kinetic\s+video|render\s+.*\.mp4|mp4\s+video)\b',
  caseSensitive: false,
);

/// Extracts a GitHub skill URL when the chat message asks to install or use a
/// repository as a skill (e.g. "install https://github.com/yuzhang-zhong/roblox-style-video").
GithubSkillRequest? parseGithubSkillInstallRequest(String raw) {
  final match = _githubUrlRe.firstMatch(raw);
  if (match == null) return null;
  final url = match.group(0)!;
  final withoutUrl = raw.replaceFirst(url, '').trim();
  final mentionsSkill = RegExp(r'\bskill\b', caseSensitive: false).hasMatch(raw) ||
      url.toLowerCase().contains('skill') ||
      url.toLowerCase().contains('roblox-style-video');
  if (!mentionsSkill && !_skillIntentRe.hasMatch(withoutUrl)) return null;

  // If the user only asked to install the skill ("install this skill https://..."),
  // there is no secondary generation task to forward afterwards.
  final cleanRemainder = withoutUrl
      .replaceAll(RegExp(r'\b(please|can you|install|add|this|the|skill|from)\b', caseSensitive: false), '')
      .replaceAll(RegExp(r'^[:\-\s.,]+|[:\-\s.,]+$'), '')
      .trim();
  final followUp = cleanRemainder.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length >= 3 ? raw : null;
  return GithubSkillRequest(url: url, followUpPrompt: followUp);
}

class _DiscoveredSkill {
  const _DiscoveredSkill({
    required this.name,
    required this.guestDir,
    required this.skillMdContent,
  });

  final String name;
  final String guestDir;
  final String skillMdContent;
}

Future<List<_DiscoveredSkill>> _discoverInstalledSkills({String? cwd}) async {
  final fs = await GuestFs.local();
  if (fs == null) return const [];

  final candidateRoots = <String>[
    GuestFs.skillsRoot,
    '${GuestFs.agentsHome}/skills',
    '/root/.claude/skills',
    if (cwd != null && cwd.isNotEmpty) ...['$cwd/.dsh/skills', '$cwd/.agents/skills'],
  ];

  final found = <String, _DiscoveredSkill>{};
  for (final rootGuest in candidateRoots) {
    final dir = fs.dir(rootGuest);
    if (!dir.existsSync()) continue;
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync();
    } catch (_) {
      continue;
    }
    for (final entry in entries) {
      if (entry is! Directory) continue;
      final name = entry.uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
      if (name == null || name.isEmpty || found.containsKey(name.toLowerCase())) continue;
      final skillFile = File('${entry.path}/SKILL.md');
      if (!skillFile.existsSync()) continue;
      try {
        final content = skillFile.readAsStringSync();
        found[name.toLowerCase()] = _DiscoveredSkill(
          name: name,
          guestDir: '$rootGuest/$name',
          skillMdContent: content.length > 8000 ? content.substring(0, 8000) : content,
        );
      } catch (_) {}
    }
  }
  return found.values.toList(growable: false);
}

/// Checks [prompt] for any named installed skill (e.g. `/roblox-style-video`,
/// `roblox-style-video`, or a motion-graphic video prompt when `roblox-style-video`
/// is installed) and appends exact local instructions + MP4 delivery rules so
/// every agent backend renders the real file instead of returning code alone.
Future<String> injectInstalledSkillInstructions(String prompt, {String? cwd}) async {
  final skills = await _discoverInstalledSkills(cwd: cwd);
  if (skills.isEmpty) return prompt;

  final lower = prompt.toLowerCase();
  final normalized = lower.replaceAll(RegExp(r'[^a-z0-9]+'), ' ');
  final matched = <_DiscoveredSkill>[];

  for (final skill in skills) {
    final key = skill.name.toLowerCase();
    final spaced = key.replaceAll(RegExp(r'[^a-z0-9]+'), ' ');
    final bySlash = lower.contains('/$key');
    final byName = key.length >= 3 && (lower.contains(key) || normalized.contains(spaced));
    final byVideoAlias = key == 'roblox-style-video' && _videoSkillIntentRe.hasMatch(prompt);
    if (bySlash || byName || byVideoAlias) {
      matched.add(skill);
    }
  }
  if (matched.isEmpty) return prompt;

  final buf = StringBuffer(prompt.trimRight());
  buf.writeln('\n\n---');
  for (final skill in matched) {
    buf.writeln('[Installed Skill Active: ${skill.name}]');
    buf.writeln('Skill directory on device: ${skill.guestDir}');
    buf.writeln('Use the scripts and instructions below directly from ${skill.guestDir}:');
    buf.writeln(skill.skillMdContent.trim());
    buf.writeln('');
  }
  buf.writeln(
    'DELIVERABLE REQUIREMENT: Actually execute the scripts / ffmpeg pipeline to render the final .mp4 (or requested output file) on disk, copy it into $phoneOutputDir/, and include the exact output file path in a markdown link `[output.mp4](/path/to/output.mp4)`. Do NOT stop at source code alone.',
  );
  return buf.toString();
}
