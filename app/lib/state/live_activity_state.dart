// Keeps the live activity (lib/notify/live_activity.dart) fed: the global pet
// state in words, pushed to `dsh/notify` whenever it changes.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import '../notify/live_activity.dart';
import '../notify/live_art.dart';
import '../pets/pet_signals.dart';
import '../pets/pet_state.dart';
import 'android_features.dart';
import 'hosts_state.dart' show HostRef;
import 'appearance_state.dart';
import 'locale_state.dart';
import 'notify_state.dart';
import 'running_work_state.dart';

export '../notify/live_activity.dart';

/// Titles seen running or focused, so a finished conversation keeps its name.
final _liveTitlesProvider = Provider<Map<PetTarget, String>>((ref) => <PetTarget, String>{});

/// What the live activity shows now; null: nothing. Reads the pet's own
/// signals, so it sees exactly what the pet sees.
final liveActivityProvider = Provider<LiveActivity?>((ref) {
  ref.watch(appLanguageProvider);
  final signals = ref.watch(petSignalsProvider);
  final titles = ref.watch(_liveTitlesProvider);
  learnLiveTitles(titles, signals.runs, focus: signals.focus);
  final prefs = ref.watch(notifyPrefsProvider);
  final own = liveActivityOf(
    pet: ref.watch(petStateProvider),
    runs: signals.runs,
    pending: signals.pending,
    focus: signals.focus,
    titles: titles,
    showDone: prefs.done,
    showFailed: prefs.failed,
  );
  // External agents (Antigravity, Claude Code, Codex…) run on the Host, not
  // in KODA's sessions, so the pet signals never see them — yet the dynamic
  // bar must show their work exactly like main-chat work. Same activity,
  // fed from the running-work list; it clears when the Host list empties.
  final agents = [
    for (final w in ref.watch(runningWorkProvider))
      if (w.backendId != null) w,
  ];
  if (agents.isEmpty) return own;
  final waiting = agents.where((w) => w.needsAction).firstOrNull;
  // KODA's own waiting/done card keeps its moment; an agent needing the
  // person outranks a merely-running main chat, else main chat leads and
  // the agents count into its badge.
  if (own != null && own.kind == LiveKind.waiting) return own;
  if (own != null && own.kind == LiveKind.running && waiting == null) {
    return LiveActivity(
      kind: own.kind,
      title: own.title,
      text: own.text,
      chip: own.chip,
      publicText: own.publicText,
      mood: own.mood,
      since: own.since,
      target: own.target,
      eventId: own.eventId,
      focusChip: own.focusChip,
      requestId: own.requestId,
      approveLabel: own.approveLabel,
      declineLabel: own.declineLabel,
      hasActiveRuns: true,
      badgeCount: (own.badgeCount ?? 0) + agents.length,
    );
  }
  final work = waiting ?? agents.first;
  final since = _agentSince.putIfAbsent(work.key, DateTime.now);
  _agentSince.removeWhere((key, _) => !agents.any((w) => w.key == key));
  final l10n = appL10n;
  final needs = work.needsAction;
  return LiveActivity(
    kind: needs ? LiveKind.waiting : LiveKind.running,
    title: work.title.isEmpty ? work.label : '${work.label} · ${work.title}',
    text: needs ? l10n.commonWaitingApproval : l10n.liveWorking,
    chip: needs ? l10n.liveChipApproval : l10n.liveChipWorking,
    focusChip: needs ? l10n.liveFocusChipApproval : l10n.liveFocusChipWorking,
    publicText: l10n.livePublicRunning,
    mood: needs ? PetStateName.notification : PetStateName.working,
    since: since,
    // Tap target: the agent chat, carried beside the session id.
    target: PetTarget(HostRef.local, work.sessionId),
    hasActiveRuns: true,
    badgeCount: agents.length - 1,
    agentBackend: work.backendId,
    agentLabel: work.label,
    agentCwd: work.cwd,
  );
});

/// When each external agent's work was first seen, for the chip's clock.
final _agentSince = <String, DateTime>{};

/// What `dsh/notify` is told: off with notifications or the switch, else the
/// activity and the pet whose pictures it uses.
final livePushProvider = Provider<LivePush>((ref) {
  ref.watch(appLanguageProvider);
  final os = ref.watch(operatingSystemProvider);
  final enabled = ref.watch(notifyPrefsProvider.select((p) => p.enabled && p.live));
  final activity = enabled ? ref.watch(liveActivityProvider) : null;
  final hasActiveRuns = enabled
      ? (activity?.hasActiveRuns ?? ref.watch(petSignalsProvider.select((s) => s.runs.isNotEmpty)))
      : false;
  final target = activity?.target;
  final canStop = os == 'android'
      ? ref.watch(petStateProvider.select((s) => s.canStop && target != null && s.target == target))
      : null;
  final accentArgb = os == 'android' ? ref.watch(accentProvider).seed.toARGB32() : null;
  final locale = AppLocale.isEnglish ? 'en' : 'zh';
  return LivePush(
    enabled: enabled,
    packId: ref.watch(petStateProvider.select((s) => s.packId == noPetId ? null : s.packId)),
    activity: activity,
    focusChip: activity?.focusChip,
    requestId: activity?.requestId,
    approveLabel: activity?.approveLabel,
    declineLabel: activity?.declineLabel,
    hasActiveRuns: hasActiveRuns,
    canStop: canStop,
    accentArgb: accentArgb,
    badgeCount: activity?.badgeCount,
    locale: locale,
  );
});

