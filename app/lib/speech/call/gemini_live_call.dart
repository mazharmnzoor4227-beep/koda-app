import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../voice/streaming_pcm.dart';
import '../speech_audio.dart';

enum GeminiLivePhase { idle, connecting, live, speaking, error, ended }

/// Direct bidirectional Gemini Multimodal Live API voice call controller.
/// Streams 16 kHz PCM16 mic audio directly over WebSocket and plays 24 kHz
/// PCM16 response audio in real time — no turn-by-turn ASR or TTS step.
class GeminiLiveCallController extends ChangeNotifier {
  GeminiLiveCallController({
    required this.apiKey,
    this.model = 'models/gemini-2.5-flash-native-audio-preview-12-2025',
    this.voiceName = 'Kore',
    SpeechAudio? audio,
    StreamingPcmCapture? pcmCapture,
  })  : _audio = audio ?? SpeechAudio(),
        _pcm = pcmCapture ?? StreamingPcmCapture();

  final String apiKey;
  final String model;
  final String voiceName;
  final SpeechAudio _audio;
  final StreamingPcmCapture _pcm;

  WebSocket? _ws;
  StreamSubscription<Uint8List>? _pcmSub;
  StreamSubscription<SpeechAudioEvent>? _audioSub;

  GeminiLivePhase _phase = GeminiLivePhase.idle;
  GeminiLivePhase get phase => _phase;

  String _statusText = 'Ready';
  String get statusText => _statusText;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  String _liveTranscript = '';
  String get liveTranscript => _liveTranscript;

  bool _muted = false;
  bool get muted => _muted;

  bool _speaker = true;
  bool get speaker => _speaker;

  double _level = 0.0;
  double get level => _level;

  String? _activeStreamId;
  int _streamSeq = 0;
  bool _disposed = false;
  bool _setupDone = false;
  bool get setupDone => _setupDone;

  int? _closeCode;
  int? get closeCode => _closeCode;

  String? _closeReason;
  String? get closeReason => _closeReason;

  final Completer<void> _setupCompleter = Completer<void>();
  String _lastTranscriptSpeaker = '';
  final StringBuffer _transcriptBuffer = StringBuffer();

  Future<void> start() async {
    if (_disposed || _phase == GeminiLivePhase.connecting || _phase == GeminiLivePhase.live) return;
    _errorMessage = null;
    _setPhase(GeminiLivePhase.connecting, 'Connecting to Gemini Live…');

    try {
      final startResult = await _audio.startCall(
        bargeIn: true,
        pause: CallPause.quick,
        title: 'KODA Live Call',
      );
      if (startResult == CallStart.permission) {
        _fail('Microphone permission denied.');
        return;
      }
      if (startResult != CallStart.ok) {
        _fail('Microphone unavailable.');
        return;
      }
      await _audio.speaker(_speaker);

      final uri = Uri.parse(
        'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=${Uri.encodeQueryComponent(apiKey.trim())}',
      );
      _ws = await WebSocket.connect(uri.toString()).timeout(const Duration(seconds: 15));

      final setupPayload = {
        'setup': {
          'model': model.startsWith('models/') ? model : 'models/$model',
          'generationConfig': {
            'responseModalities': ['AUDIO'],
            'speechConfig': {
              'voiceConfig': {
                'prebuiltVoiceConfig': {'voiceName': voiceName},
              },
            },
          },
          'inputAudioTranscription': <String, Object?>{},
          'outputAudioTranscription': <String, Object?>{},
          'systemInstruction': {
            'parts': [
              {
                'text':
                    'You are KODA, a fast, helpful, English-first AI voice assistant. Respond naturally, concisely, and directly.',
              },
            ],
          },
        },
      };
      _ws!.add(jsonEncode(setupPayload));

      _ws!.listen(
        _onWsMessage,
        onError: (Object err) => _fail('Live connection error: $err'),
        onDone: () {
          if (_phase != GeminiLivePhase.ended && _phase != GeminiLivePhase.error) {
            _closeCode = _ws?.closeCode;
            _closeReason = _ws?.closeReason;
            if (_setupDone) {
              _setPhase(GeminiLivePhase.ended, 'Call ended');
            } else {
              final reasonPart = _closeReason != null && _closeReason!.isNotEmpty ? ': $_closeReason' : '';
              _fail(
                'Gemini Live closed (${_closeCode ?? '?'}$reasonPart). Check your Gemini API key in Models > Gemini and try again.',
              );
            }
          }
        },
      );

      _audioSub = _audio.events.listen((ev) {
        if (ev is PlayLevel) {
          _level = ev.value;
          notifyListeners();
        } else if (ev is MicLevel && _phase != GeminiLivePhase.speaking) {
          _level = ev.value;
          notifyListeners();
        } else if (ev is CallError) {
          _fail(ev.reason);
        }
      });

      _pcmSub = _pcm.frames.listen((bytes) {
        if (_muted || _ws == null || _ws!.readyState != WebSocket.open) return;
        _ws!.add(
          jsonEncode({
            'realtimeInput': {
              'audio': {
                'mimeType': 'audio/pcm;rate=16000',
                'data': base64Encode(bytes),
              },
            },
          }),
        );
      });

      // Wait for setupComplete before declaring live / streaming mic.
      try {
        await _setupCompleter.future.timeout(const Duration(seconds: 12));
      } on TimeoutException {
        _fail('Gemini Live setup timed out. Check the Gemini key and internet, then try again.');
        return;
      }
      if (_phase == GeminiLivePhase.error || _phase == GeminiLivePhase.ended) return;
      await _pcm.start(StreamingPcmSource.call);
      _setPhase(GeminiLivePhase.live, 'Live · Listening');
    } catch (e) {
      _fail('Could not connect: $e');
    }
  }

