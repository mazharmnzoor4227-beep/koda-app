import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';

import '../phone/operator/phone_operator_credentials.dart';
import 'provider_backend.dart';
import 'provider_keys.dart';

/// Built-in cloud presets shown in the provider picker and Add Provider form.
enum FreeProviderPreset {
  pollinations,
  gemini,
  groq,
  openrouter,
  deepseek,
  openai;

  String get label => switch (this) {
    pollinations => 'Pollinations',
    gemini => 'Gemini',
    groq => 'Groq',
    openrouter => 'OpenRouter',
    deepseek => 'DeepSeek',
    openai => 'OpenAI',
  };

  String get displayName => switch (this) {
    pollinations => 'Pollinations (Free · No Key)',
    gemini => 'Google Gemini (Free)',
    groq => 'Groq (Free & Fast)',
    openrouter => 'OpenRouter (Free)',
    deepseek => 'DeepSeek',
    openai => 'OpenAI',
  };

  String get baseUrl => switch (this) {
    pollinations => 'https://text.pollinations.ai/openai',
    gemini => 'https://generativelanguage.googleapis.com/v1beta/openai',
    groq => 'https://api.groq.com/openai/v1',
    openrouter => 'https://openrouter.ai/api/v1',
    deepseek => 'https://api.deepseek.com',
    openai => 'https://api.openai.com/v1',
  };

  String get defaultModel => switch (this) {
    pollinations => 'openai-fast',
    gemini => 'gemini-3.8-flash',
    groq => 'openai/gpt-oss-120b',
    openrouter => 'openrouter/free',
    deepseek => 'deepseek-chat',
    openai => 'gpt-4o-mini',
  };

  int get contextWindow => switch (this) {
    // Anonymous Pollinations caps prompts at ~16k characters (~4k tokens).
    pollinations => 4000,
    gemini => 1048576,
    // Groq free tier is 8,000 TPM total (input + output), so the window
    // the engine fills must stay inside it or every turn 413s.
    groq => 8192,
    openrouter => 131072,
    deepseek => 131072,
    openai => 128000,
  };

  /// Capped safely for free tiers (e.g. Groq's 8,000 TPM limit on gpt-oss-120b).
  int get maxTokens => switch (this) {
    pollinations => 1500,
    gemini => 32768,
    groq => 4096,
    openrouter => 16384,
    deepseek => 8192,
    openai => 16384,
  };

  List<String> get input => switch (this) {
    gemini || openrouter || openai => const ['text', 'image'],
    pollinations || groq || deepseek => const ['text'],
  };
}

typedef DeprecatedModelReplacement = ({String id, int contextWindow, int maxTokens, List<String>? input});

/// Retired/removed preset model IDs mapped automatically to their active replacement.
const Map<String, DeprecatedModelReplacement> deprecatedModelMigrations = {
  'gemini-2.5-flash': (
    id: 'gemini-3.8-flash',
    contextWindow: 1048576,
    maxTokens: 32768,
    input: ['text', 'image'],
  ),
  'llama-3.3-70b-versatile': (
    id: 'openai/gpt-oss-120b',
    contextWindow: 8192,
    maxTokens: 4096,
    input: ['text'],
  ),
  'meta-llama/llama-3.3-70b-instruct:free': (
    id: 'openrouter/free',
    contextWindow: 131072,
    maxTokens: 16384,
    input: ['text', 'image'],
  ),
};

const Map<String, String?> defaultReasoningEfforts = {
  'off': null,
  'low': 'low',
  'medium': 'medium',
  'high': 'high',
};

const Map<String, String?> geminiReasoningEfforts = {
  'off': null,
  'minimal': 'minimal',
  'low': 'low',
  'medium': 'medium',
  'high': 'high',
};

/// Lower-case host extracted from [baseUrl], or empty if unparseable.
String endpointHostOf(String baseUrl) => (Uri.tryParse(baseUrl.trim())?.host ?? '').toLowerCase();

bool isPollinationsEndpointUrl(String baseUrl) => endpointHostOf(baseUrl) == 'text.pollinations.ai';

