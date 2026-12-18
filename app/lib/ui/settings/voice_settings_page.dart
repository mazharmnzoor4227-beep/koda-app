import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../companion/companion_voice_source.dart';
import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../speech/kokoro_voice.dart';
import '../../speech/speech_audio.dart';
import '../../speech/speech_settings.dart';
import '../../state/android_features.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../state/streaming_asr_model_state.dart';
import '../../state/streaming_asr_state.dart' show SystemAsrReadiness, ohosStreamingAsrReadyProvider;
import '../../state/voice_model_state.dart';
import '../../state/voice_settings.dart';
import '../../state/voice_state.dart';
import '../common/app_dialog.dart';
import '../companion/companion_voice_page.dart';
import '../providers/provider_widgets.dart';
import '../speech/call/call_backdrop.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'remote_speech_settings.dart';
import 'settings_widgets.dart';

String voiceModeLabel(L10n l10n, VoiceMode mode) => switch (mode) {
  VoiceMode.auto => l10n.voiceModeAuto,
  VoiceMode.deepseek => l10n.voiceModeDeepseek,
  VoiceMode.system => l10n.voiceModeSystem,
  VoiceMode.engine => l10n.voiceModeEngine,
  VoiceMode.cloud => l10n.voiceModeCloud,
};

/// The 朗读 voice in a few words, for its row.
String speechVoiceLabel(L10n l10n, CompanionVoiceSettings? voice) => switch (voice) {
  null => '',
  CompanionVoiceSettings(source: CompanionVoiceSource.deepseek, deepseekVoice: 'tide') =>
    '${l10n.speechVoiceDeepseek} · ${l10n.speechVoiceTideShort}',
  CompanionVoiceSettings(source: CompanionVoiceSource.deepseek) =>
    '${l10n.speechVoiceDeepseek} · ${l10n.speechVoiceStellaShort}',
  CompanionVoiceSettings(source: CompanionVoiceSource.system) => l10n.companionVoiceSystem,
  CompanionVoiceSettings(source: CompanionVoiceSource.preset) => voice.presetInfo.name,
  CompanionVoiceSettings(source: CompanionVoiceSource.openai) => l10n.companionVoiceOpenai,
  CompanionVoiceSettings(source: CompanionVoiceSource.custom) => l10n.companionVoiceCustom,
};

/// The model's name as its authors write it (not translated).
const voiceModelName = 'SenseVoice'; // l10n:keep model name

/// Why a model download stopped, as one short sentence.
String voiceModelFailureText(L10n l10n, VoiceModelFailure? failure, {int? neededBytes}) => switch (failure) {
  VoiceModelFailure.network => l10n.voiceModelFailNetwork,
  VoiceModelFailure.timeout => l10n.voiceModelFailTimeout,
  VoiceModelFailure.certificate => l10n.voiceModelFailCertificate,
  VoiceModelFailure.server => l10n.voiceModelFailServer,
  VoiceModelFailure.integrity => l10n.voiceModelFailIntegrity,
  VoiceModelFailure.storage => l10n.voiceModelFailStorage(voiceModelMegabytes(neededBytes ?? voiceModelDefaultBytes)),
  VoiceModelFailure.engine => l10n.voiceModelFailEngine,
  VoiceModelFailure.unknown || null => l10n.voiceModelFailUnknown,
};

/// A download the person asked for: the card's 下载, 继续下载, 重试 and 重新下载
/// ([again]: the whole model comes again) and the failure notice's 重试. All of
/// them ask the same way before using mobile data. (The download chosen during
/// setup, and one going on after the app was killed, start by themselves: the
/// size was shown when the person chose it.)
Future<void> downloadVoiceModel(BuildContext context, WidgetRef ref, {bool again = false}) async {
  final controller = ref.read(voiceModelProvider.notifier);
  if (await controller.metered()) {
    if (!context.mounted) return;
    final model = ref.read(voiceModelProvider);
    final left = again ? model.totalBytes : (model.totalBytes - model.doneBytes).clamp(0, model.totalBytes);
    final l10n = context.l10n;
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.voiceModelMeteredTitle),
        content: Text(l10n.voiceModelMeteredBody(voiceModelMegabytes(left == 0 ? model.totalBytes : left))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(l10n.commonCancel)),
          FilledButton(
            key: const ValueKey('voice-model-metered-ok'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l10n.voiceModelDownload),
          ),
        ],
      ),
    );
    if (ok != true) return;
  }
  await (again ? controller.redownload() : controller.download());
}

