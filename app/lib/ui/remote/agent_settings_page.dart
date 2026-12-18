// Agent 设置: one external agent on the active Host, laid out as a 模型渠道
// detail page. How it signs in and the API keys it can run on, what new chats
// with it start with, what its open conversation has loaded, and its version.
//
// ```
//   [✳]  Claude Agent                              [用它聊天]
//        ● 可用 · 2.0.30
//     账号与登录
//   ╭ ◯ 登录            API Key …wxyz · DeepSeek ● › ╮
//   ╰ ⚿ API 配置                     已保存 2 个 Key › ╯
//     新对话默认值
//   ╭ ▣ 模型                                   默认 › ╮
//   │ ◌ 思考深度                                 高 › │
//   ╰ ⛨ 权限模式                             计划模式 › ╯
//     扩展与指令                    (agent_inventory_pages.dart)
//   ╭ ⧉ MCP 服务器                             3 个 › ╮
//   │ ✦ 技能与子代理                             5 个 › │
//   ╰ ▤ 指令文件                                1 个 › ╯
//   ╭ ⓘ 版本                                 2.0.30 ╮
//   ╰ ↻ 检查更新                                      ╯
// ```

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../share_code/guest_fs.dart';
import '../../state/agent_backend_state.dart';
import '../../state/agent_install_state.dart';
import '../../state/agent_settings_state.dart';
import '../../state/model_channels_state.dart';
import '../../state/connection_state.dart';
import '../../state/provider_presets.dart';
import '../../state/shared_gemini_key.dart';
import '../providers/provider_form_page.dart';
import '../bots/bots_page.dart' show BotTag;
import '../chat/agent/agent_mark.dart';
import '../chat/agent/agent_mode_sheet.dart' show agentModeHint;
import '../chat/agent/agent_model_sheet.dart' show agentShortModel;
import '../chat/model_sheet.dart' show effortLabel;
import '../common/list_page_row.dart';
import '../common/page_hero.dart';
import '../common/status_chip.dart';
import '../common/think_glyph.dart';
import '../features/feature_widgets.dart';
import '../features/schedule_editor/schedule_pickers.dart';
import '../providers/provider_widgets.dart' show ProviderDot;
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'agent_api_keys_page.dart';
import 'agent_custom_page.dart';
import 'agent_inventory_pages.dart';
import 'agent_providers_page.dart' show agentSignsInPerService;
import 'agent_sign_in_page.dart';
import 'model_channels_page.dart';

/// The host sheet's dot and word for [backend]. Ready is earned: Freebuff,
/// Free Pi (interactive PTY bridge), and custom agents say Ready only after
/// sign-in and a real single-turn test reply ([tested]).
(StatusTone, String) agentBackendStatus(
  L10n l10n,
  AgentBackendInfo backend, {
  bool installing = false,
  bool tested = true,
}) => installing
    ? (StatusTone.busy, l10n.agentBackendInstalling)
    : !backend.installed
    ? (StatusTone.idle, l10n.agentBackendNotInstalled)
    : backend.installVersion != null
    ? (StatusTone.warn, l10n.agentBackendInstallComponent)
    : backend.stale
    ? (StatusTone.warn, l10n.agentBackendStale)
    : backend.signInMissing
    ? (StatusTone.warn, l10n.agentBackendNeedsLogin)
    : (agentRequiresTestBeforeReady(backend.id) && !tested)
    ? (StatusTone.warn, 'Not tested yet')
    : (StatusTone.ok, l10n.agentBackendReady);

/// ACP agent rows shown directly in the main Agents list (not hidden behind "More").
const visibleAcpAgentIds = {'acp:opencode', 'acp:agy', 'acp:freebuff', 'acp:cline', 'acp:freepi', 'acp:gemini', 'acp:qwen'};

/// Agents driven over KODA's interactive PTY bridge (Freebuff & Free Pi) plus
/// user custom agents: must pass a live test turn before showing Ready or Use.
const chatTestRequiredAgentIds = {'acp:freebuff', 'acp:freepi'};

bool agentRequiresTestBeforeReady(String backendId) =>
    chatTestRequiredAgentIds.contains(backendId) || agentIsCustom(backendId);

/// The agents the Host can install/update itself using bundled/shared runtimes.
const installableAgentIds = {
  'claude',
  'codex',
  'acp:pi',
  'acp:opencode',
  'acp:freebuff',
  'acp:cline',
  'acp:freepi',
  'acp:gemini',
  'acp:qwen',
  'acp:agy',
};