/// Placeholder sent as the bearer token for the keyless Pollinations route;
/// the service needs no key, this only satisfies OpenAI-shaped clients.
const pollinationsFreeKey = 'pollinations-free';

bool isGeminiEndpointUrl(String baseUrl) => endpointHostOf(baseUrl) == 'generativelanguage.googleapis.com';

bool isGroqEndpointUrl(String baseUrl) => endpointHostOf(baseUrl) == 'api.groq.com';

bool isOpenRouterEndpointUrl(String baseUrl) => endpointHostOf(baseUrl) == 'openrouter.ai';

bool isDeepSeekEndpointUrl(String baseUrl) => endpointHostOf(baseUrl).endsWith('deepseek.com');

bool isOpenAiEndpointUrl(String baseUrl) => endpointHostOf(baseUrl) == 'api.openai.com';

/// True for model families that actually accept `reasoning_effort` parameters.
/// Non-reasoning models (such as `gpt-4o-mini`, `openrouter/free`, `deepseek-chat`)
/// reject or break when reasoning parameters are attached blindly.
bool supportsReasoningModelId(String modelId) {
  final lower = modelId.trim().toLowerCase();
  if (lower.isEmpty) return false;
  if (lower == 'openrouter/free' || lower.startsWith('gpt-4o') || lower.startsWith('gpt-4.1')) {
    return false;
  }
  return RegExp(
    r'(?:^|/)(?:gemini-2\.5|gemini-3|gpt-oss|o1|o3|o4|gpt-5|deepseek-reasoner|r1\b|qwq|qwen3|grok-3|grok-4)|thinking|reasoner',
  ).hasMatch(lower);
}

/// Endpoint compatibility flags for `pi-ai` / `dsh-llm-pi-ai` so non-OpenAI
/// gateways never receive `store` or OpenRouter `"effort": "none"` payloads.
Map<String, Object?>? compatForEndpoint(String baseUrl, {Object? existingCompat}) {
  final existing = existingCompat is Map ? Map<String, Object?>.from(existingCompat.cast<String, Object?>()) : null;
  final Map<String, Object?> patch;
  if (isPollinationsEndpointUrl(baseUrl) ||
      isGeminiEndpointUrl(baseUrl) ||
      isGroqEndpointUrl(baseUrl) ||
      isOpenRouterEndpointUrl(baseUrl)) {
    patch = {'supportsStore': false, 'maxTokensField': 'max_tokens', 'thinkingFormat': 'openai'};
  } else if (isDeepSeekEndpointUrl(baseUrl)) {
    patch = {'supportsStore': false, 'maxTokensField': 'max_tokens'};
  } else {
    return existing;
  }
  return {...?existing, ...patch};
}

/// Default `reasoningEffort` when activating [spec], keeping fast/free endpoints
/// off by default so requests do not fail or exhaust tight free-tier TPM caps.
String? defaultEffortForModel(ProviderModelSpec spec) {
  final efforts = spec.extra['reasoningEfforts'];
  if (efforts is! Map) return null;
  final lower = spec.id.toLowerCase();
  if (lower.contains('reasoner') || RegExp(r'(?:^|/)(?:o1|o3|o4)(?:$|[-])').hasMatch(lower)) {
    if (efforts.containsKey('medium')) return 'medium';
    if (efforts.containsKey('low')) return 'low';
  }
  return null;
}

bool _isLegacyGenericEfforts(Object? value) {
  if (value is! Map || value.length != defaultReasoningEfforts.length) return false;
  for (final entry in defaultReasoningEfforts.entries) {
    if (!value.containsKey(entry.key) || value[entry.key] != entry.value) return false;
  }
  return true;
}

int? _defaultContextWindow(String baseUrl, String id) {
  if (isPollinationsEndpointUrl(baseUrl)) return 4000;
  if (isGeminiEndpointUrl(baseUrl)) return 1048576;
  if (isGroqEndpointUrl(baseUrl)) return 8192;
  if (isOpenRouterEndpointUrl(baseUrl)) return 131072;
  if (isDeepSeekEndpointUrl(baseUrl)) return 131072;
  if (isOpenAiEndpointUrl(baseUrl)) return 128000;
  return null;
}