class VoiceSettingsTile extends ConsumerWidget {
  const VoiceSettingsTile({super.key, this.tint = 0});
  final int tint;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsTile(
    key: const ValueKey('settings-voice'),
    icon: AppIcons.voice,
    tint: tint,
    spot: SettingsIndex.entry(SettingsPageId.voice),
    value: Text(voiceModeLabel(context.l10n, wordsForIos ? VoiceMode.system : ref.watch(voiceSettingsProvider))),
    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const VoiceSettingsPage())),
  );
}

class VoiceSettingsPage extends ConsumerStatefulWidget {
  const VoiceSettingsPage({super.key});

  @override
  ConsumerState<VoiceSettingsPage> createState() => _VoiceSettingsPageState();
}

class _VoiceSettingsPageState extends ConsumerState<VoiceSettingsPage> {

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final harmonyLocal = ref.watch(harmonyLocalVoiceProvider);
    final remote = !wordsForIos && ref.watch(activeHostProvider).kind == HostKind.relay;
    final host = remote ? ref.watch(activeConnectionProvider).asData?.value : null;
    final stored = ref.watch(voiceSettingsProvider);
    final settings = ref.read(voiceSettingsProvider.notifier);
    final catalog = host != null ? ref.watch(remoteSpeechCatalogProvider).asData?.value : null;
    final ready = catalog?.selected?.usable == true;
    final selected = remote && stored == VoiceMode.engine && (host == null || !settings.allowsRemote(host.client))
        ? null
        : harmonyLocal
        ? voiceModeOnHarmonyLocal(stored)
        : stored;
    final ohos = ref.watch(operatingSystemProvider) == 'ohos';
    final languages = ohos ? ref.watch(voiceCapabilitiesProvider).value?.languages : null;
    final chineseOnly = languages != null && languages.isNotEmpty && languages.every((l) => l.startsWith('zh'));
    final call = ref.watch(callSettingsProvider);
    final calls = ref.read(callSettingsProvider.notifier);
    return AppPage.list(
      title: l10n.voiceSettingsTitle,
      children: [
        SettingsSection(
          title: l10n.speechReadSection,
          footer: const Text(
            'Only two voices read replies aloud: your Gemini key voice when a Gemini key is saved, '
            'otherwise the Kokoro Hindi/Urdu voice on this phone. No phone robotic voice, no Chinese default voice.',
          ),
          children: [
            const KokoroVoiceCard(),
            SettingsTile(
              key: const ValueKey('speech-voice'),
              icon: AppIcons.readAloud,
              tinted: false,
              spot: SettingsIndex.entry(SettingsPageId.voiceReading),
              title: 'Gemini voice',
              subtitle: 'Used when a Gemini key is saved in Models',
              value: Text(speechVoiceLabel(l10n, ref.watch(speechVoiceSettingsProvider))),
              onTap: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => const CompanionVoicePage(shared: true))),
            ),
          ],
        ),
        SettingsSection(
          title: l10n.voiceModeSection,
          footer: harmonyLocal ? Text(l10n.harmonyVoiceLocalLine, key: const ValueKey('voice-local-line')) : null,
          children: [
            if (wordsForIos)
              SettingsTile(title: voiceModeLabel(l10n, VoiceMode.system), subtitle: l10n.iosVoiceSystemHint),
            if (!wordsForIos)
              for (final mode in VoiceMode.values)
                if (!harmonyLocal || mode != VoiceMode.engine)
                  Semantics(
                    checked: selected == mode,
                    inMutuallyExclusiveGroup: true,
                    child: SettingsTile(
                      key: ValueKey('voice-mode-${mode.name}'),
                      title: voiceModeLabel(l10n, mode),
                      subtitle: switch (mode) {
                        VoiceMode.auto => harmonyLocal ? l10n.harmonyVoiceAutoHint : l10n.voiceModeAutoHint,
                        VoiceMode.deepseek => l10n.voiceModeDeepseekHint,
                        VoiceMode.system =>
                          !ohos
                              ? l10n.voiceModeSystemHint
                              : chineseOnly
                              ? l10n.harmonyVoiceSystemHintChinese
                              : l10n.harmonyVoiceSystemHint,
                        VoiceMode.engine => remote ? l10n.voiceRemoteHint : l10n.voiceModeEngineHint,
                        VoiceMode.cloud => l10n.voiceModeCloudHint,
                      },
                      trailing: SizedBox.square(
                        dimension: 32,
                        child: Icon(selected == mode ? AppIcons.radioOn : AppIcons.radioOff, size: 24),
                      ),
                      onTap: remote && mode == VoiceMode.engine && !ready
                          ? null
                          : () => unawaited(settings.setMode(mode, remote: host?.client)),
                    ),
                  ),
          ],
        ),
        if (!wordsForIos && selected == VoiceMode.cloud) const _CloudAsrForm(),
        if (remote) RemoteSpeechSettings(key: ObjectKey(host?.client), host: host),
        if (!wordsForIos)
          SettingsSection(
            title: l10n.speechLiveSection,
            footer: Text(ohos ? l10n.speechLiveSystemFooter : l10n.speechLiveFooter),
            // HarmonyOS captions use its own recognizer: nothing to download.
            children: [ohos ? const SystemAsrCard() : const StreamingAsrModelCard()],
          ),
        SettingsSection(
          title: l10n.speechCallSection,
          footer: Text(l10n.speechCallFooter),
          children: [
            SettingsTile(
              key: const ValueKey('speech-call-backdrop'),
              title: l10n.speechBackdropTitle,
              value: Text(switch (call.backdrop) {
                CallBackdrop.sea => l10n.speechBackdropSea,
                CallBackdrop.image => l10n.speechBackdropImage,
                CallBackdrop.companion => l10n.speechBackdropCompanion,
              }),
              onTap: () => unawaited(showCallBackdropSheet(context)),
            ),
            SettingsSwitchTile(
              key: const ValueKey('speech-call-barge-in'),
              title: l10n.speechCallBargeIn,
              subtitle: l10n.speechCallBargeInHint,
              value: call.bargeIn,
              onChanged: (on) => unawaited(calls.edit((saved) => saved.copyWith(bargeIn: on))),
            ),
            SettingsSegmentTile<CallPause>(
              key: const ValueKey('speech-call-pause'),
              title: l10n.speechCallPause,
              subtitle: l10n.speechCallPauseHint,
              segments: callPauseSegments(l10n),
              selected: call.pause,
              onChanged: (pause) => unawaited(calls.edit((saved) => saved.copyWith(pause: pause))),
            ),
            SettingsSwitchTile(
              key: const ValueKey('speech-call-spoken'),
              title: l10n.speechCallSpoken,
              subtitle: l10n.speechCallSpokenHint,
              value: call.spoken,
              onChanged: (on) => unawaited(calls.edit((saved) => saved.copyWith(spoken: on))),
            ),
            SettingsSwitchTile(
              key: const ValueKey('speech-call-speaker'),
              title: l10n.speechCallSpeaker,
              subtitle: l10n.speechCallSpeakerHint,
              value: call.speaker,
              onChanged: (on) => unawaited(calls.edit((saved) => saved.copyWith(speaker: on))),
            ),
            SettingsSwitchTile(
              key: const ValueKey('speech-call-cue'),
              title: l10n.speechCallCue,
              subtitle: l10n.speechCallCueHint,
              value: call.cue,
              onChanged: (on) => unawaited(calls.edit((saved) => saved.copyWith(cue: on))),
            ),
            SettingsSwitchTile(
              key: const ValueKey('speech-call-background'),
              title: l10n.speechCallBackground,
              subtitle: l10n.speechCallBackgroundHint,
              value: call.background,
              onChanged: (on) => unawaited(calls.edit((saved) => saved.copyWith(background: on))),
            ),
          ],
        ),
      ],
    );
  }
}