/// What iOS draws besides the [LivePush]: the theme's accent (light, dark),
/// locale, and whether 停止 can work, which is when the floating pet's own stop
/// can ([PetState.canStop]) and the card is about the pet's conversation.
typedef IosLive = ({LivePush push, int tint, int tintDark, bool canStop, String locale});

final iosLiveProvider = Provider<IosLive>((ref) {
  ref.watch(appLanguageProvider);
  final push = ref.watch(livePushProvider);
  final accent = ref.watch(accentProvider);
  final target = push.activity?.target;
  final canStop = ref.watch(petStateProvider.select((s) => s.canStop && target != null && s.target == target));
  return (
    push: push,
    tint: accent.seed.toARGB32(),
    tintDark: accent.seedDark.toARGB32(),
    canStop: canStop,
    locale: AppLocale.isEnglish ? 'en' : 'zh',
  );
});

/// Watch it to keep the live activity fed (with the pet overlay's bridge, in
/// both 原生 and 网页 modes). Equal pushes are not sent twice.
final liveActivityBridgeProvider = Provider<void>((ref) {
  final os = ref.read(operatingSystemProvider);
  if (os == 'ios') {
    final sender = _IosLiveSender(ref);
    ref.listen<IosLive>(iosLiveProvider, (previous, next) {
      if (previous != next) sender.send(next);
    }, fireImmediately: true);
    return;
  }
  // Only OH owns an ordinary fallback here. Android keeps its original
  // native live-activity lifecycle and receives no extra disposal message.
  if (os == 'ohos') {
    final channel = ref.read(notifyChannelProvider);
    ref.onDispose(() => unawaited(channel.live(const LivePush(enabled: false))));
  }
  ref.listen<LivePush>(livePushProvider, (previous, next) {
    if (previous == next) return;
    unawaited(ref.read(notifyChannelProvider).live(next));
  }, fireImmediately: true);
});

/// One push at a time, in order: the still for an older state, slow to draw,
/// can't land on a newer one. Each picture crosses the channel once.
class _IosLiveSender {
  _IosLiveSender(this.ref);

  final Ref ref;
  Future<void> _tail = Future.value();
  final _arts = <String, LiveArt>{};
  String? _sent;

  void send(IosLive live) => _tail = _tail.then((_) => _send(live)).catchError((Object _) {});

  Future<void> _send(IosLive live) async {
    if (!ref.mounted) return;
    final push = live.push;
    final activity = push.activity, packId = push.packId;
    final art = push.enabled && activity != null && packId != null ? await _art(packId, activity.mood) : null;
    if (!ref.mounted) return;
    final l10n = appL10n;
    await ref.read(notifyChannelProvider).liveWith(push, {
      'tint': live.tint,
      'tintDark': live.tintDark,
      'canStop': live.canStop,
      'locale': live.locale,
      'hasActiveRuns': push.hasActiveRuns ?? activity?.hasActiveRuns ?? false,
      'requestId': ?activity?.requestId,
      'approveLabel': ?activity?.approveLabel,
      'declineLabel': ?activity?.declineLabel,
      'badgeCount': ?activity?.badgeCount,
      'labels': {'stop': l10n.liveStop, 'stale': l10n.liveStale},
      // Null says so: native keeps extras a push leaves out, so the last pet's
      // picture would otherwise stay on a pet that has none.
      'artKey': art?.key,
      'artPixel': art?.pixelArt ?? false,
      if (art != null && art.key != _sent) 'art': art.png,
    });
    if (art != null) _sent = art.key;
  }

  Future<LiveArt?> _art(String packId, PetStateName mood) async {
    try {
      final pack = await ref.read(petPackProvider(packId).future);
      // The pack object, not its id: a pet brought again under the same id is new.
      final key = '${identityHashCode(pack)}/${mood.name}';
      if (_arts[key] case final art?) return art;
      final art = await liveArtOf(pack, mood, ref.read(petAssetBundleProvider));
      if (art == null) return null;
      if (_arts.length >= 16) _arts.remove(_arts.keys.first);
      return _arts[key] = art;
    } on Object {
      return null;
    }
  }
}

/// What the phone offers; re-read with `ref.invalidate` when the app comes back.
final liveSystemStatusProvider = FutureProvider<LiveSystemStatus>(
  (ref) => ref.watch(notifyChannelProvider).liveStatus(fresh: true),
);
