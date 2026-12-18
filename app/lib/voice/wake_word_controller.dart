import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../diagnostics/diagnostics_channel.dart';
import '../phone/phone_channel.dart';
import '../speech/call/gemini_live_call.dart';
import '../speech/read_aloud.dart';
import '../speech/speech_settings.dart';
import '../state/chat_latency.dart';
import '../state/provider_keys.dart';
import '../state/providers_state.dart';
import '../state/shared_gemini_key.dart';
import 'voice_bridge.dart';

const _kWakeEnabledPref = 'koda_wake_word_enabled';
const _kWakeSensitivityPref = 'koda_wake_word_sensitivity';
const _kWakeGuardPref = 'koda_wake_starting_guard';
const _kWakeAutoDisabledPref = 'koda_wake_auto_disabled';
const _kWakeChannel = MethodChannel('dsh/wake_word');
const _kWakeEvents = EventChannel('dsh/wake_word/events');

/// Resolves whether "Hi Koda" must be auto-disabled after a previous crash.
/// Exported for unit tests and startup circuit-breaker checks.
Future<({bool enabled, bool autoDisabled})> resolveWakeStartupGuard(SharedPreferences prefs) async {
  final guard = prefs.getBool(_kWakeGuardPref) ?? false;
  final nativeAutoDisabled = prefs.getBool(_kWakeAutoDisabledPref) ?? false;
  if (guard || nativeAutoDisabled) {
    await prefs.setBool(_kWakeEnabledPref, false);
    await prefs.setBool(_kWakeGuardPref, false);
    await prefs.setBool(_kWakeAutoDisabledPref, false);
    return (enabled: false, autoDisabled: true);
  }
  return (enabled: prefs.getBool(_kWakeEnabledPref) ?? false, autoDisabled: false);
}

const _kWakeAssetFiles = <String>[
  'encoder.int8.onnx',
  'decoder.onnx',
  'joiner.int8.onnx',
  'tokens.txt',
  'keywords.txt',
];

enum WakeKeywordMatch { hiKoda, heyKoda, kodaStop }

/// Converts user slider sensitivity (`0.0` conservative .. `1.0` eager) into
/// Sherpa-ONNX `keywordsThreshold` (`0.55` .. `0.15`).
double sensitivityToThreshold(double sensitivity) {
  final clamped = sensitivity.clamp(0.0, 1.0);
  return 0.55 - clamped * 0.40;
}

/// Parses keyword tag emitted from `assets/speech/kws/keywords.txt`.
WakeKeywordMatch? parseWakeKeywordTag(String raw) {
  final norm = raw.trim().toUpperCase().replaceAll('@', '');
  if (norm.isEmpty) return null;
  if (norm.contains('KODA_STOP') || norm.contains('BAND KARO') || norm.contains('BAS KARO')) {
    return WakeKeywordMatch.kodaStop;
  }
  if (norm.contains('HI_KODA') || norm.contains('HI KODA')) {
    return WakeKeywordMatch.hiKoda;
  }
  if (norm.contains('HEY_KODA') || norm.contains('HEY KODA')) {
    return WakeKeywordMatch.heyKoda;
  }
  return null;
}

/// Cheap integer RMS energy check over Int16LE PCM frames before FFI decoding.
double pcmInt16Rms(Uint8List bytes) {
  final sampleCount = bytes.lengthInBytes ~/ 2;
  if (sampleCount <= 0) return 0;
  final data = ByteData.sublistView(bytes);
  double sumSq = 0;
  for (int i = 0; i < sampleCount; i++) {
    final v = data.getInt16(i * 2, Endian.little).toDouble();
    sumSq += v * v;
  }
  return math.sqrt(sumSq / sampleCount);
}

@immutable
class WakeNativeStatus {
  const WakeNativeStatus({
    this.running = false,
    this.expectedEnabled = false,
    this.micPermission = false,
    this.accessibilityEnabled = false,
    this.accessibilityConnected = false,
    this.overlayPermission = false,
    this.shizukuGranted = false,
    this.batteryExempt = false,
    this.manufacturer = '',
    this.brand = '',
    this.model = '',
  });

  final bool running;
  final bool expectedEnabled;
  final bool micPermission;
  final bool accessibilityEnabled;
  final bool accessibilityConnected;
  final bool overlayPermission;
  final bool shizukuGranted;
  final bool batteryExempt;
  final String manufacturer;
  final String brand;
  final String model;