/// Agents that need no paid account and no API key: install and use. Every
/// other external agent runs on the user's own paid account or API key, so
/// its row says PAID (Claude Agent, Codex, Gemini CLI, Qwen Code, Pi, and
/// custom agents alike).
const freeAgentIds = {'acp:opencode', 'acp:agy', 'acp:freebuff', 'acp:cline', 'acp:freepi'};

bool agentIsFree(String backendId) => freeAgentIds.contains(backendId);

/// The line under a free agent's name, everywhere it is listed.
const freeAgentLine = 'Free to use — install and use';

/// What installing Freebuff puts on the phone, said before it starts: the npm
/// package is a small launcher; its first run fetches the native binary.
const freebuffSizeLine = '~50 MB download / ~140 MB installed';

/// Cline is heavy (measured install ~400 MB); Free Pi measured ~170 MB.
/// Said before installing, never hidden.
const clineSizeLine = 'Free models after Cline account login · limited quota · ~400 MB install';
const freePiSizeLine = 'Free after GitHub sign-in · daily free allowance · ~170 MB';

/// Curated OpenCode Zen free models (zero API key or account needed).
const openCodeFreeModels = <(String id, String label, String note)>[
  ('opencode/mimo-v2.6-flash-free', 'MiMo v2.6 Flash Free', 'Fast default free coding model'),
  ('opencode/big-pickle', 'Big Pickle Free', 'OpenCode Zen free reasoning model'),
  ('opencode/deepseek-v4.1-flash-free', 'DeepSeek v4.1 Flash Free', 'Free fast coding fallback'),
  ('opencode/nemotron-3.5-lightning-free', 'Nemotron 3.5 Lightning Free', 'Lightweight fast fallback'),
];

/// Installs [backend] on the active Host and says how it went, if whoever
/// asked is still on screen (the install itself carries on either way).
Future<void> installAgentWithNotice(BuildContext context, WidgetRef ref, AgentBackendInfo backend) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l10n = context.l10n;
  final failure = await ref.read(agentInstallsProvider.notifier).install(backend);
  if (!context.mounted) return;
  if (failure == null) Feel.finished();
  messenger?.showSnackBar(
    SnackBar(
      content: Text(
        failure == null ? l10n.agentBackendInstalled(backend.label) : l10n.agentBackendInstallFailed(failure),
      ),
    ),
  );
}

class AgentSettingsPage extends ConsumerWidget {
  const AgentSettingsPage({super.key, required this.backendId});

  static Route<void> route(String backendId) =>
      MaterialPageRoute<void>(builder: (_) => AgentSettingsPage(backendId: backendId));

  final String backendId;

  String get _id => backendId;