/// The person's own cloud recognizer (OpenAI-compatible): saved as typed.
class _CloudAsrForm extends ConsumerStatefulWidget {
  const _CloudAsrForm();

  @override
  ConsumerState<_CloudAsrForm> createState() => _CloudAsrFormState();
}

class _CloudAsrFormState extends ConsumerState<_CloudAsrForm> {
  final _base = TextEditingController();
  final _key = TextEditingController();
  final _model = TextEditingController();
  late final CloudAsrController _store = ref.read(cloudAsrProvider.notifier);
  Timer? _save;
  bool _filled = false;
  bool _obscure = true;

  @override
  void initState() {
    super.initState();
    unawaited(
      _store.ready().then((s) {
        if (!mounted) return;
        _base.text = s.base;
        _key.text = s.key;
        _model.text = s.model;
        setState(() => _filled = true);
      }),
    );
  }

  CloudAsrSettings get _typed =>
      CloudAsrSettings(base: _base.text.trim(), key: _key.text.trim(), model: _model.text.trim());

  @override
  void dispose() {
    final pending = _save?.isActive ?? false;
    _save?.cancel();
    if (pending) {
      final next = _typed;
      scheduleMicrotask(() => unawaited(_store.update(next)));
    }
    _base.dispose();
    _key.dispose();
    _model.dispose();
    super.dispose();
  }