  factory WakeNativeStatus.fromMap(Map<Object?, Object?>? map) {
    if (map == null) return const WakeNativeStatus();
    return WakeNativeStatus(
      running: map['running'] == true,
      expectedEnabled: map['expectedEnabled'] == true,
      micPermission: map['micPermission'] == true,
      accessibilityEnabled: map['accessibilityEnabled'] == true,
      accessibilityConnected: map['accessibilityConnected'] == true,
      overlayPermission: map['overlayPermission'] == true,
      shizukuGranted: map['shizukuGranted'] == true,
      batteryExempt: map['batteryExempt'] == true,
      manufacturer: '${map['manufacturer'] ?? ''}',
      brand: '${map['brand'] ?? ''}',
      model: '${map['model'] ?? ''}',
    );
  }

  bool get isInfinixOrTranssion {
    final m = '$manufacturer $brand'.toLowerCase();
    return m.contains('infinix') || m.contains('tecno') || m.contains('itel') || m.contains('transsion');
  }
}

@immutable
class WakeWordState {
  const WakeWordState({
    this.loaded = false,
    this.enabled = false,
    this.sensitivity = 0.55,
    this.listening = false,
    this.starting = false,
    this.inLiveSession = false,
    this.testActive = false,
    this.testFeedback,
    this.lastDetectedKeyword,
    this.lastDetectedAt,
    this.lastError,
    this.liveDetail,
    this.nativeStatus = const WakeNativeStatus(),
  });

  final bool loaded;
  final bool enabled;
  final double sensitivity;
  final bool listening;
  final bool starting;
  final bool inLiveSession;
  final bool testActive;
  final String? testFeedback;
  final String? lastDetectedKeyword;
  final DateTime? lastDetectedAt;
  final String? lastError;
  final String? liveDetail;
  final WakeNativeStatus nativeStatus;

  WakeWordState copyWith({
    bool? loaded,
    bool? enabled,
    double? sensitivity,
    bool? listening,
    bool? starting,
    bool? inLiveSession,
    bool? testActive,
    Object? testFeedback = _sentinel,
    Object? lastDetectedKeyword = _sentinel,
    Object? lastDetectedAt = _sentinel,
    Object? lastError = _sentinel,
    Object? liveDetail = _sentinel,
    WakeNativeStatus? nativeStatus,
  }) => WakeWordState(
    loaded: loaded ?? this.loaded,
    enabled: enabled ?? this.enabled,
    sensitivity: sensitivity ?? this.sensitivity,
    listening: listening ?? this.listening,
    starting: starting ?? this.starting,
    inLiveSession: inLiveSession ?? this.inLiveSession,
    testActive: testActive ?? this.testActive,
    testFeedback: identical(testFeedback, _sentinel) ? this.testFeedback : testFeedback as String?,
    lastDetectedKeyword:
        identical(lastDetectedKeyword, _sentinel) ? this.lastDetectedKeyword : lastDetectedKeyword as String?,
    lastDetectedAt: identical(lastDetectedAt, _sentinel) ? this.lastDetectedAt : lastDetectedAt as DateTime?,
    lastError: identical(lastError, _sentinel) ? this.lastError : lastError as String?,
    liveDetail: identical(liveDetail, _sentinel) ? this.liveDetail : liveDetail as String?,
    nativeStatus: nativeStatus ?? this.nativeStatus,
  );
}

const _sentinel = Object();

class WakeWordController extends Notifier<WakeWordState> {
  StreamSubscription<Object?>? _eventSub;
  Isolate? _isolate;
  SendPort? _isolateSend;
  ReceivePort? _isolateRecv;
  StreamSubscription<Object?>? _isolateRecvSub;
  GeminiLiveCallController? _liveCall;
  DateTime _lastWakeAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _restoredOnce = false;
  bool _handlingWake = false;
  String? _modelDir;

  @override
  WakeWordState build() {
    ref.onDispose(() {
      unawaited(_teardownAll());
    });
    return const WakeWordState();
  }

