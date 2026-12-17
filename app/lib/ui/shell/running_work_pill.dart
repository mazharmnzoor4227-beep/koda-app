// The running-work indicator: one pill per task still going, with its
// engine's logo and a live dot, wherever the person is — over the home
// chat and at the top of the drawer. Tapping one goes back to that chat.
// The conversation already on screen is not repeated here.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart' show AgentSessionSummary;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart';
import '../../state/running_work_state.dart';
import '../../state/sessions_state.dart' show currentSessionProvider;
import '../chat/agent/agent_mark.dart';
import '../common/pressable.dart';
import '../common/status_chip.dart';
import '../theme/theme.dart';

/// Goes back to [work]'s conversation, whichever engine runs it.
void openRunningWork(WidgetRef ref, RunningWork work) {
  final backendId = work.backendId;
  if (backendId == null) {
    unawaited(ref.read(agentBackendChoiceProvider.notifier).select(null));
    ref.read(currentSessionProvider.notifier).select(work.sessionId);
    return;
  }
  unawaited(() async {
    await ref.read(agentBackendChoiceProvider.notifier).select(backendId);
    // Reading it rebuilds the controller on the new engine (its channel
    // exists only from then), and restores that engine's last conversation.
    final chat = ref.read(agentChatProvider);
    if (chat.sessionId != work.sessionId) {
      await ref
          .read(agentChatProvider.notifier)
          .resume(AgentSessionSummary(id: work.sessionId, title: work.title, cwd: work.cwd));
    }
  }());
}

/// The pills for every running task but the conversation on screen.
class RunningWorkPills extends ConsumerWidget {
  const RunningWorkPills({super.key, this.onOpen});

  /// After a pill is tapped (the drawer closes itself).
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final work = ref.watch(runningWorkProvider);
    final engine = ref.watch(activeAgentBackendProvider);
    final sessionId = ref.watch(currentSessionProvider);
    final agentSessionId = ref.watch(agentChatProvider.select((v) => v.sessionId));
    final shown = [
      for (final item in work)
        if (!(item.backendId == null && engine == null && item.sessionId == sessionId) &&
            !(item.backendId != null && item.backendId == engine && item.sessionId == agentSessionId))
          item,
    ];
    if (shown.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      spacing: 6,
      children: [
        for (final item in shown)
          _RunningWorkPill(
            item: item,
            onTap: () {
              openRunningWork(ref, item);
              onOpen?.call();
            },
          ),
      ],
    );
  }
}

class _RunningWorkPill extends StatelessWidget {
  const _RunningWorkPill({required this.item, required this.onTap});

  final RunningWork item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = item.needsAction ? l10n.runningWorkNeedsYou : l10n.shellCurrentlyRunning;
    return Semantics(
      button: true,
      label: '${item.label} · $status${item.title.isEmpty ? '' : ' · ${item.title}'}',
      excludeSemantics: true,
      onTap: onTap,
      child: Pressable(
        scale: 0.97,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 320),
            padding: const EdgeInsets.fromLTRB(6, 5, 12, 5),
            decoration: ShapeDecoration(
              shape: const StadiumBorder(),
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.92),
              shadows: [
                BoxShadow(color: Colors.black.withValues(alpha: 0.18), blurRadius: 12, offset: const Offset(0, 3)),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 7,
              children: [
                if (item.backendId == null)
                  const AgentMark.dsh(size: 24)
                else
                  AgentMark(id: item.backendId!, label: item.label, size: 24),
                Flexible(
                  child: Text(
                    item.title.isEmpty ? item.label : '${item.label} · ${item.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(fontSize: 13),
                  ),
                ),
                AnimatedStatusDot(tone: item.needsAction ? StatusTone.warn : StatusTone.busy, size: 7),
                Text(
                  status,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontSize: 12,
                    color: DshColors.of(context).textTertiary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