  void _edited() {
    if (!_filled) return;
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 400), () => unawaited(_store.update(_typed)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget field(TextEditingController c, String hint, {bool secret = false, bool url = false}) => TextField(
      controller: c,
      // Not before the saved values are in: they would replace what was typed.
      enabled: _filled,
      onChanged: (_) => _edited(),
      obscureText: secret && _obscure,
      obscuringCharacter: '•',
      autocorrect: false,
      enableSuggestions: !secret,
      enableIMEPersonalizedLearning: !secret,
      keyboardType: secret ? TextInputType.visiblePassword : (url ? TextInputType.url : TextInputType.text),
      decoration: InputDecoration(
        hintText: hint,
        suffixIcon: secret
            ? IconButton(
                tooltip: _obscure ? l10n.engineFieldShow : l10n.commonHide,
                icon: Icon(_obscure ? AppIcons.showSecret : AppIcons.hideSecret, size: 20),
                onPressed: () => setState(() => _obscure = !_obscure),
              )
            : null,
      ),
    );
    return SettingsSection(
      key: const ValueKey('voice-cloud-form'),
      title: l10n.voiceCloudSection,
      footer: Text(l10n.voiceCloudFooter),
      children: [
        FormFieldGroup(
          children: [
            FormFieldBlock(
              label: l10n.companionVoiceBase,
              helper: l10n.voiceCloudBaseHelper,
              child: field(_base, 'https://api.siliconflow.cn/v1', url: true),
            ),
            FormFieldBlock(label: 'API Key', child: field(_key, 'sk-…', secret: true)),
            FormFieldBlock(
              label: l10n.companionVoiceModel,
              helper: l10n.voiceCloudModelHelper,
              child: field(_model, 'FunAudioLLM/SenseVoiceSmall'),
            ),
          ],
        ),
      ],
    );
  }
}

/// The model's status, progress and actions, inside the settings card.
class SystemAsrCard extends ConsumerWidget {
  const SystemAsrCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final probe = ref.watch(ohosStreamingAsrReadyProvider);
    final (status, statusColor, note) = switch (probe) {
      AsyncData(value: SystemAsrReadiness.ready) => (
        l10n.voiceModelReady,
        colors.success,
        l10n.speechLiveSystemReadyNote,
      ),
      AsyncData(value: SystemAsrReadiness.busy) => (
        l10n.speechLiveSystemBusy,
        theme.colorScheme.onSurfaceVariant,
        l10n.speechLiveSystemBusyNote,
      ),
      AsyncError(:final error) => (l10n.voiceModelFailed, colors.danger, l10n.speechLiveSystemFailedNote('$error')),
      _ => ('', colors.textTertiary, null),
    };
    final retry = probe is AsyncError || probe.value == SystemAsrReadiness.busy;
    return Padding(
      key: const ValueKey('live-system-card'),
      padding: const EdgeInsets.fromLTRB(SettingsMetrics.inset, 14, SettingsMetrics.inset, SettingsMetrics.inset),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(child: Text(l10n.speechLiveSystemName, style: settingsTitleStyle(context))),
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  status,
                  textAlign: TextAlign.end,
                  style: theme.textTheme.bodyMedium?.copyWith(color: statusColor),
                ),
              ),
            ],
          ),
          if (note != null) ...[
            const SizedBox(height: 6),
            Text(note, style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
          ],
          if (retry) ...[
            const SizedBox(height: 14),
            OutlinedButton(
              key: const ValueKey('live-system-retry'),
              onPressed: () => ref.invalidate(ohosStreamingAsrReadyProvider),
              child: Text(l10n.commonRetry),
            ),
          ],
        ],
      ),
    );
  }
}