  /// Chats run on this agent from now on; back to the conversation. One that
  /// still has to sign in does that first.
  Future<void> _use(BuildContext context, WidgetRef ref, AgentBackendInfo backend) async {
    final navigator = Navigator.of(context);
    if (backend.signInMissing && _id != 'acp:opencode') {
      unawaited(navigator.push(AgentSignInPage.route(_id, choose: true)));
      return;
    }
    Feel.tick();
    await ref.read(agentBackendChoiceProvider.notifier).select(_id);
    if (navigator.mounted) navigator.popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    void push(Route<void> route) => unawaited(Navigator.of(context).push(route));
    final snapshot = ref.watch(agentBackendsProvider);
    final backend = snapshot.value?.backends.where((b) => b.id == _id).firstOrNull;
    if (backend == null) {
      return AppPage.list(
        title: l10n.agentSettingsTitle,
        children: [
          if (ref.watch(activeConnectionProvider).value == null)
            const FeatureOffline()
          else if (snapshot.isLoading)
            const FeatureLoading()
          else if (snapshot.hasError)
            FeatureMessage.error(
              title: l10n.agentBackendDetectFailed,
              error: snapshot.error!,
              onRetry: () => ref.read(agentBackendsRefreshProvider.notifier).refresh(),
            )
          else
            FeatureMessage(
              icon: AppIcons.unsupported,
              title: snapshot.value == null ? l10n.agentSettingsUnavailable : l10n.agentSettingsGone,
            ),
        ],
      );
    }

    final keys = agentTakesKeys(_id) ? ref.watch(agentApiKeysProvider(_id)).value : null;
    final signIn = agentSignInSummary(l10n, backend, keys: keys);
    final progress = ref.watch(agentInstallsProvider)[_id];
    final installing = progress != null;
    final tested = ref.watch(testedAgentsProvider).contains(_id);
    final needsTest = agentRequiresTestBeforeReady(_id);
    final (tone, state) = agentBackendStatus(l10n, backend, installing: installing, tested: tested);
    final keyHint = agentApiKeyHint(l10n, _id);
    final channels = ref.watch(modelChannelsProvider).value;
    final current = ref.watch(agentBackendChoiceProvider) == _id;
    final canInstall = installableAgentIds.contains(_id) || backend.installVersion != null;
    final canUse = backend.installed && !backend.signInMissing && (!needsTest || tested);
    const gap = SizedBox(height: 24);

    return AppPage(
      title: backend.label,
      hero: PageHero(
        leading: AgentMark(id: _id, label: backend.label, size: 56),
        title: backend.label,
        subtitle: Row(
          children: [
            ProviderDot(tone),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                [state, ?backend.version, if (backend.acp) l10n.agentBackendAcp].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        trailing: !canUse
            ? (_id.startsWith('acp:custom-') ? null : AgentPriceBadge(free: agentIsFree(_id)))
            : current
            ? BotTag(l10n.agentsInUse)
            : FilledButton.tonal(
                style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: () => unawaited(_use(context, ref, backend)),
                child: Text(l10n.agentsUse),
              ),
      ),
      slivers: [
        SliverList.list(
          children: [
            if (!backend.installed) ...[
              // Nothing else applies until it is on the Host.
              if (canInstall)
                ListPageCard(
                  children: [
                    ListPageRow(
                      icon: AppIcons.download,
                      title: installing ? state : l10n.agentSettingsInstall,
                      subtitle: installing && progress.isNotEmpty
                          ? progress
                          : _id == 'acp:freebuff'
                          ? '$freeAgentLine · $freebuffSizeLine'
                          : _id == 'acp:cline'
                          ? clineSizeLine
                          : _id == 'acp:freepi'
                          ? freePiSizeLine
                          : agentIsFree(_id)
                          ? freeAgentLine
                          : l10n.agentsInstallHint(backend.label),
                      trailing: installing ? const AgentRowSpinner() : null,
                      chevron: false,
                      onTap: installing ? null : () => unawaited(installAgentWithNotice(context, ref, backend)),
                    ),
                  ],
                )
              else ...[
                FeatureNote(l10n.agentBackendHowToInstall(backend.label)),
                if (backend.hint case final hint? when hint.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: AgentCommandBox(command: hint),
                  ),
              ],
              if (_id == 'acp:freepi')
                const FeatureNote(
                  'Free Pi is free after GitHub sign-in (daily free allowance, no API key or card). '
                  'KODA drives its interactive terminal cleanly inside chat. Install, sign in with GitHub, '
                  'then tap Test in Chat before using it.',
                )
              else if (_id == 'acp:cline')
                const FeatureNote(
                  'Cline includes free models after Cline account sign-in (limited quota, no API key). '
                  'Large install (~400 MB). Supports native ACP chat after signing in.',
                )
              else if (_id == 'acp:freebuff')
                const FeatureNote(
                  'Freebuff provides unlimited free DeepSeek V4.1 Flash (1M context) with no API key. '
                  'KODA bridges its interactive terminal cleanly into chat. Install, sign in on freebuff.com, '
                  'then tap Test in Chat before using it.',
                )
              else
                FeatureNote(l10n.agentsAfterInstall),
            ] else ...[
              if (_id == 'acp:freebuff' || _id == 'acp:freepi' || _id == 'acp:cline') ...[
                _TestBackendCard(backend: backend, tested: tested),
                gap,
              ],
              if (_id == 'acp:opencode') ...[
                const _OpenCodeFreeCard(),
                gap,
              ] else if (_id == 'acp:gemini' || _id == 'acp:qwen') ...[
                _EnvApiKeyCard(backendId: _id),
                gap,
              ] else ...[
                ListPageCard(
                  title: l10n.agentSettingsSignInGroup,
                  children: [
                    ListPageRow(
                      icon: AppIcons.account,
                      title: l10n.agentSettingsSignIn,
                      subtitle: signIn.text,
                      trailing: ProviderDot(signIn.tone),
                      chevron: true,
                      onTap: () => push(AgentSignInPage.route(_id)),
                    ),
                    // The Host's shared channels, where it has them; else the agent's own keys.
                    if (channels?.targets.any((target) => target.backend == _id) ?? false)
                      ListPageRow(
                        icon: AppIcons.apiKey,
                        title: l10n.agentSettingsChannels,
                        subtitle: switch ([
                          for (final channel in channels!.channels)
                            if (channel.uses.contains(_id)) channel.name,
                        ]) {
                          [] => keyHint,
                          final used => used.join(', '),
                        },
                        onTap: () => push(ModelChannelsPage.route(_id)),
                      )
                    else if (agentTakesKeys(_id))
                      ListPageRow(
                        icon: AppIcons.apiKey,
                        title: l10n.agentSettingsApi,
                        subtitle: keys == null || keys.keys.isEmpty
                            ? keyHint
                            : l10n.agentSettingsKeysSaved(keys.keys.length),
                        onTap: () => push(AgentApiKeysPage.route(_id)),
                      )
                    else if (agentSignsInPerService(_id))
                      ListPageRow(
                        icon: AppIcons.link,
                        title: l10n.agentProvidersCustom,
                        subtitle: l10n.agentProvidersCustomHint,
                        subtitleMaxLines: 2,
                        onTap: () => push(AgentApiKeysPage.route(_id)),
                      ),
                  ],
                ),
              ],
              gap,
              if (!chatTestRequiredAgentIds.contains(_id)) ...[
                _NewChatDefaults(backendId: _id, label: backend.label),
                AgentInventoryCard(backendId: _id),
              ],
              ListPageCard(
                children: [
                  ListPageRow(icon: AppIcons.info, title: l10n.commonVersion, value: backend.version ?? '—'),
                  if (installableAgentIds.contains(_id) && (installing || backend.stale))
                    ListPageRow(
                      icon: AppIcons.refresh,
                      title: installing ? l10n.agentSettingsUpdating : l10n.agentSettingsUpdate,
                      subtitle: installing && progress.isNotEmpty ? progress : l10n.agentSettingsUpdateHint,
                      trailing: installing ? const AgentRowSpinner() : null,
                      chevron: false,
                      onTap: installing ? null : () => unawaited(installAgentWithNotice(context, ref, backend)),
                    ),
                ],
              ),
            ],
            if (_id.startsWith('acp:custom-')) ...[
              gap,
              ListPageCard(
                children: [
                  ListPageRow(
                    icon: AppIcons.configure,
                    title: l10n.agentCustomTitle,
                    subtitle: l10n.agentCustomEntryHint,
                    onTap: () => push(AgentCustomAgentsPage.route()),
                  ),
                ],
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// 新对话默认值: the model, thinking depth and permission mode a new chat
/// with this agent starts on, picked from what its last session offered.
/// Left out once a session has shown the agent offers none of them.
class _NewChatDefaults extends ConsumerWidget {
  const _NewChatDefaults({required this.backendId, required this.label});

  final String backendId;
  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final defaults = ref.watch(agentChatDefaultsProvider(backendId));
    final controller = ref.read(agentChatDefaultsProvider(backendId).notifier);
    if (defaults.learned && defaults.models.isEmpty && defaults.modes.isEmpty && defaults.efforts.isEmpty) {
      return const SizedBox.shrink();
    }

    // The choice sheet: 「默认」 first ('' stands for it; null is a dismissed sheet).
    Future<void> pick({
      required String title,
      required List<AgentOption> options,
      required String? current,
      required String Function(AgentOption option) labelOf,
      String? Function(AgentOption option)? hintOf,
      required void Function(String? picked) onPicked,
    }) async {
      final picked = await showChoiceSheet<String>(
        context,
        title: title,
        selected: current ?? '',
        choices: [
          Choice('', l10n.commonDefault, subtitle: l10n.agentSettingsDefaultChoice(label)),
          for (final option in options)
            Choice(
              option.id,
              labelOf(option),
              subtitle: switch (option.description) {
                final description? when description.isNotEmpty => description,
                _ => hintOf?.call(option),
              },
            ),
        ],
      );
      if (picked == null || picked == (current ?? '')) return;
      Feel.tick();
      onPicked(picked.isEmpty ? null : picked);
    }

    String valueOf(String? id, List<AgentOption> options, String Function(String id, String? label) name) =>
        id == null ? l10n.commonDefault : name(id, options.where((o) => o.id == id).firstOrNull?.label);

    final iconColor = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListPageCard(
            title: l10n.agentSettingsDefaults,
            children: [
              if (!defaults.learned)
                ListPageRow(
                  icon: AppIcons.model,
                  iconColor: DshColors.of(context).textTertiary,
                  title: defaults.modes.isEmpty
                      ? l10n.agentSettingsDefaultsUnknown
                      : l10n.agentSettingsDefaultsUnknownModels,
                  subtitle: l10n.agentSettingsDefaultsLater,
                ),
              if (defaults.models.isNotEmpty)
                ListPageRow(
                  icon: AppIcons.model,
                  title: l10n.agentControlModel,
                  value: valueOf(defaults.model, defaults.models, (id, name) => name ?? agentShortModel(id) ?? id),
                  onTap: () => pick(
                    title: l10n.agentControlModel,
                    options: defaults.models,
                    current: defaults.model,
                    labelOf: (o) => o.label,
                    onPicked: (model) => unawaited(controller.pick(model: model)),
                  ),
                ),
              if (defaults.efforts.isNotEmpty)
                ListPageRow(
                  leading: ThinkGlyph(size: 20, color: iconColor),
                  title: l10n.engineFieldReasoningEffort,
                  value: valueOf(defaults.effort, defaults.efforts, effortLabel),
                  onTap: () => pick(
                    title: l10n.engineFieldReasoningEffort,
                    options: defaults.efforts,
                    current: defaults.effort,
                    labelOf: (o) => effortLabel(o.id, o.label),
                    onPicked: (effort) => unawaited(controller.pick(effort: effort)),
                  ),
                ),
              if (defaults.modes.isNotEmpty)
                ListPageRow(
                  icon: AppIcons.permissions,
                  title: l10n.agentControlMode,
                  value: valueOf(defaults.mode, defaults.modes, (id, name) => name ?? id),
                  onTap: () => pick(
                    title: l10n.agentControlMode,
                    options: defaults.modes,
                    current: defaults.mode,
                    labelOf: (o) => o.label,
                    hintOf: (o) => agentModeHint(l10n, backendId, o.id),
                    onPicked: (mode) => unawaited(controller.pick(mode: mode)),
                  ),
                ),
            ],
          ),
          FeatureNote(l10n.agentSettingsDefaultsHint(label)),
        ],
      ),
    );
  }
}

class _OpenCodeFreeCard extends ConsumerStatefulWidget {
  const _OpenCodeFreeCard();

  @override
  ConsumerState<_OpenCodeFreeCard> createState() => _OpenCodeFreeCardState();
}

class _OpenCodeFreeCardState extends ConsumerState<_OpenCodeFreeCard> {
  String _activeModel = openCodeFreeModels.first.$1;
  bool _busy = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final fs = await GuestFs.local();
      if (fs == null || !mounted) return;
      final f = fs.file('/root/.config/opencode/opencode.json');
      if (f.existsSync()) {
        final raw = jsonDecode(f.readAsStringSync());
        if (raw is Map && raw['model'] is String) {
          setState(() => _activeModel = raw['model'] as String);
        }
      }
    } catch (_) {}
  }

  Future<void> _selectModel(String model, {String? geminiKey}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final fs = await GuestFs.local();
      if (fs == null) {
        if (mounted) setState(() => _status = 'Start or install the local engine first.');
        return;
      }
      final f = fs.file('/root/.config/opencode/opencode.json');
      f.parent.createSync(recursive: true);
      Map<String, Object?> data = <String, Object?>{r'$schema': 'https://opencode.ai/config.json'};
      if (f.existsSync()) {
        try {
          final existing = jsonDecode(f.readAsStringSync());
          if (existing is Map) data = Map<String, Object?>.from(existing);
        } catch (_) {}
      }
      data['model'] = model;
      final tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(data)}\n');
      tmp.renameSync(f.path);

      if (geminiKey != null && geminiKey.trim().isNotEmpty) {
        final envFile = fs.file('/root/.config/opencode/.env');
        envFile.parent.createSync(recursive: true);
        envFile.writeAsStringSync('GEMINI_API_KEY=${geminiKey.trim()}\n');
      }
      if (!mounted) return;
      setState(() {
        _activeModel = model;
        _status = geminiKey != null
            ? 'Switched OpenCode fallback to Gemini using your saved key.'
            : 'Active OpenCode model set to $model.';
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'Could not update OpenCode config: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _useSavedGeminiFallback() async {
    final savedKey = await ref.read(sharedGeminiKeyProvider.future);
    if (!mounted) return;
    if (savedKey != null && savedKey.trim().isNotEmpty) {
      await _selectModel('google/gemini-3.8-flash', geminiKey: savedKey);
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<String>(builder: (_) => const ProviderFormPage(initialPreset: FreeProviderPreset.gemini)),
    );
    if (!mounted) return;
    ref.invalidate(sharedGeminiKeyProvider);
    final refreshed = await ref.read(sharedGeminiKeyProvider.future);
    if (mounted && refreshed != null && refreshed.trim().isNotEmpty) {
      await _selectModel('google/gemini-3.8-flash', geminiKey: refreshed);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListPageCard(
          title: 'Free OpenCode models (pre-configured)',
          children: [
            for (final (id, label, note) in openCodeFreeModels)
              ListPageRow(
                icon: AppIcons.model,
                title: label,
                subtitle: '$id · $note',
                chevron: false,
                trailing: _activeModel == id ? const SelectedMark() : null,
                onTap: _busy ? null : () => unawaited(_selectModel(id)),
              ),
            ListPageRow(
              icon: AppIcons.apiKey,
              title: 'Fallback: Use saved Gemini key',
              subtitle: _activeModel == 'google/gemini-3.8-flash'
                  ? 'Active fallback: google/gemini-3.8-flash'
                  : 'Switch to your Gemini key when free daily limits run out',
              onTap: _busy ? null : () => unawaited(_useSavedGeminiFallback()),
            ),
          ],
        ),
        if (_status != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(_status!, style: Theme.of(context).textTheme.bodySmall),
          ),
        const FeatureNote(
          'OpenCode Zen free models work immediately without login or an API key. '
          'Free tiers enforce shared daily usage caps and requests are handled by the free provider; '
          'if you hit a daily limit, switch to another free model above, wait for reset, or tap the Gemini fallback.',
        ),
      ],
    );
  }
}

class _EnvApiKeyCard extends ConsumerStatefulWidget {
  const _EnvApiKeyCard({required this.backendId});

  final String backendId;

  @override
  ConsumerState<_EnvApiKeyCard> createState() => _EnvApiKeyCardState();
}

class _EnvApiKeyCardState extends ConsumerState<_EnvApiKeyCard> {
  final _ctrl = TextEditingController();
  bool _hasKey = false;
  bool _busy = false;
  String? _status;

  bool get _isGemini => widget.backendId == 'acp:gemini';
  String get _envPath => _isGemini ? '/root/.gemini/.env' : '/root/.qwen/.env';
  String get _envVar => _isGemini ? 'GEMINI_API_KEY' : 'OPENAI_API_KEY';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final fs = await GuestFs.local();
      if (fs == null || !mounted) return;
      final f = fs.file(_envPath);
      if (f.existsSync()) {
        final content = f.readAsStringSync();
        if (content.contains('$_envVar=') && !content.contains('$_envVar=\n')) {
          setState(() => _hasKey = true);
        }
      }
    } catch (_) {}
  }

  Future<void> _saveKey(String raw) async {
    final key = raw.trim();
    if (key.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final fs = await GuestFs.local();
      if (fs == null) {
        if (mounted) setState(() => _status = 'Install or start the local engine first.');
        return;
      }
      final f = fs.file(_envPath);
      f.parent.createSync(recursive: true);
      final body = _isGemini
          ? 'GEMINI_API_KEY=$key\n'
          : 'OPENAI_API_KEY=$key\nDASHSCOPE_API_KEY=$key\nOPENAI_BASE_URL=https://dashscope-intl.aliyuncs.com/compatible-mode/v1\n';
      f.writeAsStringSync(body);
      if (!mounted) return;
      _ctrl.clear();
      setState(() {
        _hasKey = true;
        _status = 'Saved API key cleanly for ${_isGemini ? 'Gemini CLI' : 'Qwen Code'}.';
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'Could not save key: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListPageCard(
      title: 'Needs your API key',
      children: [
        ListPageRow(
          icon: AppIcons.apiKey,
          title: _hasKey ? 'API key configured' : 'API key required',
          subtitle: _isGemini
              ? 'Uses GEMINI_API_KEY in $_envPath (or reuse your saved Models > Gemini key).'
              : 'Uses your own Qwen / DashScope API key in $_envPath.',
          trailing: ProviderDot(_hasKey ? StatusTone.ok : StatusTone.warn),
        ),
        if (_isGemini)
          ListPageRow(
            icon: AppIcons.selected,
            title: 'Use saved Gemini key from Models > Gemini',
            subtitle: 'Copies your saved Gemini key here in one tap',
            onTap: _busy
                ? null
                : () async {
                    final k = await ref.read(sharedGeminiKeyProvider.future);
                    if (!mounted) return;
                    if (k != null && k.trim().isNotEmpty) {
                      await _saveKey(k);
                    } else {
                      setState(() => _status = 'No Gemini key saved yet in Models > Gemini.');
                    }
                  },
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: _isGemini ? 'Paste Gemini API key' : 'Paste Qwen / DashScope API key',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _busy ? null : () => unawaited(_saveKey(_ctrl.text)),
                child: const Text('Save'),
              ),
            ],
          ),
        ),
        if (_status != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(_status!, style: Theme.of(context).textTheme.bodySmall),
          ),
      ],
    );
  }
}

/// Real single-turn chat verification card for Freebuff, Free Pi, and Cline.
class _TestBackendCard extends ConsumerStatefulWidget {
  const _TestBackendCard({required this.backend, required this.tested});

