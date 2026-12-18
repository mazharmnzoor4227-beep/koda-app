import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../secrets/secure_storage.dart';
import 'chat_latency.dart';
import 'provider_keys.dart';
import 'provider_presets.dart';
import 'settings_state.dart';

@immutable
class FastChatMessage {
  const FastChatMessage({
    required this.id,
    required this.isUser,
    required this.text,
    this.streaming = false,
    this.modelLabel,
    this.error,
  });

  final String id;
  final bool isUser;
  final String text;
  final bool streaming;
  final String? modelLabel;
  final String? error;

  FastChatMessage copyWith({String? text, bool? streaming, String? modelLabel, String? error}) => FastChatMessage(
    id: id,
    isUser: isUser,
    text: text ?? this.text,
    streaming: streaming ?? this.streaming,
    modelLabel: modelLabel ?? this.modelLabel,
    error: error,
  );
}

@immutable
class FastChatRoute {
  const FastChatRoute({
    required this.label,
    required this.baseUrl,
    required this.apiKey,
    required this.modelId,
  });

  final String label;
  final String baseUrl;
  final String apiKey;
  final String modelId;
}

/// Resolves the fastest available cloud provider directly from Keystore without
/// waiting for the local PRoot/Node engine to finish booting.
Future<FastChatRoute?> resolveFastCloudRoute({
  required ProviderKeyVault vault,
  required AppSettings settings,
  AppSecureStorage secureStorage = const AppSecureStorage(),
}) async {
  final keys = await vault.readAll();
  // Prefer fast free-tier providers first (Gemini / Groq / OpenRouter / OpenAI).
  for (final preset in const [
    FreeProviderPreset.gemini,
    FreeProviderPreset.groq,
    FreeProviderPreset.openrouter,
    FreeProviderPreset.openai,
    FreeProviderPreset.deepseek,
  ]) {
    final hint = preset.name;
    for (final entry in keys.entries) {
      final k = entry.key.toLowerCase();
      final val = entry.value.trim();
      if (val.isEmpty) continue;
      if (k.contains(hint) || (preset == FreeProviderPreset.gemini && k.contains('google'))) {
        return FastChatRoute(
          label: preset.label,
          baseUrl: preset.baseUrl,
          apiKey: val,
          modelId: preset.defaultModel,
        );
      }
    }
  }
  final legacyGemini = (await secureStorage.read(key: 'koda_gemini_live_api_key'))?.trim();
  if (legacyGemini != null && legacyGemini.isNotEmpty) {
    return FastChatRoute(
      label: FreeProviderPreset.gemini.label,
      baseUrl: FreeProviderPreset.gemini.baseUrl,
      apiKey: legacyGemini,
      modelId: FreeProviderPreset.gemini.defaultModel,
    );
  }
  if (settings.hasApiKey) {
    return FastChatRoute(
      label: FreeProviderPreset.deepseek.label,
      baseUrl: FreeProviderPreset.deepseek.baseUrl,
      apiKey: settings.apiKey.trim(),
      modelId: FreeProviderPreset.deepseek.defaultModel,
    );
  }
  // No key anywhere: Pollinations answers main chat free with no key/login
  // (anonymous limits apply; a 402 is shown honestly, never faked).
  return FastChatRoute(
    label: FreeProviderPreset.pollinations.label,
    baseUrl: FreeProviderPreset.pollinations.baseUrl,
    apiKey: pollinationsFreeKey,
    modelId: FreeProviderPreset.pollinations.defaultModel,
  );
}

/// Heuristic: true when a prompt likely needs local files, shell, agents, or phone control
/// and should wait for the full local engine rather than using the stateless fast path.
bool promptNeedsEngineTools(String text) {
  final lower = text.trim().toLowerCase();
  if (lower.isEmpty || lower.startsWith('/')) return true;
  if (RegExp(
    r'(/sdcard/|~/|/root/|\b(?:whatsapp|youtube|tiktok|instagram|facebook|twitter)\b|\b(?:git|npm|flutter|python3?|pip3?|bash)\s+(?:status|commit|push|pull|diff|log|branch|checkout|install|run|test|build|analyze|exec|-[a-z]|\S+\.(?:py|js|ts|sh|dart)\b)|\b(?:terminal|apt-get)\s)',
  ).hasMatch(lower)) {
    return true;
  }
  return RegExp(
    r'\b(open|launch|kholo|khol|take screenshot|screenshot|flashlight|torch|toggle wifi|turn on|turn off|read file|write file|edit file|run script|send message|call |video|mp4|motion\s+graphic|motion\s+graphics|roblox|render\s+|ffmpeg|use\s+\S*skill)\b',
  ).hasMatch(lower);
}

