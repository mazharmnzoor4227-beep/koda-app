import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../companion/companion_voice.dart';
import '../../companion/companion_voice_source.dart';
import '../../secrets/secure_storage.dart';
import '../../speech/call/gemini_live_call.dart';
import '../../speech/call/voice_call.dart' show CallPhase;
import '../../speech/deepseek_speech.dart';
import '../../speech/read_aloud.dart';
import '../../speech/speech_audio.dart';
import '../../speech/speech_out.dart';
import '../../speech/speech_settings.dart';
import '../../state/chat_latency.dart';
import '../../state/phone_state.dart';
import '../../state/provider_presets.dart';
import '../../state/shared_gemini_key.dart';
import '../../voice/voice_bridge.dart';
import '../providers/provider_form_page.dart';
import '../shell/koda_painter.dart';
import '../theme/motion.dart';
import 'call/call_visuals.dart';

const _kGeminiLiveModelStorage = 'koda_gemini_live_model';

const _liveModels = <String>[
  'models/gemini-2.5-flash-native-audio-preview-12-2025',
  'models/gemini-live-2.5-flash-native-audio',
  'models/gemini-2.5-flash-native-audio-preview-09-2025',
  'models/gemini-live-2.5-flash-preview',
];

class GeminiLiveCallPage extends ConsumerStatefulWidget {
  const GeminiLiveCallPage({super.key, this.initialApiKey});

  final String? initialApiKey;

  @override
  ConsumerState<GeminiLiveCallPage> createState() => _GeminiLiveCallPageState();
}

class _GeminiLiveCallPageState extends ConsumerState<GeminiLiveCallPage> {
  final _storage = const AppSecureStorage();

  /// The original DSH Go call light (call/call_visuals.dart): the glass orb
  /// in the middle, its field behind and the glow round the screen's edge,
  /// driven by the same clock and state as the voice call page.
  final _scene = CallScene();
  bool _still = false;

  void _tick(double seconds) {
    final call = _call;
    _scene.tick(
      seconds,
      phase: switch (call?.phase ?? GeminiLivePhase.idle) {
        GeminiLivePhase.connecting => CallPhase.starting,
        GeminiLivePhase.live => CallPhase.hearing,
        GeminiLivePhase.speaking => CallPhase.speaking,
        GeminiLivePhase.error || GeminiLivePhase.ended => CallPhase.ended,
        GeminiLivePhase.idle => CallPhase.listening,
      },
      mic: call?.level ?? 0,
      voice: call?.level ?? 0,
      isMuted: call?.muted ?? false,
      still: _still,
    );
  }

