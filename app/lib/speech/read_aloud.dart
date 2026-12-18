// Read-aloud: one reply read aloud at a time, from the button under it, in
// EVERY chat — main chat and every agent chat share this one controller and
// the same AssistantMessage action row, so a newly installed agent gets it
// automatically. Tapping the one being read stops it; starting another,
// sending a message, or leaving the conversation stops it too.
//
// Only two voices may speak, by the owner's order: the Gemini key voice when
// a Gemini key is saved, else the on-device Kokoro Hindi/Urdu voice (which
// downloads itself on first use). The phone's robotic TTS and the old
// Chinese default voice never speak here — not even as a fallback. When
// neither voice is available, the failure is shown with a retry.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../companion/companion_voice.dart';
import '../companion/companion_voice_source.dart';
import '../state/provider_keys.dart';
import '../state/providers_state.dart';
import '../state/shared_gemini_key.dart';
import 'call/gemini_live_call.dart' show kGeminiLiveVoicePrefKey;
import 'deepseek_speech.dart';
import 'kokoro_voice.dart';
import 'speech_audio.dart';
import 'speech_out.dart';
import 'speech_settings.dart';

enum ReadAloudPhase { idle, downloading, loading, playing }

class ReadAloudState {
  const ReadAloudState({this.id, this.phase = ReadAloudPhase.idle, this.progress, this.voice});

  /// The reply being read (its message id), or null.
  final String? id;
  final ReadAloudPhase phase;

  /// Kokoro model download progress (0–1) while [phase] is downloading.
  final double? progress;

  /// Which voice is speaking: 'Gemini' or 'Kokoro'.
  final String? voice;

  ReadAloudPhase phaseOf(String messageId) => messageId == id ? phase : ReadAloudPhase.idle;
}

class ReadAloudController extends Notifier<ReadAloudState> {
  SpeechOut? _out;

  /// Goes up with every start and stop: a start that waited across one gives up.
  int _run = 0;
  StreamSubscription<SpeechOutEvent>? _sub;

  @override
  ReadAloudState build() {
    ref.onDispose(() {
      _out?.stop();
      unawaited(_sub?.cancel());
    });
    return const ReadAloudState();
  }