int? _capMaxTokens(String baseUrl, String id, int? current) {
  final cap = isPollinationsEndpointUrl(baseUrl)
      ? 1500
      : isGeminiEndpointUrl(baseUrl)
      ? 32768
      : isGroqEndpointUrl(baseUrl)
      ? 4096
      : isOpenRouterEndpointUrl(baseUrl)
      ? 16384
      : isDeepSeekEndpointUrl(baseUrl)
      ? 8192
      : isOpenAiEndpointUrl(baseUrl)
      ? 16384
      : null;
  if (cap == null) return current;
  if (current == null || current > cap) return cap;
  return current;
}

/// Normalizes a [ProviderModelSpec] for [baseUrl], migrating deprecated IDs,
/// clamping output token limits, setting endpoint `compat`, and ensuring
/// non-reasoning models do not receive unsupported `reasoning_effort` fields.
ProviderModelSpec normalizeModelSpecForEndpoint(
  ProviderModelSpec spec, {
  required String baseUrl,
  bool preserveUserNonReasoningEfforts = false,
}) {
  final migration = deprecatedModelMigrations[spec.id];
  final nextId = migration?.id ?? spec.id;
  var nextContext = migration?.contextWindow ?? spec.contextWindow ?? _defaultContextWindow(baseUrl, nextId);
  // A saved Groq spec from before the cap still carries a 131k window; the
  // engine would fill it and blow the 8,000 TPM free-tier limit (HTTP 413).
  if (isGroqEndpointUrl(baseUrl) && (nextContext == null || nextContext > 8192)) nextContext = 8192;
  final nextMaxTokens = migration?.maxTokens ?? _capMaxTokens(baseUrl, nextId, spec.maxTokens);
  final nextInput = (spec.input == null || spec.input!.isEmpty)
      ? (migration?.input ?? (nextId == 'openai/gpt-oss-120b' ? const ['text'] : const ['text', 'image']))
      : spec.input!;

  final extra = Map<String, Object?>.from(spec.extra);
  final reasoning = supportsReasoningModelId(nextId);
  final currentEfforts = extra['reasoningEfforts'];
  if (reasoning) {
    final targetEfforts = isGeminiEndpointUrl(baseUrl) ? geminiReasoningEfforts : defaultReasoningEfforts;
    if (!extra.containsKey('reasoningEfforts') || currentEfforts == false || migration != null) {
      extra['reasoningEfforts'] = targetEfforts;
    }
  } else {
    if (!extra.containsKey('reasoningEfforts') ||
        migration != null ||
        (!preserveUserNonReasoningEfforts && _isLegacyGenericEfforts(currentEfforts))) {
      extra['reasoningEfforts'] = false;
    }
  }

  final compat = compatForEndpoint(baseUrl, existingCompat: extra['compat']);
  if (compat != null) {
    extra['compat'] = compat;
  }

  return ProviderModelSpec(
    id: nextId,
    name: migration != null && spec.name == spec.id ? null : spec.name,
    contextWindow: nextContext,
    maxTokens: nextMaxTokens,
    input: nextInput,
    extra: extra,
  );
}

({bool ok, String? rawError, String? hint}) _probeSuccess() => (ok: true, rawError: null, hint: null);

({bool ok, String? rawError, String? hint}) _probeFail(String raw, String hint) =>
    (ok: false, rawError: raw, hint: hint);

String _hintForHttpError(int status, String message) {
  final lower = message.toLowerCase();
  if (status == 401 || status == 403) {
    if (lower.contains('referer') || lower.contains('restrict') || lower.contains('permission') || status == 403) {
      return 'Check API key permissions or restrictions (HTTP referrer/IP limits can block mobile apps).';
    }
    return 'API key was rejected. Verify the key is active and copied without extra characters.';
  }
  if (status == 404) {
    return 'Model ID or endpoint path was not found. Check the Base URL and model name.';
  }
  if (status == 402) {
    return 'Free limit reached for now (Pollinations allows about 1 reply every 45 seconds, ~100/day). Wait a little and try again, or add your own API key provider.';
  }
  if (status == 429) {
    return 'Rate limit or free quota exceeded on this key. Wait a moment or check provider quota.';
  }
  if (status == 400 || status == 422) {
    return 'Provider rejected the test request. Check model ID and request settings.';
  }
  if (status >= 500) {
    return 'Provider server returned a temporary error ($status). Try again in a moment.';
  }
  return 'Provider returned HTTP $status.';
}