  GeminiLiveCallController? _call;
  String? _apiKey;
  String _selectedModel = _liveModels.first;
  String _selectedVoice = kGeminiPresetVoices.first.id;
  bool _loadingKey = true;
  bool _needsKey = false;
  bool _triedFallbackModel = false;
  SpeechOut? _previewOut;
  StreamSubscription<SpeechOutEvent>? _previewSub;
  String? _previewVoiceId;
  bool _previewLoading = false;
  String? _previewError;
  bool _a11yOk = true;
  bool _overlayOk = true;
  bool _batteryOk = true;
  bool _shizukuOk = false;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
    unawaited(_refreshReadiness());
  }

  Future<void> _refreshReadiness() async {
    try {
      final status = await const MethodChannel('dsh/wake_word').invokeMapMethod<String, Object?>('status');
      if (!mounted || status == null) return;
      setState(() {
        _a11yOk = status['accessibilityEnabled'] == true && status['accessibilityConnected'] == true;
        _overlayOk = status['overlayPermission'] == true;
        _batteryOk = status['batteryExempt'] == true;
        _shizukuOk = status['shizukuGranted'] == true;
      });
    } catch (_) {}
  }

  Future<void> _openMissingSetting(String method) async {
    try {
      await const MethodChannel('dsh/wake_word').invokeMethod<bool>(method);
      await Future<void>.delayed(const Duration(seconds: 1));
      if (mounted) unawaited(_refreshReadiness());
    } catch (_) {}
  }

  Future<void> _init() async {
    String? savedKey = widget.initialApiKey?.trim();
    if (savedKey == null || savedKey.isEmpty) {
      savedKey = await ref.read(sharedGeminiKeyProvider.future);
    }
    final savedModel = (await _storage.read(key: _kGeminiLiveModelStorage))?.trim();
    if (savedModel != null && _liveModels.contains(savedModel)) {
      _selectedModel = savedModel;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedVoice = prefs.getString(kGeminiLiveVoicePrefKey)?.trim();
      final voiceSettings = await ref.read(speechVoiceSettingsProvider.notifier).ready();
      final readAloudVoice = voiceSettings.presetVoices['gemini']?.trim();
      final candidate = (savedVoice != null && savedVoice.isNotEmpty) ? savedVoice : readAloudVoice;
      if (candidate != null && kGeminiPresetVoices.any((v) => v.id == candidate)) {
        _selectedVoice = candidate;
      }
    } catch (_) {}
    if (!mounted) return;
    _apiKey = savedKey;
    if (savedKey != null && savedKey.isNotEmpty) {
      _loadingKey = false;
      _needsKey = false;
      setState(() {});
      await _startCall(savedKey, model: _selectedModel, allowFallbackRetry: true);
    } else {
      setState(() {
        _loadingKey = false;
        _needsKey = true;
      });
    }
  }

  Future<void> _startCall(String key, {required String model, required bool allowFallbackRetry}) async {
    // Ask for the microphone up front (the controller only reports a denial);
    // native re-checks before opening capture either way.
    await MethodChannelVoiceBridge().requestPermission();
    if (!mounted) return;
    ref.read(readAloudProvider.notifier).stop();
    ref.read(liveCallActiveProvider.notifier).setActive(true);
    _call?.dispose();
    _triedFallbackModel = !allowFallbackRetry;
    _stopPreview();
    final controller = GeminiLiveCallController(
      apiKey: key,
      model: model,
      voiceName: _selectedVoice,
    );
    bool recordedConnect = false;
    controller.addListener(() {
      if (!mounted) return;
      if (!recordedConnect && controller.phase == GeminiLivePhase.live && controller.connectMs != null) {
        recordedConnect = true;
        ref.read(chatLatencyProvider.notifier).record(
          ChatLatencySample(
            kind: 'live_call',
            recordedAt: DateTime.now(),
            route: model.replaceFirst('models/', ''),
            completeMs: controller.connectMs,
          ),
        );
      }
      if (controller.phase == GeminiLivePhase.error && !controller.setupDone && !_triedFallbackModel) {
        final nextIndex = (_liveModels.indexOf(model) + 1) % _liveModels.length;
        final nextModel = _liveModels[nextIndex];
        if (nextModel != model) {
          _triedFallbackModel = true;
          _selectedModel = nextModel;
          unawaited(_storage.write(key: _kGeminiLiveModelStorage, value: nextModel));
          unawaited(_startCall(key, model: nextModel, allowFallbackRetry: false));
          return;
        }
      }
      setState(() {});
    });
    setState(() {
      _call = controller;
      _needsKey = false;
    });
    await controller.start();
  }

  Future<void> _openGeminiSetup() async {
    final savedId = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) => const ProviderFormPage(initialPreset: FreeProviderPreset.gemini),
      ),
    );
    if (!mounted || savedId == null) return;
    ref.invalidate(sharedGeminiKeyProvider);
    final freshKey = await ref.read(sharedGeminiKeyProvider.future);
    if (!mounted || freshKey == null || freshKey.isEmpty) return;
    _apiKey = freshKey;
    await _startCall(freshKey, model: _selectedModel, allowFallbackRetry: true);
  }

  Future<void> _selectVoice(String voiceId) async {
    setState(() => _selectedVoice = voiceId);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kGeminiLiveVoicePrefKey, voiceId);
      final notifier = ref.read(speechVoiceSettingsProvider.notifier);
      final current = await notifier.ready();
      await notifier.update(
        current.copyWith(
          preset: 'gemini',
          presetVoices: {...current.presetVoices, 'gemini': voiceId},
        ),
      );
    } catch (_) {}
  }

  void _stopPreview() {
    final out = _previewOut;
    _previewOut = null;
    unawaited(_previewSub?.cancel());
    _previewSub = null;
    out?.stop();
    if (mounted) {
      setState(() {
        _previewVoiceId = null;
        _previewLoading = false;
      });
    }
  }

  Future<void> _previewVoice(String voiceId) async {
    if (_previewVoiceId == voiceId) {
      _stopPreview();
      return;
    }
    _stopPreview();
    setState(() {
      _previewVoiceId = voiceId;
      _previewLoading = true;
      _previewError = null;
    });
    try {
      final current = await ref.read(speechVoiceSettingsProvider.notifier).ready();
      final key = _apiKey?.trim();
      var previewSettings = current;
      if (key != null && key.isNotEmpty) {
        final style = current.presetStyle.trim().isEmpty ? companionVoiceStyleDefault : current.presetStyle.trim();
        previewSettings = companionVoicePreset('gemini').build(current, key, voiceId, style);
      } else {
        previewSettings = current.copyWith(source: CompanionVoiceSource.system);
      }
      final speaker = ref.read(speechSpeakerProvider);
      if (previewSettings.source != CompanionVoiceSource.deepseek && !await speaker.ready(previewSettings)) {
        previewSettings = previewSettings.copyWith(source: CompanionVoiceSource.system);
      }
      if (!mounted || _previewVoiceId != voiceId) return;
      final out = speechOutFor(
        previewSettings,
        deepseek: ref.read(deepSeekSpeechProvider),
        audio: ref.read(speechAudioProvider),
        speaker: speaker,
        gap: ref.read(deepSeekSpeechGapProvider),
      );
      _previewOut = out;
      _previewSub = out.events.listen((ev) {
        if (!identical(_previewOut, out) || !mounted) return;
        switch (ev) {
          case SpeechOutStarted():
            setState(() => _previewLoading = false);
          case SpeechOutDone():
            _stopPreview();
          case SpeechOutFailed(:final error):
            _stopPreview();
            if (mounted) {
              setState(() => _previewError = 'Preview failed for $voiceId: $error');
            }
          case SpeechOutLevel():
            break;
        }
      });
      out
        ..add('Namaste Mazhar, main $voiceId hoon. Aaj main aapki kya madad karoon?')
        ..finish();
    } catch (e) {
      _stopPreview();
      if (mounted) {
        setState(() => _previewError = 'Preview error: $e');
      }
    }
  }

  @override
  void dispose() {
    _stopPreview();
    ref.read(liveCallActiveProvider.notifier).setActive(false);
    _call?.dispose();
    _scene.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(
      phoneProvider.select((s) => s.loaded && !s.status.enabled),
      (wasOff, isOff) {
        if (wasOff != true && isOff && _call != null && _call!.phase != GeminiLivePhase.ended) {
          unawaited(_call!.hangUp());
          ref.read(liveCallActiveProvider.notifier).setActive(false);
          if (mounted) Navigator.of(context).maybePop();
        }
      },
    );
    final call = _call;
    final phase = call?.phase ?? GeminiLivePhase.idle;
    _still = AppMotion.reduced(context);
    final palette = CallPalette.of(Theme.of(context).colorScheme, light: false);

    // Back must not kill a live call (dispose hangs up): he leaves with Home /
    // app switch and the call + phone control keep running behind other apps;
    // the End button is the way out.
    return PopScope(
      canPop: phase == GeminiLivePhase.idle || phase == GeminiLivePhase.error || phase == GeminiLivePhase.ended,
      child: Scaffold(
      backgroundColor: const Color(0xFF090B10),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text('Gemini Live Call', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        actions: [
          IconButton(
            tooltip: 'Live model & Gemini key',
            icon: const Icon(Icons.tune_rounded),
            onPressed: () => setState(() => _needsKey = !_needsKey),
          ),
        ],
      ),
      body: CallClock(
        onTick: _tick,
        child: Stack(
          fit: StackFit.expand,
          children: [
            CallField(scene: _scene, palette: palette),
            CallEdgeGlow(scene: _scene, palette: palette),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                child: _loadingKey
                    ? const Center(child: CircularProgressIndicator())
                    : _needsKey
                        ? _buildKeySetup()
                        : _buildLiveCall(call, phase, palette),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _buildKeySetup() {
    final hasKey = (_apiKey ?? '').isNotEmpty;
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: const Color(0xFF14171E),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white12),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  hasKey ? 'Gemini Live Call Settings' : 'Gemini Key Required',
                  style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Text(
                  hasKey
                      ? 'Using your saved Gemini key from Models > Gemini.'
                      : 'Save a free Gemini API key once in Models > Gemini — Live Call, Chat, and Read-Aloud all share it.',
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: _selectedModel,
                  dropdownColor: const Color(0xFF14171E),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: const Color(0xFF090B10),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  items: [
                    for (final m in _liveModels)
                      DropdownMenuItem(value: m, child: Text(m.replaceFirst('models/', ''))),
                  ],
                  onChanged: (v) {
                    if (v != null) {
                      setState(() => _selectedModel = v);
                      unawaited(_storage.write(key: _kGeminiLiveModelStorage, value: v));
                    }
                  },
                ),
                const SizedBox(height: 16),
                const Text(
                  'Voice (Free Gemini Presets · Synced with Read-Aloud)',
                  style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF090B10),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white10),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (int i = 0; i < kGeminiPresetVoices.length; i++) ...[
                        if (i > 0) const Divider(height: 1, color: Colors.white10),
                        _VoicePresetRow(
                          voice: kGeminiPresetVoices[i],
                          selected: _selectedVoice == kGeminiPresetVoices[i].id,
                          previewing: _previewVoiceId == kGeminiPresetVoices[i].id,
                          loading: _previewVoiceId == kGeminiPresetVoices[i].id && _previewLoading,
                          onSelect: () => unawaited(_selectVoice(kGeminiPresetVoices[i].id)),
                          onPreview: () => unawaited(_previewVoice(kGeminiPresetVoices[i].id)),
                        ),
                      ],
                    ],
                  ),
                ),
                if (_previewError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _previewError!,
                    style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 12),
                  ),
                ],
                const SizedBox(height: 16),
                if (hasKey)
                  FilledButton(
                    onPressed: () => unawaited(_startCall(_apiKey!, model: _selectedModel, allowFallbackRetry: true)),
                    style: FilledButton.styleFrom(
                      backgroundColor: KodaArt.kodaBlue,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('Start Direct Live Call'),
                  ),
                if (hasKey) const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: _openGeminiSetup,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: KodaArt.kodaCyan,
                    side: const BorderSide(color: Colors.white24),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: Text(hasKey ? 'Update Key in Models > Gemini' : 'Add Gemini Key in Models'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLiveCall(GeminiLiveCallController? call, GeminiLivePhase phase, CallPalette palette) {
    return Column(
      children: [
        const Spacer(),
        if (!_a11yOk || !_overlayOk || !_batteryOk) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF231618),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.amberAccent.withValues(alpha: 0.45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  !_a11yOk
                      ? 'Accessibility Service is OFF — Phone Control needs it to read and tap screens.'
                      : !_overlayOk
                          ? 'Display Over Other Apps is OFF — KODA needs it for confirmation overlays.'
                          : 'Battery optimization is restricting KODA — exempt it so voice & accessibility stay alive.',
                  style: const TextStyle(color: Colors.amberAccent, fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: _refreshReadiness,
                      child: const Text('Recheck', style: TextStyle(color: Colors.white70, fontSize: 12)),
                    ),
                    const SizedBox(width: 6),
                    FilledButton(
                      onPressed: () => unawaited(
                        _openMissingSetting(
                          !_a11yOk
                              ? 'openAccessibilitySettings'
                              : !_overlayOk
                                  ? 'openOverlaySettings'
                                  : 'requestBatteryOptimization',
                        ),
                      ),
                      child: const Text('Open Setting', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ] else if (!_shizukuOk) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Ready for on-screen control (Shizuku optional, not granted)',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 11),
            ),
          ),
        ],
        CallLight(
          scene: _scene,
          palette: palette,
          size: math.min(340.0, MediaQuery.sizeOf(context).width * 0.86),
        ),
        const SizedBox(height: 20),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: const Color(0xFF14171E),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.white12),
          ),
          child: Text(
            call?.statusText ?? 'Connecting…',
            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w500),
          ),
        ),
        if ((call?.liveTranscript ?? '').isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            call!.liveTranscript,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 14),
          ),
        ],
        if (phase == GeminiLivePhase.error && call?.errorMessage != null) ...[
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TextButton(
                onPressed: () {
                  final key = _apiKey;
                  if (key != null && key.isNotEmpty) {
                    unawaited(_startCall(key, model: _selectedModel, allowFallbackRetry: true));
                  } else {
                    setState(() => _needsKey = true);
                  }
                },
                child: const Text('Retry', style: TextStyle(color: KodaArt.kodaCyan)),
              ),
              TextButton(
                onPressed: _openGeminiSetup,
                child: const Text('Check Models > Gemini', style: TextStyle(color: Colors.white70)),
              ),
            ],
          ),
        ],
        const Spacer(),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            _CallActionBtn(
              icon: (call?.muted ?? false) ? Icons.mic_off_rounded : Icons.mic_rounded,
              label: (call?.muted ?? false) ? 'Unmute' : 'Mute',
              active: call?.muted ?? false,
              onTap: () => call?.toggleMute(),
            ),
            _CallActionBtn(
              icon: Icons.call_end_rounded,
              label: 'End',
              danger: true,
              onTap: () async {
                await call?.hangUp();
                if (mounted) Navigator.of(context).pop();
              },
            ),
            _CallActionBtn(
              icon: (call?.speaker ?? true) ? Icons.volume_up_rounded : Icons.hearing_rounded,
              label: (call?.speaker ?? true) ? 'Speaker' : 'Earpiece',
              active: call?.speaker ?? true,
              onTap: () => call?.toggleSpeaker(),
            ),
          ],
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}