  /// Reads [markdown] (the reply [messageId]) aloud, or stops it when it is
  /// the one being read. [onError] hears why it could not — never silence —
  /// and [onNotice] hears one-line progress (the Kokoro download).
  Future<void> toggle(
    String messageId,
    String markdown, {
    void Function(Object error)? onError,
    void Function(String notice)? onNotice,
  }) async {
    final reading = state.id;
    stop();
    if (reading == messageId) return;
    if (ref.read(liveCallActiveProvider)) {
      onError?.call('Live call is on — end the call, then tap listen again.');
      return;
    }
    // Keys and tokens were masked by the caller (readAloudReply).
    final text = speakable(markdown);
    if (text.isEmpty) {
      onError?.call('Nothing to read in this reply.');
      return;
    }
    state = ReadAloudState(id: messageId, phase: ReadAloudPhase.loading);
    final run = ++_run;
    bool stale() => run != _run || !ref.mounted;
    if (ref.read(liveCallActiveProvider)) {
      state = const ReadAloudState();
      onError?.call('Live call is on — end the call, then tap listen again.');
      return;
    }

    // 1) Gemini key saved: the Gemini voice (Hindi/Urdu preset).
    final sharedKey = await resolveSharedGeminiKey(
      backend: ref.read(providerBackendProvider),
      vault: ref.read(providerKeyVaultProvider),
    );
    if (stale()) return;
    if (sharedKey != null && sharedKey.isNotEmpty) {
      final settings = await ref.read(speechVoiceSettingsProvider.notifier).ready();
      if (stale()) return;
      var voice = settings.presetVoices['gemini']?.trim();
      if (voice == null || voice.isEmpty) {
        try {
          voice = (await SharedPreferences.getInstance()).getString(kGeminiLiveVoicePrefKey)?.trim();
        } catch (_) {}
      }
      final style = settings.presetStyle.trim().isEmpty ? companionVoiceStyleDefault : settings.presetStyle.trim();
      final gemini = companionVoicePreset('gemini').build(
        settings,
        sharedKey,
        (voice != null && voice.isNotEmpty) ? voice : 'Kore',
        style,
      );
      final speaker = ref.read(speechSpeakerProvider);
      // No phone-voice fallback: a Gemini failure is an error with retry.
      speaker.phoneFallback = false;
      if (!await speaker.ready(gemini)) {
        if (stale()) return;
        state = const ReadAloudState();
        onError?.call('Gemini voice is not set up. Check the Gemini key in Models, then tap Retry.');
        return;
      }
      if (stale()) return;
      state = ReadAloudState(id: messageId, phase: ReadAloudPhase.loading, voice: 'Gemini');
      _speak(
        messageId,
        text,
        speechOutFor(
          gemini,
          deepseek: ref.read(deepSeekSpeechProvider),
          audio: ref.read(speechAudioProvider),
          speaker: speaker,
          gap: ref.read(deepSeekSpeechGapProvider),
        ),
        onError,
      );
      return;
    }

    // 2) No Gemini key: Kokoro, downloading itself on first use.
    final kokoro = ref.read(kokoroModelProvider.notifier);
    if (!ref.read(kokoroModelProvider).ready) {
      onNotice?.call(
        'Downloading Kokoro Hindi/Urdu voice (${(kokoroDownloadBytes / 1048576).round()} MB, one time)…',
      );
      state = ReadAloudState(id: messageId, phase: ReadAloudPhase.downloading, progress: 0, voice: 'Kokoro');
      final progressSub = ref.listenManual(kokoroModelProvider, (_, next) {
        if (!stale() && state.id == messageId && next.busy) {
          state = ReadAloudState(
            id: messageId,
            phase: ReadAloudPhase.downloading,
            progress: next.fraction,
            voice: 'Kokoro',
          );
        }
      });
      final dir = await kokoro.ensure();
      progressSub.close();
      if (stale()) return;
      if (dir == null) {
        state = const ReadAloudState();
        onError?.call(
          ref.read(kokoroModelProvider).error ??
              'Kokoro voice download failed. Check internet and tap Retry.',
        );
        return;
      }
      _speakKokoro(messageId, text, dir.path, onError);
      return;
    }
    final dir = await kokoro.ensure();
    if (stale()) return;
    if (dir == null) {
      state = const ReadAloudState();
      onError?.call('Kokoro voice is not available. Tap Retry.');
      return;
    }
    _speakKokoro(messageId, text, dir.path, onError);
  }

  void _speakKokoro(String messageId, String text, String dir, void Function(Object error)? onError) {
    state = ReadAloudState(id: messageId, phase: ReadAloudPhase.loading, voice: 'Kokoro');
    _speak(
      messageId,
      text,
      KokoroOut(dir, ref.read(companionVoiceProvider), ref.read(companionVoiceFolderProvider)),
      onError,
    );
  }

  void _speak(String messageId, String text, SpeechOut out, void Function(Object error)? onError) {
    _out = out;
    _sub = out.events.listen((event) {
      if (!identical(_out, out)) return;
      switch (event) {
        case SpeechOutStarted():
          state = ReadAloudState(id: messageId, phase: ReadAloudPhase.playing, voice: state.voice);
        case SpeechOutDone():
          _clear(out);
        case SpeechOutFailed(:final error):
          _clear(out);
          onError?.call(error);
        case SpeechOutLevel():
          break;
      }
    });
    out
      ..add(text)
      ..finish();
  }

  void _clear(SpeechOut out) {
    if (!identical(_out, out)) return;
    _out = null;
    unawaited(_sub?.cancel());
    _sub = null;
    state = const ReadAloudState();
  }

  /// Stops reading when what is being read is one [reading] owns (a page closing).
  void stopWhere(bool Function(String id) reading) {
    // Called just after a page closes, by when the whole app may have gone.
    if (!ref.mounted) return;
    final id = state.id;
    if (id != null && reading(id)) stop();
  }

  /// Silence: nothing is read any more.
  void stop() {
    _run++;
    final out = _out;
    _out = null;
    unawaited(_sub?.cancel());
    _sub = null;
    out?.stop();
    if (state.id != null) state = const ReadAloudState();
  }
}

/// The chosen voice isn't filled in (a key, an address).
class ReadAloudNotSetUp implements Exception {
  const ReadAloudNotSetUp();
}

final readAloudProvider = NotifierProvider<ReadAloudController, ReadAloudState>(ReadAloudController.new);