String _extractProviderErrorMessage(String body) {
  final trimmed = body.trim();
  if (trimmed.isEmpty) return '';
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is List && decoded.isNotEmpty) {
      final first = decoded.first;
      if (first is Map && first['error'] is Map) {
        final msg = (first['error'] as Map)['message'];
        if (msg is String && msg.trim().isNotEmpty) return msg.trim();
      }
    }
    if (decoded is Map) {
      final err = decoded['error'];
      if (err is Map) {
        final msg = err['message'];
        final code = err['code'] ?? err['status'];
        if (msg is String && msg.trim().isNotEmpty) {
          return code != null ? '[$code] ${msg.trim()}' : msg.trim();
        }
      } else if (err is String && err.trim().isNotEmpty) {
        return err.trim();
      }
      final msg = decoded['message'];
      if (msg is String && msg.trim().isNotEmpty) return msg.trim();
    }
  } catch (_) {
    // Plain text or HTML response body; fall back to clipped raw snippet.
  }
  final singleLine = trimmed.replaceAll(RegExp(r'\s+'), ' ');
  return singleLine.length <= 280 ? singleLine : '${singleLine.substring(0, 280)}…';
}

bool _bodyIndicatesSuccess(ProviderApi api, String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return false;
    if (decoded['error'] != null) return false;
    return switch (api) {
      ProviderApi.openaiCompletions => decoded['choices'] is List && (decoded['choices'] as List).isNotEmpty,
      ProviderApi.openaiResponses =>
        decoded['id'] != null || decoded['output'] != null || decoded['output_text'] != null,
      ProviderApi.anthropicMessages => decoded['content'] is List || decoded['id'] != null,
    };
  } catch (_) {
    return false;
  }
}

/// Performs a single real, non-redirecting minimal completion probe to prove
/// [apiKey] + [baseUrl] + [modelId] actually answer before committing a provider.
Future<({bool ok, String? rawError, String? hint})> probeProviderCompletion({
  required ProviderApi api,
  required String baseUrl,
  required String apiKey,
  required String modelId,
  Map<String, String> headers = const {},
  Duration timeout = const Duration(seconds: 15),
  HttpClient Function()? httpClientFactory,
}) async {
  final cleanBase = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
  final targetPath = switch (api) {
    ProviderApi.openaiCompletions => '$cleanBase/chat/completions',
    ProviderApi.openaiResponses => '$cleanBase/responses',
    ProviderApi.anthropicMessages => '$cleanBase/v1/messages',
  };
  final uri = Uri.tryParse(targetPath);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return _probeFail('Invalid endpoint URL: $targetPath', 'Enter a valid HTTP/HTTPS Base URL.');
  }

  final lowerModel = modelId.trim().toLowerCase();
  final useMaxCompletionTokens =
      isOpenAiEndpointUrl(cleanBase) && RegExp(r'^(?:o1|o3|o4|gpt-5)(?:$|[-])').hasMatch(lowerModel);
  final payload = switch (api) {
    ProviderApi.openaiCompletions => <String, Object?>{
      'model': modelId,
      'messages': const [
        {'role': 'user', 'content': 'Reply with OK.'},
      ],
      if (useMaxCompletionTokens) 'max_completion_tokens': 16 else 'max_tokens': 16,
      'stream': false,
    },
    ProviderApi.openaiResponses => <String, Object?>{
      'model': modelId,
      'input': 'Reply with OK.',
      'max_output_tokens': 16,
    },
    ProviderApi.anthropicMessages => <String, Object?>{
      'model': modelId,
      'messages': const [
        {'role': 'user', 'content': 'Reply with OK.'},
      ],
      'max_tokens': 16,
    },
  };

  final client = (httpClientFactory?.call() ?? HttpClient())..connectionTimeout = timeout;
  try {
    final request = await client.postUrl(uri).timeout(timeout);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
    if (api == ProviderApi.anthropicMessages) {
      request.headers.set('x-api-key', apiKey);
      request.headers.set('anthropic-version', '2023-06-01');
    } else {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
    }
    for (final entry in headers.entries) {
      final k = entry.key.trim();
      if (k.isNotEmpty) request.headers.set(k, entry.value);
    }
    final bytes = utf8.encode(jsonEncode(payload));
    request.contentLength = bytes.length;
    request.add(bytes);
    final response = await request.close().timeout(timeout);
    final body = await utf8.decodeStream(response).timeout(timeout);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (_bodyIndicatesSuccess(api, body)) {
        return _probeSuccess();
      }
      final detail = _extractProviderErrorMessage(body);
      return _probeFail(
        'HTTP ${response.statusCode}: ${detail.isEmpty ? 'Unexpected response body' : detail}',
        'Endpoint answered HTTP ${response.statusCode} but did not return a valid model reply.',
      );
    }
    final detail = _extractProviderErrorMessage(body);
    final raw = detail.isEmpty ? 'HTTP ${response.statusCode}' : 'HTTP ${response.statusCode}: $detail';
    return _probeFail(raw, _hintForHttpError(response.statusCode, detail));
  } on TimeoutException {
    return _probeFail('Request timed out after ${timeout.inSeconds}s ($targetPath)', 'Check your internet connection or endpoint URL.');
  } on SocketException catch (e) {
    return _probeFail('Network error: ${e.message}', 'Could not reach provider host. Check internet connection or Base URL.');
  } catch (e) {
    return _probeFail('$e', 'Could not verify provider key.');
  } finally {
    client.close(force: true);
  }
}