class StreamingAsrModelCard extends ConsumerWidget {
  const StreamingAsrModelCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    // The download you watched finished: live captions are ready.
    ref.listen(streamingAsrModelProvider.select((m) => m.status), (before, now) {
      if (now == StreamingAsrModelStatus.ready &&
          (before == StreamingAsrModelStatus.downloading || before == StreamingAsrModelStatus.verifying)) {
        Feel.finished();
      }
    });
    final model = ref.watch(streamingAsrModelProvider);
    final controller = ref.read(streamingAsrModelProvider.notifier);
    final total = voiceModelMegabytes(model.totalBytes);
    final partial = model.doneBytes > 0 && model.doneBytes < model.totalBytes;
    final (status, statusColor) = switch (model.status) {
      StreamingAsrModelStatus.checking ||
      StreamingAsrModelStatus.cancelling ||
      StreamingAsrModelStatus.deleting => ('', colors.textTertiary),
      StreamingAsrModelStatus.absent => (l10n.voiceModelAbsent, theme.colorScheme.onSurfaceVariant),
      StreamingAsrModelStatus.downloading => ('${(model.fraction * 100).floor()}%', theme.colorScheme.onSurfaceVariant),
      StreamingAsrModelStatus.verifying => (l10n.voiceModelPreparing, theme.colorScheme.onSurfaceVariant),
      StreamingAsrModelStatus.ready when model.blocked => (l10n.speechLiveBlocked, colors.danger),
      StreamingAsrModelStatus.ready => (l10n.voiceModelReady, colors.success),
      StreamingAsrModelStatus.failed => (l10n.voiceModelFailed, colors.danger),
    };
    final note = switch (model.status) {
      StreamingAsrModelStatus.ready when model.blocked => l10n.speechLiveBlockedNote,
      StreamingAsrModelStatus.ready => l10n.speechLiveReadyNote(total),
      StreamingAsrModelStatus.downloading ||
      StreamingAsrModelStatus.absent when partial => l10n.voiceModelBytes(voiceModelMegabytes(model.doneBytes), total),
      StreamingAsrModelStatus.absent || StreamingAsrModelStatus.failed => l10n.speechLiveAbsentNote(total),
      _ => null,
    };
    final Widget? action = switch (model.status) {
      StreamingAsrModelStatus.absent || StreamingAsrModelStatus.failed => FilledButton(
        key: const ValueKey('live-model-download'),
        onPressed: () => unawaited(controller.download()),
        child: Text(partial ? l10n.voiceModelResume : l10n.voiceModelDownload),
      ),
      StreamingAsrModelStatus.downloading || StreamingAsrModelStatus.verifying => OutlinedButton(
        key: const ValueKey('live-model-cancel'),
        onPressed: () => unawaited(controller.cancel()),
        child: Text(l10n.commonCancel),
      ),
      StreamingAsrModelStatus.ready => OutlinedButton(
        key: const ValueKey('live-model-delete'),
        style: OutlinedButton.styleFrom(foregroundColor: colors.danger),
        onPressed: () => unawaited(_delete(context, controller)),
        child: Text(l10n.commonDelete),
      ),
      _ => null,
    };
    return Padding(
      key: const ValueKey('live-model-card'),
      padding: const EdgeInsets.fromLTRB(SettingsMetrics.inset, 14, SettingsMetrics.inset, SettingsMetrics.inset),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(child: Text(l10n.speechLiveName, style: settingsTitleStyle(context))),
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  status,
                  textAlign: TextAlign.end,
                  style: theme.textTheme.bodyMedium?.copyWith(color: statusColor),
                ),
              ),
            ],
          ),
          if (model.status == StreamingAsrModelStatus.downloading ||
              model.status == StreamingAsrModelStatus.verifying) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: AppShape.radiusXs,
              child: LinearProgressIndicator(
                value: model.status == StreamingAsrModelStatus.downloading ? model.fraction : null,
                minHeight: 4,
              ),
            ),
          ],
          if (note != null) ...[
            const SizedBox(height: 6),
            Text(note, style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary)),
          ],
          if (action != null) ...[const SizedBox(height: 14), action],
        ],
      ),
    );
  }

  static Future<void> _delete(BuildContext context, StreamingAsrModelController controller) async {
    final l10n = context.l10n;
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.speechLiveDeleteTitle),
        content: Text(l10n.speechLiveDeleteBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(l10n.commonCancel)),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: DshColors.of(dialog).danger,
              foregroundColor: DshColors.of(dialog).onDanger,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l10n.commonDelete),
          ),
        ],
      ),
    );
    if (ok != true) return;
    Feel.thud();
    await controller.delete();
  }
}