  Future<void> _onWsMessage(dynamic raw) async {
    if (_disposed) return;
    try {
      final text = raw is String ? raw : utf8.decode(raw as List<int>);
      final msg = jsonDecode(text) as Map<String, Object?>;
      if (msg.containsKey('setupComplete')) {
        _setupDone = true;
        if (!_setupCompleter.isCompleted) _setupCompleter.complete();
        return;
      }
      final serverContent = msg['serverContent'] as Map<String, Object?>?;
      if (serverContent == null) return;

      if (serverContent['interrupted'] == true) {
        _lastTranscriptSpeaker = '';
        await _stopOutputStream();
        _setPhase(GeminiLivePhase.live, 'Live · Listening');
        return;
      }

      final inputTranscript = (serverContent['inputTranscription'] as Map<String, Object?>?)?['text'];
      if (inputTranscript is String && inputTranscript.isNotEmpty) {
        _appendTranscript('You', inputTranscript);
      }

      final outputTranscript = (serverContent['outputTranscription'] as Map<String, Object?>?)?['text'];
      if (outputTranscript is String && outputTranscript.isNotEmpty) {
        _appendTranscript('KODA', outputTranscript);
      }

      final modelTurn = serverContent['modelTurn'] as Map<String, Object?>?;
      final parts = modelTurn?['parts'] as List<Object?>?;
      if (parts != null) {
        for (final part in parts) {
          if (part is! Map<String, Object?>) continue;
          final inlineData = part['inlineData'] as Map<String, Object?>?;
          if (inlineData == null) continue;
          final mime = inlineData['mimeType'] as String? ?? '';
          final data = inlineData['data'] as String?;
          if (data != null && mime.startsWith('audio/pcm')) {
            await _playPcmChunk(base64Decode(data));
          }
        }
      }

      if (serverContent['turnComplete'] == true) {
        _lastTranscriptSpeaker = '';
        await _finishOutputStream();
        _setPhase(GeminiLivePhase.live, 'Live · Listening');
      }
    } catch (_) {
      // Ignore malformed frame
    }
  }

  void _appendTranscript(String speaker, String chunk) {
    if (_lastTranscriptSpeaker != speaker) {
      if (_transcriptBuffer.isNotEmpty) _transcriptBuffer.write('\n');
      _transcriptBuffer.write('$speaker: ');
      _lastTranscriptSpeaker = speaker;
    }
    _transcriptBuffer.write(chunk);
    var text = _transcriptBuffer.toString();
    if (text.length > 2400) {
      text = text.substring(text.length - 2400);
      _transcriptBuffer
        ..clear()
        ..write(text);
    }
    _liveTranscript = text;
    notifyListeners();
  }

  Future<void> _playPcmChunk(Uint8List bytes) async {
    if (_activeStreamId == null) {
      final id = 'gemini-live-${++_streamSeq}';
      final ok = await _audio.open(id, rate: 24000, call: true, levels: true);
      if (!ok) return;
      _activeStreamId = id;
      _setPhase(GeminiLivePhase.speaking, 'Gemini Live · Speaking');
    }
    await _audio.write(_activeStreamId!, bytes);
  }

  Future<void> _finishOutputStream() async {
    final id = _activeStreamId;
    if (id == null) return;
    _activeStreamId = null;
    await _audio.end(id);
  }

  Future<void> _stopOutputStream() async {
    _activeStreamId = null;
    await _audio.stop();
  }

  Future<void> toggleMute() async {
    _muted = !_muted;
    await _audio.mute(_muted);
    _statusText = _muted ? 'Muted' : (_phase == GeminiLivePhase.speaking ? 'Gemini Live · Speaking' : 'Live · Listening');
    notifyListeners();
  }

  Future<void> toggleSpeaker() async {
    _speaker = !_speaker;
    await _audio.speaker(_speaker);
    notifyListeners();
  }

  Future<void> hangUp() async {
    if (_phase == GeminiLivePhase.ended) return;
    _setPhase(GeminiLivePhase.ended, 'Call ended');
    await _cleanup();
  }

  void _fail(String message) {
    _errorMessage = message;
    if (!_setupCompleter.isCompleted) _setupCompleter.complete();
    _setPhase(GeminiLivePhase.error, message);
    unawaited(_cleanup());
  }

  void _setPhase(GeminiLivePhase next, String label) {
    if (_disposed) return;
    _phase = next;
    _statusText = label;
    notifyListeners();
  }

  Future<void> _cleanup() async {
    await _pcmSub?.cancel();
    _pcmSub = null;
    await _pcm.stop();
    await _audioSub?.cancel();
    _audioSub = null;
    await _stopOutputStream();
    await _audio.stopCall();
    await _ws?.close();
    _ws = null;
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_cleanup());
    super.dispose();
  }
}