  final AgentBackendInfo backend;
  final bool tested;

  @override
  ConsumerState<_TestBackendCard> createState() => _TestBackendCardState();
}

class _TestBackendCardState extends ConsumerState<_TestBackendCard> {
  bool _running = false;
  String? _error;
  String? _reply;
  int? _latencyMs;

  String get _id => widget.backend.id;

  Future<void> _runTest() async {
    if (_running) return;
    final client = ref.read(activeConnectionProvider).value?.client;
    if (client == null || !client.canReachAgentBackends) {
      setState(() => _error = 'Local engine is not running yet.');
      return;
    }
    setState(() {
      _running = true;
      _error = null;
    });
    final channel = client.openAgentChannel();
    try {
      final result = await channel.testBackend(
        _id,
        cwd: ref.read(agentNewChatCwdProvider),
        prompt: 'Reply with OK only.',
      );
      if (!mounted) return;
      if (result.ok && result.reply.trim().isNotEmpty) {
        ref.read(testedAgentsProvider.notifier).mark(_id);
        Feel.finished();
        setState(() {
          _reply = result.reply.trim();
          _latencyMs = result.latencyMs;
        });
      } else {
        setState(() => _error = '${widget.backend.label} did not answer the test prompt.');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      unawaited(channel.dispose());
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final quotaNote = switch (_id) {
      'acp:freebuff' => 'Unlimited DeepSeek V4.1 Flash (1M context) · no API key · bridged via interactive PTY',
      'acp:freepi' => 'Free daily allowance after GitHub sign-in · bridged via interactive PTY',
      'acp:cline' => 'Free models after Cline account login (limited quota) · native ACP',
      _ => freeAgentLine,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListPageCard(
          title: '${widget.backend.label} (${agentIsFree(_id) ? 'FREE' : 'PAID'})',
          children: [
            ListPageRow(
              icon: AppIcons.info,
              title: widget.backend.signInMissing ? 'Sign in required first' : quotaNote,
              subtitle: widget.backend.signInMissing
                  ? 'Tap Sign in below before running the live chat test.'
                  : widget.tested
                  ? (_reply != null ? 'Verified reply (${_latencyMs ?? 0}ms): $_reply' : 'Verified with live test reply · ready for chat')
                  : 'Run a real test reply before enabling chat.',
              subtitleMaxLines: 2,
              trailing: ProviderDot(
                widget.backend.signInMissing
                    ? StatusTone.warn
                    : widget.tested
                    ? StatusTone.ok
                    : StatusTone.idle,
              ),
              chevron: false,
            ),
            ListPageRow(
              icon: AppIcons.play,
              title: _running ? 'Testing ${widget.backend.label}…' : 'Test in Chat',
              subtitle: 'Sends a real test message and checks for a genuine reply',
              trailing: _running ? const AgentRowSpinner() : null,
              chevron: false,
              onTap: _running || widget.backend.signInMissing ? null : () => unawaited(_runTest()),
            ),
          ],
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: FeatureNote(_error!),
          ),
      ],
    );
  }
}
