import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/connection_state.dart';
import '../../state/models_state.dart' show findModel;
import '../../state/phone_operator_settings.dart';
import '../../state/provider_keys.dart';
import '../../state/settings_state.dart';
import 'phone_operator_config.dart';
import 'phone_operator_credentials.dart';
import 'phone_operator_model.dart';

/// Native session IDs belong to the local engine, independently of which host
/// or chat is currently visible. Never activate a session to inspect its model.
Future<PhoneOperatorModel?> loadPhoneOperatorModel(Ref ref, String sessionId) async {
  final connection = ref.read(localConnectionProvider).value;
  if (connection == null) return null;
  final client = connection.client;
  final preferred = await ref.read(phoneOperatorModelPreferenceProvider.future);
  if (!ref.mounted) return null;
  final officialKey = ref.read(settingsProvider).apiKey;
  final vault = ref.read(providerKeyVaultProvider);
  final (projections, catalog, section) = await (
    client.projections(sessionId),
    client.listModels(),
    client.settingsSection(piAiSettingsNs),
  ).wait;
  if (!ref.mounted || projections == null) return null;

  final providerSettings = section == null ? null : ProviderSettings.fromSection(section);
  final storedKeys = await vault.readAll();
  final lookupCache = <String, PhoneOperatorModelLookup?>{};
  bool? officialVerified;

  Future<PhoneOperatorModel?> tryModel(ModelInfo? model) async {
    if (model == null) return null;
    if (model.provider == 'deepseek-official') {
      if (officialKey.trim().isEmpty) return null;
      officialVerified ??= await _officialEndpoint(client, (await client.settingsSection('llm-deepseek'))?.value);
      return officialPhoneOperatorModel(model, officialKey, verified: officialVerified!);
    }
    final profile = providerSettings?.byRoute(model.provider);
    if (profile == null || !keyedPhoneOperatorRoute(profile)) return null;
    final lookup = lookupCache.containsKey(profile.route)
        ? lookupCache[profile.route]
        : (lookupCache[profile.route] = await _localRoute(profile, Future.value(storedKeys), section));
    return lookup?.call(model);
  }

  final candidates = <ModelSelection>[
    ?preferred,
    ?projections.nextModel,
    ?catalog.defaultSelection,
  ];
  for (final selection in candidates) {
    final resolved = await tryModel(findModel(catalog, selection));
    if (resolved != null) return resolved;
  }

  // Fallback when no operator preference is saved yet: prefer Gemini custom
  // routes first, then any other bound local custom route, then DeepSeek.
  final geminiRoutes = <String>{
    for (final p in providerSettings?.profiles ?? const <ProviderProfile>[])
      if ((p.baseUrl ?? '').toLowerCase().contains('generativelanguage.googleapis.com')) p.route,
  };
  final orderedModels = <ModelInfo>[
    for (final m in catalog.models)
      if (geminiRoutes.contains(m.provider)) m,
    for (final m in catalog.models)
      if (!geminiRoutes.contains(m.provider) && m.provider != 'deepseek-official') m,
    for (final m in catalog.models)
      if (m.provider == 'deepseek-official') m,
  ];
  for (final model in orderedModels) {
    final resolved = await tryModel(model);
    if (resolved != null) return resolved;
  }
  return null;
}

Future<bool> _officialEndpoint(DshClient client, Map<String, Object?>? settings) async {
  if (settings == null) return false;
  final status = settings['baseURL'] == null ? await client.describeCredentials(['DEEPSEEK_BASE_URL']) : null;
  return phoneOperatorUsesOfficialEndpoint(
    settings,
    baseEnvironmentAbsent: status?['DEEPSEEK_BASE_URL']?.configured == false,
  );
}

Future<PhoneOperatorModelLookup?> _localRoute(
  ProviderProfile profile,
  Future<Map<String, String>> keys,
  SettingsSection? section,
) async {
  const store = PhoneOperatorCredentialStore();
  var (stored, binding) = await (keys, store.read(profile.route)).wait;
  final key = stored[profile.route];
  final baseUrl = profile.baseUrl ?? '';
  if (binding == null && key != null && key.isNotEmpty && baseUrl.isNotEmpty) {
    final api = ProviderApi.fromWire(profile.api);
    final keyRef = profile.apiKeyEnv;
    if (api != null && keyRef != null && keyRef.isNotEmpty) {
      binding = PhoneOperatorCredentialBinding.saved(
        api: api,
        baseUrl: baseUrl,
        keyRef: keyRef,
        key: key,
        headers: profile.headers,
      );
      if (binding != null) {
        try {
          await store.save(
            profile.route,
            api: api,
            baseUrl: baseUrl,
            keyRef: keyRef,
            key: key,
            headers: profile.headers,
          );
        } catch (_) {}
      }
    }
  }
  return bindPhoneOperatorRoute(profile, key, binding, _providerCompat(section, profile.route));
}

/// Lists models the phone can call directly using this device's configuration.
Future<List<ModelInfo>> listPhoneOperatorModels(Ref ref) async {
  final connection = ref.watch(localConnectionProvider.future);
  final officialKey = ref.watch(settingsProvider.select((settings) => settings.apiKey));
  final vault = ref.watch(providerKeyVaultProvider);
  final local = await connection;
  if (local == null || !local.isLocal) return const [];
  final client = local.client;
  final (catalog, settings) = await (client.listModels(), client.describeSettings()).wait;
  final official = settings.namespaces['llm-deepseek']?.value;
  final custom = settings.namespaces[piAiSettingsNs]?.section;
  final providers = custom == null ? null : ProviderSettings.fromSection(custom);
  final models = catalog.models;
  final routes = models.map((model) => model.provider).toSet();
  final keyed = [
    for (final p in providers?.profiles ?? const <ProviderProfile>[])
      if (routes.contains(p.route) && keyedPhoneOperatorRoute(p)) p,
  ];
  final keys = keyed.isEmpty ? Future.value(const <String, String>{}) : vault.readAll();
  var verified = false;
  final lookups = <String, PhoneOperatorModelLookup?>{};
  final officialLookup = routes.contains('deepseek-official') && officialKey.trim().isNotEmpty
      ? _officialEndpoint(client, official)
      : Future.value(false);
  final customLookup = Future.wait(
    keyed.map((p) async {
      final lookup = await _localRoute(p, keys, custom);
      lookups[p.route] = lookup;
      return MapEntry(p.route, lookup);
    }),
  );
  List<ModelInfo> available() => [
    for (final model in models)
      if (model.provider == 'deepseek-official' ? verified : lookups[model.provider]?.call(model) != null) model,
  ];

  try {
    await (officialLookup.then((value) => verified = value), customLookup).wait;
  } on ParallelWaitError {
    final partial = available();
    if (partial.isEmpty) rethrow;
    return partial;
  }
  return available();
}

Map<String, Object?> _providerCompat(SettingsSection? section, String route) {
  final routes = section?.value['providers'];
  final profile = routes is Map ? routes[route] : null;
  final compat = profile is Map ? profile['compat'] : null;
  return compat is Map<String, Object?> ? compat : const {};
}
