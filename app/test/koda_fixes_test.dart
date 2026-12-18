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
import 'package:dsh_app/performance/performance_policy.dart';
import 'package:dsh_app/pets/pet_prefs.dart';
import 'package:dsh_app/pets/pet_state.dart';
import 'package:dsh_app/phone/phone_channel.dart';
import 'package:dsh_app/speech/call/gemini_live_call.dart';
import 'package:dsh_app/state/agent_settings_state.dart';
import 'package:dsh_app/state/chat_latency.dart';
import 'package:dsh_app/state/connector_status_cache.dart';
import 'package:dsh_app/state/fast_cloud_chat.dart';
import 'package:dsh_app/state/provider_presets.dart';
import 'package:dsh_app/state/turn_failure_text.dart';
import 'package:dsh_app/state/ui_mode_state.dart';
import 'package:dsh_app/ui/remote/agent_settings_page.dart';
import 'package:dsh_app/update/update_config.dart';
import 'package:dsh_app/voice/wake_word_controller.dart';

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

  group('KODA 2.3.0 improvements', () {
    test('wake word sensitivity, keywords, RMS energy gate, and Infinix detection work', () {
      expect(sensitivityToThreshold(0.0), closeTo(0.55, 0.001));
      expect(sensitivityToThreshold(1.0), closeTo(0.15, 0.001));
      expect(sensitivityToThreshold(0.5), closeTo(0.35, 0.001));

      expect(parseWakeKeywordTag('@HI_KODA'), WakeKeywordMatch.hiKoda);
      expect(parseWakeKeywordTag('@HEY_KODA'), WakeKeywordMatch.heyKoda);
      expect(parseWakeKeywordTag('@KODA_STOP'), WakeKeywordMatch.kodaStop);
      expect(parseWakeKeywordTag('  '), isNull);

      final silence = Uint8List(320);
      expect(pcmInt16Rms(silence), 0);

      final loud = Uint8List(4);
      final bd = ByteData.sublistView(loud);
      bd.setInt16(0, 1000, Endian.little);
      bd.setInt16(2, -1000, Endian.little);
      expect(pcmInt16Rms(loud), closeTo(1000, 0.01));

      final infinix = WakeNativeStatus.fromMap({'manufacturer': 'INFINIX', 'brand': 'Infinix', 'batteryExempt': true});
      expect(infinix.isInfinixOrTranssion, isTrue);
      expect(infinix.batteryExempt, isTrue);
    });

    test('fast chat prompt classifier, latency metrics, and autoStartLocal under lightweight mode', () {
      expect(promptNeedsEngineTools('What is the capital of Pakistan?'), isFalse);
      expect(promptNeedsEngineTools('Explain bubble sort in simple words'), isFalse);
      expect(promptNeedsEngineTools('Open WhatsApp and send hello to Ali'), isTrue);
      expect(promptNeedsEngineTools('Read /sdcard/Download/notes.txt and run git status'), isTrue);

      final defaults = PerformanceDefaults.resolve(
        const PerformanceSnapshot(device: {'tier': 'medium'}, thermal: {'lightweight': true}),
        const PerformancePrefs(fastMode: true),
      );
      expect(defaults.lightweight, isTrue);
      expect(defaults.blur, isFalse);
      expect(defaults.reduceMotion, isTrue);
      expect(defaults.autoStartLocal, isTrue);
      expect(defaults.petEnabled, isTrue);

      final sw = LatencyStopwatch(kind: 'fast_chat', route: 'gemini')
        ..markEngineReady()
        ..markRequestSent()
        ..markFirstToken()
        ..markFirstVisible()
        ..markComplete();
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(chatLatencyProvider.notifier).commit(sw);
      final recorded = container.read(chatLatencyProvider);
      expect(recorded.length, 1);
      expect(recorded.first.summaryLine(), contains('fast_chat(gemini)'));
    });

    test('agents list shows OpenCode, Gemini CLI, Qwen Code, and curates free OpenCode models', () {
      expect(visibleAcpAgentIds, containsAll(['acp:opencode', 'acp:agy', 'acp:gemini', 'acp:qwen']));
      expect(installableAgentIds, containsAll(['acp:opencode', 'acp:gemini', 'acp:qwen']));
      expect(openCodeFreeModels, isNotEmpty);
      expect(openCodeFreeModels.every((m) => m.$1.startsWith('opencode/')), isTrue);
    });

    test('English ARB contains zero CJK characters and zero DSH Go brand leakage', () {
      final arbFile = File('lib/l10n/app_en.arb');
      expect(arbFile.existsSync(), isTrue);
      final map = jsonDecode(arbFile.readAsStringSync()) as Map<String, Object?>;
      final cjk = RegExp(r'[\u4e00-\u9fff\u3400-\u4dbf]');
      final dshBrand = RegExp(r'\b(DSH Go|dsh-go)\b', caseSensitive: false);
      for (final entry in map.entries) {
        if (entry.key.startsWith('@')) continue;
        final v = '${entry.value}';
        expect(cjk.hasMatch(v), isFalse, reason: 'CJK leaked in English key ${entry.key}: $v');
        expect(dshBrand.hasMatch(v), isFalse, reason: 'DSH Go brand leaked in ${entry.key}: $v');
      }
    });
  });

  group('KODA 2.4.0 fixes & features', () {
    test('wake startup circuit breaker auto-disables after a crash guard was left active', () async {
      SharedPreferences.setMockInitialValues({
        'koda_wake_word_enabled': true,
        'koda_wake_starting_guard': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final res = await resolveWakeStartupGuard(prefs);
      expect(res.enabled, isFalse);
      expect(res.autoDisabled, isTrue);
      expect(prefs.getBool('koda_wake_word_enabled'), isFalse);
      expect(prefs.getBool('koda_wake_starting_guard'), isFalse);
    });

    test('wake startup guard also honors native auto-disable marker', () async {
      SharedPreferences.setMockInitialValues({
        'koda_wake_word_enabled': true,
        'koda_wake_auto_disabled': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final res = await resolveWakeStartupGuard(prefs);
      expect(res.enabled, isFalse);
      expect(res.autoDisabled, isTrue);
      expect(prefs.getBool('koda_wake_auto_disabled'), isFalse);
    });

    test('PhonePolicies defaults voiceAllowOrdinarySteps to true and round-trips cleanly', () {
      const defaults = PhonePolicies();
      expect(defaults.voiceAllowOrdinarySteps, isTrue);
      expect(defaults.toWire()['voiceAllowOrdinarySteps'], isTrue);

      final parsedOff = PhonePolicies.fromMap({'voiceAllowOrdinarySteps': false});
      expect(parsedOff.voiceAllowOrdinarySteps, isFalse);
      expect(parsedOff.withVoiceAllowOrdinarySteps(true).voiceAllowOrdinarySteps, isTrue);
    });

    test('Gemini Live preset voices cover all 8 multilingual free presets and match Companion presets', () {
      const expected = ['Kore', 'Aoede', 'Puck', 'Charon', 'Fenrir', 'Leda', 'Orus', 'Zephyr'];
      expect(kGeminiPresetVoices.map((v) => v.id).toList(), expected);
      final companionGemini = companionVoicePreset('gemini').voices.map((v) => v.id).toList();
      expect(companionGemini, containsAll(expected));
    });
  });

  group('KODA 2.5.0 Bug Hunter fixes', () {
    test('KWS encoder ONNX binary is the verified non-mobile export (>4.5MB)', () {
      final enc = File('assets/speech/kws/encoder.int8.onnx');
      expect(enc.existsSync(), isTrue);
      expect(enc.lengthSync(), greaterThan(4500000));
    });

    test('notification smallIcon and monochrome icon use non-overlapping panda contour without whales', () {
      final stat = File('android/app/src/main/res/drawable/ic_stat_dsh.xml').readAsStringSync();
      final mono = File('android/app/src/main/res/drawable/ic_launcher_monochrome.xml').readAsStringSync();
      expect(stat, contains('M8.637,7.357'));
      expect(mono, contains('M8.637,7.357'));
      expect(builtInPets, isNot(contains('whale-girl')));
      expect(PetSize.small.bodyHeight, 32);
      expect(PetSize.medium.bodyHeight, 44);
      expect(PetSize.large.bodyHeight, 58);

      final arb = File('lib/l10n/app_en.arb').readAsStringSync();
      final map = jsonDecode(arb) as Map<String, Object?>;
      for (final entry in map.entries) {
        if (entry.key.startsWith('@')) continue;
        expect('${entry.value}'.toLowerCase(), isNot(contains('whale')), reason: 'Whale leaked in ${entry.key}');
      }
    });

    test('ConnectorStatusCache detects Notion queries and inspects status cleanly without blocking', () {
      expect(ConnectorStatusCache.matchConnectorQuery('Check my Notion workspace'), 'notion');
      expect(ConnectorStatusCache.matchConnectorQuery('How are my connectors doing?'), 'all');
      expect(ConnectorStatusCache.matchConnectorQuery('What is the capital of France?'), isNull);

      final offlineSnap = ConnectorCheckSnapshot(
        checkedAt: DateTime.now(),
        engineConnected: false,
        installedBundles: const [],
        accounts: const [],
        mcpServers: const [],
        customMcp: const [],
        hostMcp: const [],
        elapsedMs: 4,
      );
      final notionStatus = ConnectorStatusCache.inspectTarget(offlineSnap, 'notion');
      expect(notionStatus.installed, isFalse);
      expect(notionStatus.signedIn, isFalse);
      expect(notionStatus.summary, contains('Notion'));
    });

    test('promptNeedsEngineTools routes simple coding explanations fast while keeping tool requests on engine', () {
      expect(promptNeedsEngineTools('Explain how Python asyncio works'), isFalse);
      expect(promptNeedsEngineTools('Send message on WhatsApp to Muzaffar'), isTrue);
      expect(promptNeedsEngineTools('python script.py'), isTrue);
    });
  });

  group('KODA 2.6.0 Hotfix verification', () {
    test('duplicate WakeOverlayBar is deleted and zero showLiveBar calls remain', () {
      expect(File('android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/voice/WakeOverlayBar.kt').existsSync(), isFalse);
      final callPage = File('lib/ui/speech/gemini_live_call_page.dart').readAsStringSync();
      final liveCall = File('lib/speech/call/gemini_live_call.dart').readAsStringSync();
      final wakeCtrl = File('lib/voice/wake_word_controller.dart').readAsStringSync();
      expect(callPage, isNot(contains('showLiveBar')));
      expect(liveCall, isNot(contains('onLiveBarUpdate')));
      expect(wakeCtrl, isNot(contains('showLiveBar')));
    });

    test('ScreenFormat.kt rolePrefix regex has balanced parentheses and ProGuard keeps phone a11y', () {
      final sf = File('android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/a11y/ScreenFormat.kt').readAsStringSync();
      final line = sf.split('\n').firstWhere((l) => l.contains('private val rolePrefix'));
      // Strip escaped parens \\( before counting grouping parens.
      final stripped = line.replaceAll(r'\\(', '');
      final openParens = '('.allMatches(stripped).length;
      final closeParens = ')'.allMatches(stripped).length;
      expect(openParens, closeParens, reason: 'Unbalanced parens in ScreenFormat rolePrefix');

      final pg = File('android/app/proguard-rules.pro').readAsStringSync();
      expect(pg, contains('io.github.ccch1mneyyy.dsh_app.phone.a11y.**'));
      expect(pg, contains('io.github.ccch1mneyyy.dsh_app.phone.PhoneCore'));
    });

    test('ConnectorStatusCache handles Roman Urdu status questions with 0 tokens and excludes page edits', () {
      expect(ConnectorStatusCache.matchConnectorQuery('Notion connect he deko'), 'notion');
      expect(ConnectorStatusCache.isStatusOnlyQuery('Notion connect he deko'), isTrue);
      expect(ConnectorStatusCache.isStatusOnlyQuery('Is Notion connected?'), isTrue);
      expect(ConnectorStatusCache.isStatusOnlyQuery('How are my connectors?'), isTrue);
      expect(ConnectorStatusCache.isStatusOnlyQuery('Search Notion for Q4 sprint notes'), isFalse);
      expect(ConnectorStatusCache.isStatusOnlyQuery('Create a new page in Notion'), isFalse);
    });
  });

  group('KODA 2.8.1 fixes', () {
    test('default pet is deepy-whale and koda-panda migration reverts cleanly while preserving user packs', () async {
      expect(builtInPets, ['deepy-whale', 'pink-fish']);
      expect(defaultPetId, 'deepy-whale');

      SharedPreferences.setMockInitialValues({
        'pet.pack': 'koda-panda',
        'pet.migrated_panda_v1': true,
        'pet.side_dock': 'left',
        'pet.side_y': 0.5,
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(petPrefsProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final loaded = container.read(petPrefsProvider);
      expect(loaded.loaded, isTrue);
      expect(loaded.packId, 'deepy-whale');
      expect(loaded.packExplicit, isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('pet.pack'), 'deepy-whale');
      expect(prefs.containsKey('pet.migrated_panda_v1'), isFalse);
      expect(prefs.containsKey('pet.side_dock'), isFalse);
      expect(prefs.containsKey('pet.side_y'), isFalse);

      SharedPreferences.setMockInitialValues({
        'pet.pack': 'user-panda',
      });
      final userContainer = ProviderContainer();
      addTearDown(userContainer.dispose);
      userContainer.read(petPrefsProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final userLoaded = userContainer.read(petPrefsProvider);
      expect(userLoaded.packId, 'user-panda');
      expect(userLoaded.packExplicit, isTrue);
    });

    test('AgentChatDefaultsController learns observed model when backend has no model chooser', () async {
      SharedPreferences.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(agentChatDefaultsProvider('acp:freebuff').notifier);
      await notifier.learn(const AgentSessionCapabilities(model: 'DeepSeek V4.1 Flash'));
      final defaults = container.read(agentChatDefaultsProvider('acp:freebuff'));
      expect(defaults.model, 'DeepSeek V4.1 Flash');
      expect(defaults.models, isEmpty);
    });
  });
}