/// One or two equal-width buttons: side by side when every label fits its
/// half, otherwise stacked full width (narrow screens, large text).
class _Actions extends StatelessWidget {
  const _Actions({super.key, required this.labels, required this.children});

  final List<String> labels;
  final List<Widget> children;

  /// A Material 3 button's own side padding, both sides.
  static const _buttonPadding = 48.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final style = Theme.of(context).textTheme.labelLarge;
      final scaler = MediaQuery.textScalerOf(context);
      final half = (constraints.maxWidth - 12.0) / 2;
      final fits =
          children.length < 2 ||
          labels.every((label) {
            final painter = TextPainter(
              text: TextSpan(text: label, style: style),
              textDirection: Directionality.of(context),
              textScaler: scaler,
              maxLines: 1,
            )..layout();
            final width = painter.width;
            painter.dispose();
            return width + _buttonPadding <= half;
          });
      if (fits) {
        return Row(
          children: [
            for (final (i, button) in children.indexed) ...[
              if (i > 0) const SizedBox(width: 12.0),
              Expanded(child: button),
            ],
          ],
        );
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: children);
    },
  );
}

/// The Kokoro Hindi/Urdu voice: size, download progress, retry, delete.
/// It downloads itself on first read-aloud use; this card is where its state
/// is seen and controlled.
class KokoroVoiceCard extends ConsumerWidget {
  const KokoroVoiceCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final model = ref.watch(kokoroModelProvider);
    final controller = ref.read(kokoroModelProvider.notifier);
    final sizeMb = (kokoroDownloadBytes / 1048576).round();
    final doneMb = (model.doneBytes / 1048576).round();
    final (status, statusColor) = switch (model.status) {
      KokoroStatus.absent => ('Not downloaded', theme.colorScheme.onSurfaceVariant),
      KokoroStatus.downloading => ('Downloading ${(model.fraction * 100).floor()}%', theme.colorScheme.onSurfaceVariant),
      KokoroStatus.extracting => ('Preparing…', theme.colorScheme.onSurfaceVariant),
      KokoroStatus.ready => ('Ready', colors.success),
      KokoroStatus.failed => ('Download failed', colors.danger),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(SettingsMetrics.inset, 14, SettingsMetrics.inset, SettingsMetrics.inset),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Kokoro Hindi/Urdu voice',
                  style: theme.textTheme.bodyLarge?.copyWith(fontSize: 15, height: 1.4),
                ),
              ),
              Text(status, style: theme.textTheme.bodySmall?.copyWith(color: statusColor)),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            switch (model.status) {
              KokoroStatus.absent =>
                '$sizeMb MB one-time download from sherpa-onnx (GitHub), then it speaks offline. '
                    'It downloads itself the first time you tap listen.',
              KokoroStatus.downloading => '$doneMb MB of $sizeMb MB downloaded.',
              KokoroStatus.extracting => 'Download complete, preparing the voice…',
              KokoroStatus.ready => 'On this phone, works offline. Read-aloud uses it when no Gemini key is saved.',
              KokoroStatus.failed => model.error ?? 'Download failed. Tap Retry.',
            },
            style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary, height: 1.35),
          ),
          if (model.busy) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(value: model.status == KokoroStatus.extracting ? null : model.fraction),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonal(
                  onPressed: model.busy || model.ready ? null : () => unawaited(controller.ensure()),
                  child: Text(
                    switch (model.status) {
                      KokoroStatus.absent => 'Download ($sizeMb MB)',
                      KokoroStatus.failed => 'Retry download',
                      KokoroStatus.ready => 'Downloaded',
                      _ => 'Downloading…',
                    },
                  ),
                ),
              ),
              if (model.ready) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => unawaited(controller.delete()),
                    child: const Text('Delete'),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
