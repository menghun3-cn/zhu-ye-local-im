/// The app's first built-in AI feature: polishing the message draft in the
/// composer before it is sent.
///
/// The feature has no model picker of its own — it asks [AiConfig] which
/// reference to use ([AiConfig.defaultModel]), and "automatic" means the
/// routing groups first: a group is the configuration's own answer to "which
/// member should serve", carrying failover the way a bare `provider/model`
/// does not. With no groups the first exposed provider model serves.
library;

import 'ai_message.dart';
import 'ai_router.dart';
import 'provider.dart';
import 'provider_store.dart';

/// The reference [config] says the polish feature should ask, or null when
/// nothing is exposed at all.
///
/// A configured [AiConfig.defaultModel] wins only while it still names an
/// exposed reference — a model the user later disabled or deleted falls back
/// to automatic rather than failing every polish until someone notices.
String? aiPolishModelRef(AiConfig config) {
  final refs = config.exposedModelRefs();
  final configured = config.defaultModel;
  if (configured != null && configured.isNotEmpty) {
    final parsed = AiModelRef.parse(configured);
    if (parsed != null && refs.contains(configured)) {
      return configured;
    }
  }
  for (final ref in refs) {
    if (ref.startsWith('group/')) return ref;
  }
  return refs.isEmpty ? null : refs.first;
}

/// Thrown when the polish feature has no model to ask — distinct from
/// [AiRequestException] because "nothing is configured" and "the configured
/// thing failed" are different sentences to whoever pressed the button.
final class AiNoModelException implements Exception {
  const AiNoModelException();

  @override
  String toString() => 'AiNoModelException';
}

/// The built-in system prompt — the default [AiConfig.polishPrompt]
/// falls back to.
///
/// Kept in one place because both the wording and the "output only the
/// polished text" contract are the feature: a model that answers with
/// commentary would have its commentary written into the user's draft.
/// A configured prompt replaces it wholesale — the contract then belongs
/// to whoever wrote the prompt.
const String aiPolishSystemPrompt =
    '你是即时通讯消息的润色助手。用户会给你一段待发送的消息草稿，'
    '请输出润色后的版本：更通顺、礼貌、清晰，保持原意、语气和语言'
    '（中文草稿输出中文，英文草稿输出英文，混合内容保持原有语言比例）。'
    '只输出润色后的文本本身：不要解释、不要前后缀、不要引号、不要 Markdown。';

/// Sends [source] through the router for polishing and returns the text.
///
/// Throws [AiNoModelException] when nothing is exposed,
/// [AiRequestException] when every member of the resolved reference fails,
/// and [AiRequestException] again when the reply comes back empty — an
/// empty polish is not a polish, and writing it into the composer would
/// delete the user's draft.
Future<String> polishAiText(
  AiRouter router,
  AiConfigStore store,
  String source,
) async {
  final config = await store.load();
  final ref = aiPolishModelRef(config);
  if (ref == null) {
    throw const AiNoModelException();
  }
  final custom = config.polishPrompt;
  final reply = await router.chat(
    AiChatRequest(
      model: ref,
      messages: [
        AiMessage(
          role: AiRole.system,
          content: custom != null && custom.trim().isNotEmpty
              ? custom
              : aiPolishSystemPrompt,
        ),
        AiMessage(role: AiRole.user, content: source),
      ],
    ),
  );
  if (reply is! AiFullReply) {
    // A non-streamed request is answered whole by every codec; anything
    // else is a router surprise worth reporting rather than polling.
    throw const AiRequestException('the model did not answer');
  }
  final polished = reply.response.content.trim();
  if (polished.isEmpty) {
    throw const AiRequestException('the model returned an empty reply');
  }
  return polished;
}