class _VoicePresetRow extends StatelessWidget {
  const _VoicePresetRow({
    required this.voice,
    required this.selected,
    required this.previewing,
    required this.loading,
    required this.onSelect,
    required this.onPreview,
  });

  final GeminiPresetVoice voice;
  final bool selected;
  final bool previewing;
  final bool loading;
  final VoidCallback onSelect;
  final VoidCallback onPreview;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onSelect,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: Row(
          children: [
            Icon(
              selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
              color: selected ? KodaArt.kodaCyan : Colors.white38,
              size: 18,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        voice.id,
                        style: TextStyle(
                          color: selected ? Colors.white : Colors.white70,
                          fontSize: 13.5,
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        voice.tone,
                        style: const TextStyle(color: Colors.white54, fontSize: 11.5),
                      ),
                    ],
                  ),
                  Text(
                    voice.hint,
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 34,
              height: 34,
              child: IconButton(
                tooltip: previewing ? 'Stop preview' : 'Preview ${voice.id}',
                padding: EdgeInsets.zero,
                onPressed: onPreview,
                icon: loading
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white70),
                      )
                    : Icon(
                        previewing ? Icons.stop_rounded : Icons.play_arrow_rounded,
                        color: previewing ? KodaArt.kodaCyan : Colors.white70,
                        size: 20,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CallActionBtn extends StatelessWidget {
  const _CallActionBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final bg = danger
        ? const Color(0xFFEF4444)
        : (active ? KodaArt.kodaBlue : const Color(0xFF1A1F2B));
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(32),
          child: Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
            child: Icon(icon, color: Colors.white, size: 26),
          ),
        ),
        const SizedBox(height: 6),
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
      ],
    );
  }
}