  /// Loads preferences once and starts the offline listener ONLY when enabled.
  /// Leaving `"Hi Koda"` disabled keeps idle RAM/CPU/battery impact at zero.
  Future<void> restoreIfEnabled() async {
    if (_restoredOnce) return;
    _restoredOnce = true;
    bool enabled = false;
    bool autoDisabled = false;
    double sensitivity = 0.55;
    try {
      final prefs = await SharedPreferences.getInstance();
      final resolved = await resolveWakeStartupGuard(prefs);
      enabled = resolved.enabled;
      autoDisabled = resolved.autoDisabled;
      sensitivity = (prefs.getDouble(_kWakeSensitivityPref) ?? 0.55).clamp(0.0, 1.0);
    } catch (_) {
      // Safe fallback: off.
    }
    if (!ref.mounted) return;
    state = state.copyWith(
      loaded: true,
      enabled: enabled,
      sensitivity: sensitivity,
      lastError: autoDisabled
          ? 'Auto-disabled "Hi Koda" after a crash on startup. Tap View Crash Log for details.'
          : null,
    );
    if (autoDisabled) {
      unawaited(const DiagnosticsChannel().appendCrashLog(
        tag: 'WAKE_GUARD',
        summary: 'Startup guard auto-disabled Hi Koda wake word after incomplete previous start.',
      ));
    }
    await refreshNativeStatus();
    if (enabled && ref.mounted) {
      await _startListening();
    }
  }

  Future<WakeNativeStatus> refreshNativeStatus() async {
    if (!Platform.isAndroid) return const WakeNativeStatus();
    try {
      final map = await _kWakeChannel.invokeMapMethod<Object?, Object?>('status');
      final next = WakeNativeStatus.fromMap(map);
      if (ref.mounted) {
        state = state.copyWith(nativeStatus: next);
      }
      return next;
    } catch (_) {
      return state.nativeStatus;
    }
  }

