// Every task running right now, whichever engine runs it: KODA's own
// conversations and the external agents' (Antigravity, Claude Code, Codex…).
// The home screen and the drawer read this one list, so leaving a chat never
// hides that its work is still going.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'agent_backend_state.dart';
import 'agent_known_state.dart';
import 'agent_live_state.dart';
import 'sessions_state.dart';

/// One running task, as the indicator names it.
@immutable
class RunningWork {
  const RunningWork({
    required this.backendId,
    required this.sessionId,
    required this.label,
    required this.title,
    required this.needsAction,
    this.cwd = '',
  });

  /// Null: KODA itself; else the external agent's backend id (`acp:agy`…).
  final String? backendId;
  final String sessionId;

  /// The engine's name (KODA, Antigravity…).
  final String label;

  /// The conversation's title, when it has one.
  final String title;

  /// It waits for the person (an approval or a question), not just working.
  final bool needsAction;
  final String cwd;

  String get key => '${backendId ?? ''}/$sessionId';

  @override
  bool operator ==(Object other) =>
      other is RunningWork &&
      other.backendId == backendId &&
      other.sessionId == sessionId &&
      other.label == label &&
      other.title == title &&
      other.needsAction == needsAction &&
      other.cwd == cwd;

  @override
  int get hashCode => Object.hash(backendId, sessionId, label, title, needsAction, cwd);
}

/// All running work on the active Host, newest source first: external agents
/// (from the Host's live list, plus the agent chat on screen before the Host
/// list catches up), then KODA's own running conversations.
///
/// The Host's live list is re-asked every few seconds while an external task
/// runs, so the indicator clears by itself when the task ends — leaving the
/// agent's chat blanks its local state, and only the Host still knows.
final runningWorkProvider = Provider.autoDispose<List<RunningWork>>((ref) {
  final known = {for (final a in ref.watch(knownAgentsProvider)) a.id: a.label};
  final live = ref.watch(agentLiveProvider).value ?? const [];
  final chat = ref.watch(
    agentChatProvider.select(
      (v) => (
        backendId: v.backendId,
        sessionId: v.sessionId,
        opening: v.opening,
        hasPending: v.pending != null,
        running: v.running,
        title: v.title ?? '',
        cwd: v.cwd ?? '',
      ),
    ),
  );
  final sessions = ref.watch(sessionsProvider).value ?? const [];

  final work = <RunningWork>[];
  final seen = <String>{};
  void add(RunningWork item) {
    if (seen.add(item.key)) work.add(item);
  }

  for (final session in live) {
    if (session.status != 'running' && session.status != 'requires-action') continue;
    add(
      RunningWork(
        backendId: session.backendId,
        sessionId: session.sessionId,
        label: known[session.backendId] ?? session.backendId,
        title: session.title ?? '',
        needsAction: session.status == 'requires-action',
        cwd: session.cwd,
      ),
    );
  }
  // Include the active external agent chat immediately while opening, pending,
  // or running, even before Host assigns a sessionId or updates its live list.
  if ((chat.running || chat.opening || chat.hasPending) && chat.backendId.isNotEmpty) {
    final activeId = chat.sessionId ?? 'pending:${chat.backendId}';
    add(
      RunningWork(
        backendId: chat.backendId,
        sessionId: activeId,
        label: known[chat.backendId] ?? chat.backendId,
        title: chat.title.isNotEmpty ? chat.title : (chat.opening ? 'Connecting…' : ''),
        needsAction: false,
        cwd: chat.cwd,
      ),
    );
  }
  for (final session in sessions) {
    if (!session.running || session.parentSessionId != null) continue;
    add(
      RunningWork(
        backendId: null,
        sessionId: session.sessionId,
        label: 'KODA',
        title: session.title?.trim() ?? '',
        needsAction: false,
        cwd: session.cwd ?? '',
      ),
    );
  }

  if (work.any((w) => w.backendId != null)) {
    final timer = Timer(const Duration(seconds: 5), () {
      if (ref.mounted) ref.invalidate(agentLiveProvider);
    });
    ref.onDispose(timer.cancel);
  }
  return work;
});
