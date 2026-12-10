import 'dart:convert';

import 'package:local_transfer/core/core.dart';
import 'package:test/test.dart';

/// Answers chat requests with canned OpenAI-shaped bodies and records the
/// specs it was asked to send — the same seam `ai_router_test` uses.
final class FakeTransport implements AiTransport {
  final List<AiRequestSpec> sent = [];
  String replyContent = 'polished';
  int status = 200;

  @override
  Future<AiHttpResponse> send(AiRequestSpec request) async {
    sent.add(request);
    return AiHttpResponse(
      statusCode: status,
      bodyBytes: Stream.value(
        utf8.encode(
          jsonEncode({
            'choices': [
              {
                'message': {'role': 'assistant', 'content': replyContent},
              },
            ],
          }),
        ),
      ),
    );
  }
}

AiProvider _provider(String id, List<String> modelIds) => AiProvider(
  id: id,
  name: id,
  kind: AiProviderKind.custom,
  endpoints: const {AiProtocol.openaiChat: 'https://example.com/v1'},
  models: [
    for (final modelId in modelIds)
      AiProviderModel(
        id: modelId,
        protocol: AiProtocol.openaiChat,
        enabled: true,
      ),
  ],
);

void main() {
  group('aiPolishModelRef', () {
    test('prefers a routing group over bare provider models', () {
      final config = AiConfig(
        providers: [
          _provider('a', ['m1']),
        ],
        routingGroups: [
          AiRoutingGroup(id: 'main', name: 'Main', members: const ['a/m1']),
        ],
      );
      expect(aiPolishModelRef(config), 'group/main');
    });

    test('falls back to the first exposed model without groups', () {
      final config = AiConfig(
        providers: [
          _provider('a', ['m1', 'm2']),
        ],
      );
      expect(aiPolishModelRef(config), 'a/m1');
    });

    test('a configured default wins while it still resolves', () {
      final config = AiConfig(
        providers: [
          _provider('a', ['m1']),
          _provider('b', ['m2']),
        ],
        defaultModel: 'b/m2',
      );
      expect(aiPolishModelRef(config), 'b/m2');
    });

    test('a stale default falls back to automatic', () {
      final config = AiConfig(
        providers: [
          _provider('a', ['m1']),
        ],
        routingGroups: [
          AiRoutingGroup(id: 'main', name: 'Main', members: const ['a/m1']),
        ],
        // The model was renamed since the setting was written.
        defaultModel: 'a/gone',
      );
      expect(aiPolishModelRef(config), 'group/main');
    });

    test('an unparseable default falls back to automatic', () {
      final config = AiConfig(
        providers: [
          _provider('a', ['m1']),
        ],
        defaultModel: 'not-a-ref',
      );
      expect(aiPolishModelRef(config), 'a/m1');
    });

    test('nothing exposed answers null', () {
      expect(aiPolishModelRef(AiConfig()), isNull);
      expect(
        aiPolishModelRef(
          AiConfig(
            providers: [
              AiProvider(
                id: 'a',
                name: 'a',
                kind: AiProviderKind.custom,
                endpoints: const {
                  AiProtocol.openaiChat: 'https://example.com/v1',
                },
                models: const [
                  AiProviderModel(
                    id: 'm1',
                    protocol: AiProtocol.openaiChat,
                    enabled: false,
                  ),
                ],
              ),
            ],
          ),
        ),
        isNull,
      );
    });
  });

  group('polishAiText', () {
    late FakeTransport transport;
    late AiConfigStore store;
    late AiRouter router;

    setUp(() async {
      transport = FakeTransport();
      store = AiConfigStore(
        store: MemoryMessageStore(),
        secrets: SecretBox.withKey(List<int>.filled(32, 7)),
      );
      router = AiRouter(store: store, transport: transport);
      await store.save(
        AiConfig(
          providers: [
            _provider('a', ['m1']),
          ],
          routingGroups: [
            AiRoutingGroup(id: 'main', name: 'Main', members: const ['a/m1']),
          ],
        ),
      );
    });

    test('asks the automatic group and returns trimmed content', () async {
      transport.replyContent = '  你好，世界。  ';
      final polished = await polishAiText(router, store, 'hi');
      expect(polished, '你好，世界。');
      expect(
        transport.sent.single.url,
        'https://example.com/v1/chat/completions',
      );
    });

    test('the request carries the system prompt and the draft', () async {
      await polishAiText(router, store, '帮我看看这个');
      final body = jsonDecode(transport.sent.single.body!) as Map;
      final messages = body['messages'] as List;
      expect(messages, hasLength(2));
      expect((messages[0] as Map)['role'], 'system');
      expect((messages[0] as Map)['content'], aiPolishSystemPrompt);
      expect((messages[1] as Map)['content'], '帮我看看这个');
    });

    test('a configured polish prompt replaces the built-in one', () async {
      final config = await store.load();
      await store.save(config.copyWith(polishPrompt: '只输出大写。'));
      await polishAiText(router, store, 'hi');
      final body = jsonDecode(transport.sent.single.body!) as Map;
      final messages = body['messages'] as List;
      expect((messages[0] as Map)['content'], '只输出大写。');
    });

    test('an empty configured prompt falls back to the built-in one', () async {
      final config = await store.load();
      await store.save(config.copyWith(polishPrompt: ''));
      await polishAiText(router, store, 'hi');
      final body = jsonDecode(transport.sent.single.body!) as Map;
      final messages = body['messages'] as List;
      expect((messages[0] as Map)['content'], aiPolishSystemPrompt);
    });

    test('no exposed model throws before any request leaves', () async {
      await store.save(AiConfig());
      await expectLater(
        polishAiText(router, store, 'hi'),
        throwsA(isA<AiNoModelException>()),
      );
      expect(transport.sent, isEmpty);
    });

    test('an empty reply is an error, not a blank draft', () async {
      transport.replyContent = '   ';
      await expectLater(
        polishAiText(router, store, 'hi'),
        throwsA(isA<AiRequestException>()),
      );
    });
  });
}