  Future<void> setEnabled(bool next) async {
    if (!Platform.isAndroid) return;
    if (!ref.mounted) return;
    if (!next) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_kWakeEnabledPref, false);
        await prefs.setBool(_kWakeGuardPref, false);
        await prefs.setBool(_kWakeAutoDisabledPref, false);
      } catch (_) {}
      if (!ref.mounted) return;
      state = state.copyWith(enabled: false, lastError: null, testActive: false, testFeedback: null);
      await _stopListening();
      return;
    }

    state = state.copyWith(starting: true, lastError: null, testActive: false, testFeedback: null);
    VoicePermission perm;
    try {
      perm = await MethodChannelVoiceBridge().requestPermission();
    } catch (e, st) {
      unawaited(const DiagnosticsChannel().appendCrashLog(
        tag: 'WAKE_PERM',
        summary: 'Wake word mic permission request failed: $e',
        stack: '$st',
      ));
      perm = VoicePermission.denied;
    }
    if (!ref.mounted) return;
    if (perm != VoicePermission.granted) {
      state = state.copyWith(
        starting: false,
        enabled: false,
        listening: false,
        lastError: perm == VoicePermission.blocked
            ? 'Microphone permission is blocked. Open App Settings to allow Microphone for "Hi Koda".'
            : 'Microphone permission is required for "Hi Koda" wake word.',
      );
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_kWakeEnabledPref, false);
      } catch (_) {}
      return;
    }

    state = state.copyWith(starting: true, enabled: true);
    final started = await _startListening();
    if (!ref.mounted) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kWakeEnabledPref, started);
    } catch (_) {}
    if (!started && ref.mounted) {
      state = state.copyWith(enabled: false, listening: false);
    }
  }

  Future<void> setSensitivity(double value) async {
    final clamped = value.clamp(0.0, 1.0);
    state = state.copyWith(sensitivity: clamped);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_kWakeSensitivityPref, clamped);
    } catch (_) {}
    _isolateSend?.send({'type': 'threshold', 'threshold': sensitivityToThreshold(clamped)});
  }

  Future<void> startTest() async {
    if (!Platform.isAndroid) return;
    state = state.copyWith(
      testActive: true,
      testFeedback: 'Listening offline... Say "Hi Koda" or "Hey Koda".',
      lastError: null,
    );
    if (!state.listening) {
      final perm = await MethodChannelVoiceBridge().requestPermission();
      if (!ref.mounted) return;
      if (perm != VoicePermission.granted) {
        state = state.copyWith(
          testActive: false,
          testFeedback: 'Microphone permission denied. Grant mic permission to test.',
        );
        return;
      }
      await _startListening();
    }
  }

  Future<void> stopTest() async {
    state = state.copyWith(testActive: false);
    if (!state.enabled) {
      await _stopListening();
    }
  }

  Future<bool> openOverlaySettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _kWakeChannel.invokeMethod<bool>('openOverlaySettings') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestBatteryOptimization() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _kWakeChannel.invokeMethod<bool>('requestBatteryOptimization') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openAutostartSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _kWakeChannel.invokeMethod<bool>('openAutostartSettings') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openSettingsAppTest() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _kWakeChannel.invokeMethod<bool>('openSettingsAppTest') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> stopAll() async {
    await _stopLiveSession();
    try {
      await PhoneChannel().stopTask();
    } catch (_) {}
  }

  Future<bool> _startListening() async {
    if (!Platform.isAndroid) return false;
    if (state.listening) return true;
    if (state.starting) return false;
    state = state.copyWith(starting: true, lastError: null);
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kWakeGuardPref, true);
      await prefs.setBool(_kWakeAutoDisabledPref, false);

      final dir = await _ensureKwsModelExtracted();
      _modelDir = dir;
      await _spawnKwsIsolate(dir, sensitivityToThreshold(state.sensitivity));

      _eventSub ??= _kWakeEvents.receiveBroadcastStream().listen(
        _onNativeEvent,
        onError: (Object err) {
          unawaited(const DiagnosticsChannel().appendCrashLog(
            tag: 'WAKE_STREAM',
            summary: 'Wake event stream error: $err',
          ));
          if (ref.mounted) {
            state = state.copyWith(lastError: 'Wake stream error: $err', listening: false);
          }
        },
      );

      final res = await _kWakeChannel.invokeMapMethod<Object?, Object?>('startService');
      final ok = res?['ok'] == true;
      final status = WakeNativeStatus.fromMap(res?['status'] as Map<Object?, Object?>?);
      if (!ref.mounted) {
        await prefs.setBool(_kWakeGuardPref, false);
        return false;
      }
      if (!ok) {
        await _disposeIsolate();
        await prefs.setBool(_kWakeEnabledPref, false);
        await prefs.setBool(_kWakeGuardPref, false);
        final msg = !status.micPermission
            ? 'Microphone permission missing. Grant Microphone permission in Settings.'
            : 'Could not start wake-word foreground service. Check Notifications & Battery permissions.';
        unawaited(const DiagnosticsChannel().appendCrashLog(tag: 'WAKE_SERVICE', summary: msg));
        state = state.copyWith(
          starting: false,
          listening: false,
          enabled: false,
          nativeStatus: status,
          lastError: msg,
        );
        return false;
      }
      // Keep boot guard briefly until capture settles without crashing, then clear.
      unawaited(Future<void>.delayed(const Duration(seconds: 2)).then((_) async {
        try {
          await prefs?.setBool(_kWakeGuardPref, false);
        } catch (_) {}
      }));
      state = state.copyWith(
        starting: false,
        listening: true,
        nativeStatus: status,
        lastError: null,
      );
      return true;
    } catch (e, st) {
      try {
        await prefs?.setBool(_kWakeEnabledPref, false);
        await prefs?.setBool(_kWakeGuardPref, false);
      } catch (_) {}
      unawaited(const DiagnosticsChannel().appendCrashLog(
        tag: 'WAKE_START',
        summary: 'Wake engine failed to start: $e',
        stack: '$st',
      ));
      if (ref.mounted) {
        state = state.copyWith(
          starting: false,
          listening: false,
          enabled: false,
          lastError: 'Wake engine failed: $e',
        );
      }
      await _disposeIsolate();
      return false;
    }
  }

  Future<void> _stopListening() async {
    await _stopLiveSession();
    await _disposeIsolate();
    await _eventSub?.cancel();
    _eventSub = null;
    if (Platform.isAndroid) {
      try {
        final map = await _kWakeChannel.invokeMapMethod<Object?, Object?>('stopService');
        if (ref.mounted) {
          state = state.copyWith(listening: false, nativeStatus: WakeNativeStatus.fromMap(map));
        }
        return;
      } catch (_) {}
    }
    if (ref.mounted) {
      state = state.copyWith(listening: false);
    }
  }

  Future<String> _ensureKwsModelExtracted() async {
    if (_modelDir != null) return _modelDir!;
    final supportDir = await getApplicationSupportDirectory();
    final targetDir = Directory('${supportDir.path}/kws');
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }
    const stampVersion = 'kws-zipformer-gigaspeech-3.3M-nonmobile-v2';
    final stampFile = File('${targetDir.path}/.model_stamp');
    final stampMatches = await stampFile.exists() && (await stampFile.readAsString()).trim() == stampVersion;
    for (final name in _kWakeAssetFiles) {
      final outFile = File('${targetDir.path}/$name');
      final data = await rootBundle.load('assets/speech/kws/$name');
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      // Re-write if missing, size changed, or bundle model version updated.
      if (!stampMatches || !await outFile.exists() || await outFile.length() != bytes.length) {
        await outFile.writeAsBytes(bytes, flush: true);
      }
    }
    if (!stampMatches) {
      await stampFile.writeAsString(stampVersion, flush: true);
    }
    _modelDir = targetDir.path;
    return targetDir.path;
  }

  Future<void> _spawnKwsIsolate(String dir, double threshold) async {
    await _disposeIsolate();
    final recv = ReceivePort();
    _isolateRecv = recv;
    final sendReady = Completer<SendPort>();
    _isolateRecvSub = recv.listen((msg) {
      if (msg is SendPort) {
        if (!sendReady.isCompleted) sendReady.complete(msg);
      } else if (msg is Map) {
        final type = msg['type'];
        if (type == 'keyword') {
          final kw = '${msg['keyword'] ?? ''}';
          _onKeywordDetected(kw);
        } else if (type == 'error' && ref.mounted) {
          state = state.copyWith(lastError: '${msg['message']}');
        }
      }
    });

    _isolate = await Isolate.spawn(_kwsIsolateEntry, {
      'replyPort': recv.sendPort,
      'dir': dir,
      'threshold': threshold,
    });
    _isolateSend = await sendReady.future.timeout(const Duration(seconds: 8));
  }

  void _onNativeEvent(Object? raw) {
    if (raw is! Map) return;
    final type = raw['type'];
    if (type == 'pcm') {
      final bytes = raw['bytes'];
      if (bytes is Uint8List && bytes.isNotEmpty) {
        final send = _isolateSend;
        if (send != null) {
          send.send({'type': 'pcm', 'bytes': TransferableTypedData.fromList([bytes])});
        }
      }
    } else if (type == 'control' && (raw['action'] == 'stopAll' || raw['action'] == 'phoneDisabled')) {
      liveCallStopSignal.add('${raw['action']}');
      unawaited(stopAll());
    } else if (type == 'error') {
      final rawMsg = (raw['message'] as String?)?.trim();
      final msg = rawMsg != null && rawMsg.isNotEmpty ? rawMsg : 'Wake-word service error.';
      unawaited(const DiagnosticsChannel().appendCrashLog(tag: 'WAKE_NATIVE', summary: msg));
      if (ref.mounted) {
        state = state.copyWith(listening: false, enabled: false, lastError: msg);
      }
      unawaited(_stopListening());
    } else if (type == 'status') {
      final map = raw['status'];
      if (map is Map<Object?, Object?> && ref.mounted) {
        state = state.copyWith(nativeStatus: WakeNativeStatus.fromMap(map));
      }
    }
  }

  void _onKeywordDetected(String rawKeyword) {
    final match = parseWakeKeywordTag(rawKeyword);
    if (match == null || !ref.mounted) return;
    if (match == WakeKeywordMatch.kodaStop) {
      if (state.inLiveSession) {
        unawaited(stopAll());
      }
      return;
    }

    final label = match == WakeKeywordMatch.hiKoda ? 'Hi Koda' : 'Hey Koda';
    if (state.testActive) {
      state = state.copyWith(
        lastDetectedKeyword: label,
        lastDetectedAt: DateTime.now(),
        testFeedback: 'Detected "$label" offline! Microphone and KWS engine work.',
        testActive: false,
      );
      if (!state.enabled) {
        unawaited(_stopListening());
      }
      return;
    }

    final now = DateTime.now();
    if (_handlingWake || state.inLiveSession || now.difference(_lastWakeAt) < const Duration(seconds: 3)) {
      return;
    }
    _lastWakeAt = now;
    state = state.copyWith(lastDetectedKeyword: label, lastDetectedAt: now, lastError: null);
    unawaited(_beginLiveSession());
  }

  Future<void> _beginLiveSession() async {
    if (_handlingWake || !ref.mounted) return;
    _handlingWake = true;
    final sw = LatencyStopwatch(kind: 'wake', route: 'hi_koda');
    try {
      Uint8List? preRoll;
      try {
        preRoll = await _kWakeChannel.invokeMethod<Uint8List>('consumePreRoll');
        await _kWakeChannel.invokeMethod<bool>('pauseCapture');
        await _kWakeChannel.invokeMethod<bool>('showLiveBar', {
          'status': 'KODA Listening…',
          'detail': 'Connecting voice session',
          'controlling': false,
        });
      } catch (_) {}

      final geminiKey = await resolveSharedGeminiKey(
        backend: ref.read(providerBackendProvider),
        vault: ref.read(providerKeyVaultProvider),
      );
      if (!ref.mounted) return;
      if (geminiKey == null || geminiKey.trim().isEmpty) {
        state = state.copyWith(
          lastError: 'Save a Gemini API key in Models > Gemini to answer hands-free after "Hi Koda".',
        );
        try {
          await _kWakeChannel.invokeMethod<bool>('showLiveBar', {
            'status': 'Gemini Key Needed',
            'detail': 'Open KODA > Models > Gemini to add a key',
            'controlling': false,
          });
        } catch (_) {}
        await Future<void>.delayed(const Duration(seconds: 3));
        await _endLiveCleanup();
        return;
      }

      ref.read(readAloudProvider.notifier).stop();
      ref.read(liveCallActiveProvider.notifier).setActive(true);
      _liveCall?.dispose();

      var chosenVoice = 'Kore';
      try {
        final prefs = await SharedPreferences.getInstance();
        final saved = prefs.getString(kGeminiLiveVoicePrefKey)?.trim();
        if (saved != null && kGeminiPresetVoices.any((v) => v.id == saved)) {
          chosenVoice = saved;
        } else {
          final vs = await ref.read(speechVoiceSettingsProvider.notifier).ready();
          final fromReadAloud = vs.presetVoices['gemini']?.trim();
          if (fromReadAloud != null && kGeminiPresetVoices.any((v) => v.id == fromReadAloud)) {
            chosenVoice = fromReadAloud;
          }
        }
      } catch (_) {}

      final controller = GeminiLiveCallController(
        apiKey: geminiKey,
        voiceName: chosenVoice,
        wakeMode: true,
        preRollPcm: preRoll,
        onLiveBarUpdate: (status, detail, controlling) {
          if (ref.mounted) {
            state = state.copyWith(liveDetail: '$status — $detail');
          }
          if (Platform.isAndroid) {
            unawaited(
              _kWakeChannel.invokeMethod<bool>('showLiveBar', {
                'status': status,
                'detail': detail,
                'controlling': controlling,
              }),
            );
          }
        },
        onStopRequested: () => unawaited(stopAll()),
      );
      _liveCall = controller;
      bool recorded = false;
      controller.addListener(() {
        if (!ref.mounted) return;
        if (!recorded && controller.phase == GeminiLivePhase.live) {
          recorded = true;
          sw.markFirstVisible();
          sw.markComplete();
          ref.read(chatLatencyProvider.notifier).commit(sw);
        }
        if (controller.phase == GeminiLivePhase.ended || controller.phase == GeminiLivePhase.error) {
          final err = controller.phase == GeminiLivePhase.error ? controller.errorMessage : null;
          if (err != null) {
            state = state.copyWith(lastError: err);
          }
          unawaited(_stopLiveSession());
        }
      });

      state = state.copyWith(inLiveSession: true, liveDetail: 'KODA Listening…');
      await controller.start();
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(lastError: 'Live session failed: $e');
      }
      await _stopLiveSession();
    } finally {
      _handlingWake = false;
    }
  }

  Future<void> _stopLiveSession() async {
    final call = _liveCall;
    _liveCall = null;
    if (call != null) {
      await call.hangUp();
      call.dispose();
    }
    if (ref.mounted) {
      ref.read(liveCallActiveProvider.notifier).setActive(false);
      state = state.copyWith(inLiveSession: false, liveDetail: null);
    }
    await _endLiveCleanup();
  }

  Future<void> _endLiveCleanup() async {
    if (!Platform.isAndroid) return;
    try {
      await _kWakeChannel.invokeMethod<bool>('hideLiveBar');
      if (ref.mounted && (state.enabled || state.testActive)) {
        await _kWakeChannel.invokeMethod<bool>('resumeCapture');
      }
    } catch (_) {}
  }

  Future<void> _disposeIsolate() async {
    _isolateSend?.send({'type': 'dispose'});
    _isolateSend = null;
    await _isolateRecvSub?.cancel();
    _isolateRecvSub = null;
    _isolateRecv?.close();
    _isolateRecv = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
  }

  Future<void> _teardownAll() async {
    await _stopLiveSession();
    await _disposeIsolate();
    await _eventSub?.cancel();
    _eventSub = null;
  }
}