@immutable
class FastCloudChatState {
  const FastCloudChatState({
    this.messages = const [],
    this.running = false,
    this.queuedForEngine,
    this.statusLabel,
    this.startedAt,
  });

  final List<FastChatMessage> messages;
  final bool running;
  final String? queuedForEngine;
  final String? statusLabel;
  final DateTime? startedAt;

  FastCloudChatState copyWith({
    List<FastChatMessage>? messages,
    bool? running,
    String? queuedForEngine,
    bool clearQueued = false,
    String? statusLabel,
    bool clearStatus = false,
    DateTime? startedAt,
    bool clearStartedAt = false,
  }) => FastCloudChatState(
    messages: messages ?? this.messages,
    running: running ?? this.running,
    queuedForEngine: clearQueued ? null : queuedForEngine ?? this.queuedForEngine,
    statusLabel: clearStatus ? null : statusLabel ?? this.statusLabel,
    startedAt: clearStartedAt ? null : startedAt ?? this.startedAt,
  );
}

class FastCloudChatNotifier extends Notifier<FastCloudChatState> {
  HttpClient? _activeClient;
  int _seq = 0;

  @override
  FastCloudChatState build() {
    ref.onDispose(() {
      _activeClient?.close(force: true);
      _activeClient = null;
    });
    return const FastCloudChatState();
  }

  void clear() {
    stop();
    state = const FastCloudChatState();
  }

  void setStatus(String? label) {
    state = label == null
        ? state.copyWith(clearStatus: true)
        : state.copyWith(statusLabel: label, startedAt: state.startedAt ?? DateTime.now());
  }

  void addInstantPair(String userText, String replyText, {String? modelLabel}) {
    final run = ++_seq;
    state = state.copyWith(
      running: false,
      clearStatus: true,
      clearStartedAt: true,
      messages: [
        ...state.messages,
        FastChatMessage(id: 'fast-u-$run', isUser: true, text: userText),
        FastChatMessage(id: 'fast-a-$run', isUser: false, text: replyText, modelLabel: modelLabel ?? 'KODA · Fast Check'),
      ],
    );
  }

  void queueForEngine(String text, {String? statusLabel}) {
    state = state.copyWith(
      queuedForEngine: text,
      statusLabel: statusLabel ?? 'Waiting for local engine…',
      startedAt: DateTime.now(),
    );
  }

  String? takeQueuedForEngine() {
    final text = state.queuedForEngine;
    if (text != null) state = state.copyWith(clearQueued: true, clearStatus: true, clearStartedAt: true);
    return text;
  }

  void stop() {
    _seq++;
    _activeClient?.close(force: true);
    _activeClient = null;
    if (state.running) {
      state = state.copyWith(
        running: false,
        messages: [
          for (final m in state.messages) m.streaming ? m.copyWith(streaming: false) : m,
        ],
      );
    }
  }

  Future<bool> send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    final sw = LatencyStopwatch(kind: 'fast_chat');
    final route = await resolveFastCloudRoute(
      vault: ref.read(providerKeyVaultProvider),
      settings: ref.read(settingsProvider),
    );
    if (!ref.mounted || route == null) return false;

    final run = ++_seq;
    final userId = 'fast-u-$run';
    final botId = 'fast-a-$run';
    final history = [
      for (final m in state.messages)
        if (m.error == null && m.text.trim().isNotEmpty)
          {'role': m.isUser ? 'user' : 'assistant', 'content': m.text},
    ];
    state = state.copyWith(
      running: true,
      statusLabel: 'Connecting ${route.label}…',
      startedAt: DateTime.now(),
      messages: [
        ...state.messages,
        FastChatMessage(id: userId, isUser: true, text: trimmed),
        FastChatMessage(id: botId, isUser: false, text: '', streaming: true, modelLabel: '${route.label} · ${route.modelId}'),
      ],
    );

