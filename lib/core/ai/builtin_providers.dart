import 'provider.dart';
import 'protocol/codec.dart';

/// Providers the app writes into `providers.json` on first run.
///
/// Each entry is a public endpoint with a shared credential — no signup,
/// no key management — so it ships enabled and usable out of the box.
/// Everything about an entry stays editable: the user can repoint the
/// endpoint (a regional host, a relay), swap the key for their own,
/// disable the provider, or delete it outright. [AiConfig.builtinsSeeded]
/// guarantees the seed happens once, so none of those choices is ever
/// overwritten by a later launch.
///
/// The seeded model list is deliberately small and best-effort: the
/// upstream rotates its free catalogue, and a stale id simply errors on
/// use until the user pulls a fresh list from the editor. What must not
/// be stale is the endpoint and credential — those are verified facts.
final List<AiProvider> aiBuiltinProviders = [
  AiProvider(
    id: 'kilo',
    name: 'Kilo',
    kind: AiProviderKind.builtin,
    endpoints: {AiProtocol.openaiChat: 'https://api.kilo.ai/api/openrouter/v1'},
    apiKey: 'anonymous',
    models: [
      // Virtual routers: they resolve to whatever free model is available,
      // so they survive catalogue churn better than pinned ids.
      AiProviderModel(
        id: 'kilo-auto/free',
        protocol: AiProtocol.openaiChat,
        enabled: true,
      ),
      AiProviderModel(
        id: 'openrouter/free',
        protocol: AiProtocol.openaiChat,
        enabled: true,
      ),
    ],
    enabled: true,
  ),
];