bool _specsEqual(List<ProviderModelSpec> a, List<ProviderModelSpec> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (jsonEncode(a[i].toJson()) != jsonEncode(b[i].toJson())) return false;
  }
  return true;
}

/// Automatically migrates previously saved custom providers that still carry
/// retired preset model IDs (`gemini-2.5-flash`, `llama-3.3-70b-versatile`,
/// `meta-llama/llama-3.3-70b-instruct:free`), missing `compat`, oversized caps,
/// or unsafe `reasoningEfforts`, and ensures local phone-operator bindings exist.
Future<bool> migrateSavedProviders(
  ProviderBackend backend,
  ProviderKeyVault vault, {
  PhoneOperatorCredentialStore bindingStore = const PhoneOperatorCredentialStore(),
}) async {
  final settings = await backend.read();
  if (settings == null || !settings.writable) return false;

  final keys = backend.isLocal ? await vault.readAll() : const <String, String>{};
  int? revision = settings.revision;
  var changed = false;

  for (final profile in settings.profiles) {
    if (profile.route.startsWith('sub-') || profile.route == 'deepseek-official') continue;
    final api = ProviderApi.fromWire(profile.api);
    final baseUrl = profile.baseUrl?.trim() ?? '';
    if (api == null || baseUrl.isEmpty) continue;

    final normalizedModels = [
      for (final m in profile.models) normalizeModelSpecForEndpoint(m, baseUrl: baseUrl),
    ];

    if (!_specsEqual(profile.models, normalizedModels)) {
      try {
        await backend.update(
          profile.route,
          models: normalizedModels,
          expectedRevision: revision,
        );
        revision = null; // Revision advances after first write.
        changed = true;
      } catch (_) {
        // Best effort; another concurrent edit can take precedence.
      }
    }

    if (backend.isLocal && !kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final storedKey = keys[profile.route];
      if (storedKey != null && storedKey.isNotEmpty) {
        final keyRef = (profile.apiKeyEnv != null && profile.apiKeyEnv!.isNotEmpty)
            ? profile.apiKeyEnv!
            : deriveProviderKeyRef(profile.route);
        try {
          await bindingStore.save(
            profile.route,
            api: api,
            baseUrl: baseUrl,
            keyRef: keyRef,
            key: storedKey,
            headers: profile.headers,
          );
        } catch (_) {}
      }
    }
  }
  return changed;
}