final wakeWordProvider = NotifierProvider<WakeWordController, WakeWordState>(WakeWordController.new);

void _kwsIsolateEntry(Map<String, Object?> init) {
  final replyPort = init['replyPort']! as SendPort;
  final dir = init['dir']! as String;
  double threshold = (init['threshold'] as double?) ?? 0.33;

  sherpa.KeywordSpotter? spotter;
  sherpa.OnlineStream? stream;
  final cmdPort = ReceivePort();

  sherpa.KeywordSpotter createSpotter(double th) {
    return sherpa.KeywordSpotter(
      sherpa.KeywordSpotterConfig(
        model: sherpa.OnlineModelConfig(
          transducer: sherpa.OnlineTransducerModelConfig(
            encoder: '$dir/encoder.int8.onnx',
            decoder: '$dir/decoder.onnx',
            joiner: '$dir/joiner.int8.onnx',
          ),
          tokens: '$dir/tokens.txt',
          numThreads: 1,
          provider: 'cpu',
          debug: false,
          modelType: 'zipformer2',
        ),
        keywordsScore: 1.5,
        keywordsThreshold: th,
        keywordsFile: '$dir/keywords.txt',
      ),
    );
  }

  try {
    for (final fileName in _kWakeAssetFiles) {
      final f = File('$dir/$fileName');
      if (!f.existsSync() || f.lengthSync() <= 0) {
        replyPort.send({'type': 'error', 'message': 'Missing wake-word model asset: $fileName'});
        cmdPort.close();
        return;
      }
    }
    sherpa.initBindings();
    spotter = createSpotter(threshold);
    stream = spotter.createStream();
    // Warm up and verify the ONNX execution graph with a short silent buffer before reporting ready.
    final warmUp = Float32List(4800);
    stream.acceptWaveform(samples: warmUp, sampleRate: 16000);
    while (spotter.isReady(stream)) {
      spotter.decode(stream);
      spotter.getResult(stream);
    }
    spotter.reset(stream);
  } catch (e, st) {
    replyPort.send({'type': 'error', 'message': 'Could not load KWS model: $e\n$st'});
    cmdPort.close();
    return;
  }

  replyPort.send(cmdPort.sendPort);

  int hangoverFrames = 0;
  cmdPort.listen((msg) {
    if (msg is! Map) return;
    final type = msg['type'];
    if (type == 'dispose') {
      stream?.free();
      spotter?.free();
      stream = null;
      spotter = null;
      cmdPort.close();
      return;
    }
    if (type == 'threshold') {
      final next = (msg['threshold'] as num?)?.toDouble();
      if (next != null && (next - threshold).abs() > 0.01) {
        threshold = next;
        stream?.free();
        spotter?.free();
        spotter = createSpotter(threshold);
        stream = spotter!.createStream();
      }
      return;
    }
    if (type == 'pcm') {
      final currentSpotter = spotter;
      final currentStream = stream;
      if (currentSpotter == null || currentStream == null) return;
      final xfer = msg['bytes'] as TransferableTypedData?;
      if (xfer == null) return;
      final bytes = xfer.materialize().asUint8List();
      final rms = pcmInt16Rms(bytes);
      if (rms < 140) {
        if (hangoverFrames <= 0) return;
        hangoverFrames--;
      } else {
        hangoverFrames = 12;
      }

      try {
        final sampleCount = bytes.lengthInBytes ~/ 2;
        if (sampleCount <= 0) return;
        final floats = Float32List(sampleCount);
        final bd = ByteData.sublistView(bytes);
        for (int i = 0; i < sampleCount; i++) {
          floats[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
        }
        currentStream.acceptWaveform(samples: floats, sampleRate: 16000);
        while (currentSpotter.isReady(currentStream)) {
          currentSpotter.decode(currentStream);
          final res = currentSpotter.getResult(currentStream);
          if (res.keyword.trim().isNotEmpty) {
            replyPort.send({'type': 'keyword', 'keyword': res.keyword});
            currentSpotter.reset(currentStream);
            break;
          }
        }
      } catch (e, st) {
        replyPort.send({'type': 'error', 'message': 'Wake decode error: $e\n$st'});
      }
    }
  });
}
