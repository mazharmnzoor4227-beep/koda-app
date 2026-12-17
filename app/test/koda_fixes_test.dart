import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_app/companion/companion_voice_source.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/provider_presets.dart';
import 'package:dsh_app/state/turn_failure_text.dart';
import 'package:dsh_app/state/ui_mode_state.dart';
import 'package:dsh_app/update/update_config.dart';

class _DirectHttpOverrides extends HttpOverrides {}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'ui.mode': 'web'});
  });

  group('Provider presets & migration', () {
    test('free presets match active models and safe token limits', () {
      expect(FreeProviderPreset.gemini.defaultModel, 'gemini-3.8-flash');
      expect(FreeProviderPreset.groq.defaultModel, 'openai/gpt-oss-120b');
      expect(FreeProviderPreset.groq.maxTokens, 4096);
      expect(FreeProviderPreset.openrouter.defaultModel, 'openrouter/free');
      expect(FreeProviderPreset.openai.defaultModel, 'gpt-4o-mini');
    });

    test('migrates retired models, strips unsafe efforts, sets compat', () {
      final gemini = normalizeModelSpecForEndpoint(
        const ProviderModelSpec(id: 'gemini-2.5-flash', maxTokens: 128000),
        baseUrl: FreeProviderPreset.gemini.baseUrl,
      );
      expect(gemini.id, 'gemini-3.8-flash');
      expect(gemini.maxTokens, 32768);
      expect((gemini.extra['compat'] as Map)['supportsStore'], false);
      expect((gemini.extra['compat'] as Map)['maxTokensField'], 'max_tokens');

      final groq = normalizeModelSpecForEndpoint(
        const ProviderModelSpec(id: 'llama-3.3-70b-versatile', maxTokens: 32768),
        baseUrl: FreeProviderPreset.groq.baseUrl,
      );
      expect(groq.id, 'openai/gpt-oss-120b');
      expect(groq.maxTokens, 4096);
      expect((groq.extra['compat'] as Map)['supportsStore'], false);

      final openrouter = normalizeModelSpecForEndpoint(
        const ProviderModelSpec(
          id: 'meta-llama/llama-3.3-70b-instruct:free',
          extra: {'reasoningEfforts': defaultReasoningEfforts},
        ),
        baseUrl: FreeProviderPreset.openrouter.baseUrl,
      );
      expect(openrouter.id, 'openrouter/free');
      expect(openrouter.extra['reasoningEfforts'], false);
      expect((openrouter.extra['compat'] as Map)['thinkingFormat'], 'openai');

      final gpt4oMini = normalizeModelSpecForEndpoint(
        const ProviderModelSpec(
          id: 'gpt-4o-mini',
          extra: {'reasoningEfforts': defaultReasoningEfforts},
        ),
        baseUrl: FreeProviderPreset.openai.baseUrl,
      );
      expect(gpt4oMini.extra['reasoningEfforts'], false);
      expect(defaultEffortForModel(gpt4oMini), isNull);
    });

    test('probeProviderCompletion validates real reply and surfaces errors', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      var mode = 'ok';
      server.listen((req) async {
        await req.drain<void>();
        if (mode == 'ok') {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'id': 'chatcmpl-test',
                'choices': [
                  {
                    'index': 0,
                    'message': {'role': 'assistant', 'content': 'OK'},
                  },
                ],
              }),
            );
        } else {
          req.response
            ..statusCode = 403
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'error': {'code': 'PERMISSION_DENIED', 'message': 'API key expired'},
              }),
            );
        }
        await req.response.close();
      });

      final baseUrl = 'http://127.0.0.1:${server.port}';
      final ok = await HttpOverrides.runWithHttpOverrides(
        () => probeProviderCompletion(
          api: ProviderApi.openaiCompletions,
          baseUrl: baseUrl,
          apiKey: 'test-key',
          modelId: 'gemini-3.8-flash',
        ),
        _DirectHttpOverrides(),
      );
      expect(ok.ok, isTrue);

      mode = '403';
      final fail = await HttpOverrides.runWithHttpOverrides(
        () => probeProviderCompletion(
          api: ProviderApi.openaiCompletions,
          baseUrl: baseUrl,
          apiKey: 'bad-key',
          modelId: 'gemini-3.8-flash',
        ),
        _DirectHttpOverrides(),
      );
      expect(fail.ok, isFalse);
      expect(fail.rawError, contains('403'));
      expect(fail.rawError, contains('API key expired'));
      expect(fail.hint, isNotEmpty);
    });
  });

  group('Gemini TTS WAV wrapping & presets', () {
    test('wraps raw 24kHz PCM from Gemini TTS into valid RIFF WAV', () async {
      final rawPcm = Uint8List.fromList(List<int>.generate(480, (i) => i & 0xFF));
      final mockClient = MockClient((request) async {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {
                        'inlineData': {
                          'mimeType': 'audio/L16;codec=pcm;rate=24000',
                          'data': base64Encode(rawPcm),
                        },
                      },
                    ],
                  },
                },
              ],
            }),
          ),
          200,
        );
      });

      final settings = companionVoicePreset('gemini').build(
        const CompanionVoiceSettings(source: CompanionVoiceSource.preset, preset: 'gemini'),
        'fake-gemini-key',
        'Kore',
        'Speak naturally.',
      );

      final audio = await fetchCompanionVoice(settings, 'Hello KODA', mockClient);
      expect(audio.ext, 'wav');
      expect(audio.bytes.length, 44 + rawPcm.length);
      expect(ascii.decode(audio.bytes.sublist(0, 4)), 'RIFF');
      expect(ascii.decode(audio.bytes.sublist(8, 12)), 'WAVE');
      expect(companionAudioKind(audio.bytes), 'wav');
    });

    test('voice presets default to Gemini and contain no Chinese defaults', () {
      expect(const CompanionVoiceSettings().preset, 'gemini');
      expect(companionVoiceStyleDefault, isNot(contains(RegExp(r'[\u4e00-\u9fff]'))));
      expect(companionVoicePresets.map((p) => p.id), containsAll(['gemini', 'openai']));
      expect(companionVoicePresets.map((p) => p.id), isNot(contains('mimo')));
    });
  });

  group('Errors & Update config', () {
    test('turnFailureText classifies 404, INVALID_REQUEST, UNKNOWN_MODEL', () {
      expect(turnFailureText('UNKNOWN_MODEL'), isNot(equals(appL10n.chatErrTurn)));
      expect(turnFailureText('INVALID_REQUEST'), isNot(equals(appL10n.chatErrTurn)));
      expect(turnFailureText('PI_AI_ERROR', message: 'HTTP 404 model not found'), equals(appL10n.chatErrModelUnsupported));
      expect(turnFailureText('AUTH', message: '403 permission_denied'), equals(appL10n.chatErrForbidden));
    });

    test('defaultUpdateSources targets only GitHub Releases for KODA', () {
      final sources = defaultUpdateSources();
      expect(updateRepo, 'mazharmnzoor4227-beep/koda-app');
      expect(sources.mirrors.map((m) => m.id), ['github']);
      expect(sources.feed, isNull);
      expect(publicMirrors, isEmpty);
    });

    test('Gemini TTS preset uses a current model; PCM and WAV replies parse', () {
      final preset = companionVoicePreset('gemini');
      final built = preset.build(const CompanionVoiceSettings(), 'key', 'Kore', '');
      expect(built.customUrl, contains('gemini-3.8-flash-lite-tts'));
      String reply(String mime, List<int> bytes) => jsonEncode({
        'candidates': [
          {
            'content': {
              'parts': [
                {'text': 'ignored'},
                {
                  'inlineData': {'mimeType': mime, 'data': base64Encode(bytes)},
                },
              ],
            },
          },
        ],
      });
      final pcm = geminiTtsAudioFromJson(
        Uint8List.fromList(utf8.encode(reply('audio/L16;codec=pcm;rate=24000', [1, 0, 2, 0]))),
      );
      expect(pcm.ext, 'wav');
      expect(pcm.bytes.length, 48);
      expect(companionAudioKind(pcm.bytes), 'wav');
      final wavBytes = [...pcm.bytes];
      final wav = geminiTtsAudioFromJson(Uint8List.fromList(utf8.encode(reply('audio/wav', wavBytes))));
      expect(wav.ext, 'wav');
      expect(wav.bytes, wavBytes);
    });

    test('uiModeProvider stays native even if web was persisted', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final initial = container.read(uiModeProvider);
      expect(initial.web, isFalse);
      await container.read(uiModeProvider.notifier).set(UiMode.web);
      final after = container.read(uiModeProvider);
      expect(after.mode, UiMode.native);
      expect(after.web, isFalse);
    });
  });
}