    final cleanBase = route.baseUrl.replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse('$cleanBase/chat/completions');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    _activeClient?.close(force: true);
    _activeClient = client;

    try {
      final request = await client.postUrl(uri).timeout(const Duration(seconds: 12));
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${route.apiKey}');
      final body = <String, Object?>{
        'model': route.modelId,
        'stream': true,
        'max_tokens': isPollinationsEndpointUrl(cleanBase) ? 1500 : isGroqEndpointUrl(cleanBase) ? 2048 : 4096,
        'messages': [
          const {
            'role': 'system',
            'content': 'You are KODA, a fast, helpful AI assistant. Keep answers clear, direct, and concise.',
          },
          ...history,
          {'role': 'user', 'content': trimmed},
        ],
      };
      final bytes = utf8.encode(jsonEncode(body));
      request.contentLength = bytes.length;
      request.add(bytes);
      sw.markRequestSent();
      final response = await request.close().timeout(const Duration(seconds: 20));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final errBody = await utf8.decodeStream(response).timeout(const Duration(seconds: 8));
        _finishWithError(
          run,
          botId,
          response.statusCode == 402
              ? 'Free limit reached for now. Pollinations (free, no key) allows about 1 reply every 45 seconds and ~100 replies a day. Wait a little and send again, or add your own API key in Providers for faster chat.'
              : 'HTTP ${response.statusCode}: ${_clipError(errBody)}',
        );
        return true;
      }

      final acc = StringBuffer();
      var leftover = '';
      await for (final chunk in response.transform(utf8.decoder)) {
        if (!ref.mounted || run != _seq) return true;
        leftover += chunk;
        while (true) {
          final idx = leftover.indexOf('\n');
          if (idx < 0) break;
          final line = leftover.substring(0, idx).trim();
          leftover = leftover.substring(idx + 1);
          if (!line.startsWith('data:')) continue;
          final payload = line.substring(5).trim();
          if (payload.isEmpty || payload == '[DONE]') continue;
          try {
            final json = jsonDecode(payload);
            if (json is! Map) continue;
            final choices = json['choices'];
            if (choices is! List || choices.isEmpty) continue;
            final delta = (choices.first as Map)['delta'];
            final content = delta is Map ? delta['content'] : null;
            if (content is String && content.isNotEmpty) {
              sw.markFirstToken();
              acc.write(content);
              _updateBot(botId, acc.toString(), streaming: true);
              sw.markFirstVisible();
            }
          } catch (_) {
            // Ignore partial/keepalive SSE frames.
          }
        }
      }
      if (!ref.mounted || run != _seq) return true;
      sw.markComplete();
      ref.read(chatLatencyProvider.notifier).commit(sw);
      final finalText = acc.toString().trim();
      _updateBot(botId, finalText.isEmpty ? 'No reply received.' : finalText, streaming: false);
      state = state.copyWith(running: false, clearStatus: true, clearStartedAt: true);
      return true;
    } catch (e) {
      if (ref.mounted && run == _seq) {
        _finishWithError(run, botId, '$e');
      }
      return true;
    } finally {
      if (identical(_activeClient, client)) _activeClient = null;
      client.close(force: true);
    }
  }

  void _updateBot(String botId, String text, {required bool streaming}) {
    state = state.copyWith(
      messages: [
        for (final m in state.messages) m.id == botId ? m.copyWith(text: text, streaming: streaming) : m,
      ],
    );
  }

  void _finishWithError(int run, String botId, String error) {
    if (run != _seq) return;
    state = state.copyWith(
      running: false,
      clearStatus: true,
      clearStartedAt: true,
      messages: [
        for (final m in state.messages)
          m.id == botId ? m.copyWith(streaming: false, error: error, text: error) : m,
      ],
    );
  }

  static String _clipError(String raw) {
    final clean = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    return clean.length <= 200 ? clean : '${clean.substring(0, 200)}…';
  }
}

final fastCloudChatProvider = NotifierProvider<FastCloudChatNotifier, FastCloudChatState>(FastCloudChatNotifier.new);
