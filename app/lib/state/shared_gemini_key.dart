import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../secrets/secure_storage.dart';
import 'provider_keys.dart';
import 'provider_presets.dart';
import 'providers_state.dart';

/// Legacy key slot kept only for backwards compatibility if a user previously
/// stored a key before configuring Models > Gemini. Never prompted separately.
const legacyGeminiLiveKeyStorage = 'koda_gemini_live_api_key';

/// Resolves the single saved Gemini API key from Models / Providers, checking:
/// 1) Any configured custom provider whose endpoint host is
///    `generativelanguage.googleapis.com` and has a key in [ProviderKeyVault],
/// 2) Any stored local provider key whose route contains `gemini`,
/// 3) Legacy `koda_gemini_live_api_key` fallback if present.
Future<String?> resolveSharedGeminiKey({
  ProviderBackend? backend,
  required ProviderKeyVault vault,
  AppSecureStorage secureStorage = const AppSecureStorage(),
}) async {
  final keys = await vault.readAll();
  if (backend != null) {
    try {
      final settings = await backend.read();
      if (settings != null) {
        for (final profile in settings.profiles) {
          if (isGeminiEndpointUrl(profile.baseUrl ?? '')) {
            final key = keys[profile.route]?.trim();
            if (key != null && key.isNotEmpty) return key;
          }
        }
      }
    } catch (_) {
      // Fall back to vault scan below if backend isn't reachable yet.
    }
  }

  for (final entry in keys.entries) {
    if (entry.key.toLowerCase().contains('gemini') && entry.value.trim().isNotEmpty) {
      return entry.value.trim();
    }
  }

  final legacy = (await secureStorage.read(key: legacyGeminiLiveKeyStorage))?.trim();
  if (legacy != null && legacy.isNotEmpty) return legacy;
  return null;
}

final sharedGeminiKeyProvider = FutureProvider.autoDispose<String?>((ref) async {
  final backend = ref.watch(providerBackendProvider);
  final vault = ref.watch(providerKeyVaultProvider);
  return resolveSharedGeminiKey(backend: backend, vault: vault);
});

class LiveCallActiveNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setActive(bool active) => state = active;
}

/// True while a Gemini Live Call is connecting or active, preventing
/// Read-Aloud playback from overlapping with bidirectional voice audio.
final liveCallActiveProvider = NotifierProvider<LiveCallActiveNotifier, bool>(LiveCallActiveNotifier.new);
