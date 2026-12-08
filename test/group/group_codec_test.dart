import 'dart:convert';

import 'package:local_transfer/core/core.dart';
import 'package:test/test.dart';

Fingerprint _fp(String label) => Fingerprint.ofPublicKey(label.codeUnits);

void main() {
  group('group conversation keys', () {
    test('round-trip a group id and refuse a direct key', () {
      const id = '0123456789abcdef0123456789abcdef';
      final key = groupConversationKey(id);
      expect(isGroupConversationKey(key), isTrue);
      expect(groupIdOfConversationKey(key), id);
      expect(isGroupConversationKey(_fp('a').hex), isFalse);
      expect(groupIdOfConversationKey(_fp('a').hex), isNull);
    });
  });

  group('GroupRecord', () {
    final creator = _fp('creator');
    final members = {_fp('a'), _fp('b'), creator};

    test('round-trips through JSON', () {
      final record = GroupRecord(
        id: 'deadbeef',
        name: 'weekend',
        creator: creator,
        members: members,
        seq: 3,
        dissolved: true,
      );
      final back = GroupRecord.fromJson(
        jsonDecode(jsonEncode(record.toJson())) as Map<String, Object?>,
      );
      expect(back.id, record.id);
      expect(back.name, record.name);
      expect(back.creator, creator);
      expect(back.members, members);
      expect(back.seq, 3);
      expect(back.dissolved, isTrue);
    });

    test('rejects a shape it did not write', () {
      expect(
        () => GroupRecord.fromJson(const {'id': 'x'}),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => GroupRecord.fromJson(const {
          'id': 'x',
          'name': 'n',
          'creator': 'not-a-fingerprint',
          'members': <Object?>[],
          'seq': 1,
        }),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('GroupOp', () {
    final actor = _fp('creator');
    final member = _fp('member');

    GroupOp op({int seq = 2, bool dissolved = false}) => GroupOp(
      groupId: 'cafebabe',
      seq: seq,
      name: 'renamed',
      members: {actor, member},
      dissolved: dissolved,
      actor: actor,
      eventId: 'evt-1',
      event: GroupEvent(kind: GroupEventKind.rename),
    );

    test('round-trips through encode/tryDecode', () {
      final back = GroupOp.tryDecode(op(dissolved: true).encode());
      expect(back, isNotNull);
      expect(back!.groupId, 'cafebabe');
      expect(back.seq, 2);
      expect(back.name, 'renamed');
      expect(back.members, {actor, member});
      expect(back.dissolved, isTrue);
      expect(back.actor, actor);
      expect(back.eventId, 'evt-1');
      expect(back.event.kind, GroupEventKind.rename);
      expect(back.record.creator, actor);
      expect(back.record.seq, 2);
    });

    test('answers null for anything it does not understand', () {
      expect(GroupOp.tryDecode('not json'), isNull);
      expect(GroupOp.tryDecode('{"v":2}'), isNull);
      expect(GroupOp.tryDecode('{"v":1}'), isNull);
      expect(
        GroupOp.tryDecode(
          jsonEncode({
            ...op().toJson(),
            'members': ['bad'],
          }),
        ),
        isNull,
      );
      expect(
        GroupOp.tryDecode(
          jsonEncode({
            ...op().toJson(),
            'event': {'k': 'explode'},
          }),
        ),
        isNull,
      );
    });
  });

  group('GroupChatEnvelope', () {
    final mentioned = _fp('mentioned');

    GroupChatEnvelope envelope() => GroupChatEnvelope(
      groupId: 'feedface',
      messageId: 'msg-1',
      innerKind: PayloadKind.text,
      body: 'hello group',
      mentions: {mentioned},
    );

    test('round-trips through encode/tryDecode', () {
      final back = GroupChatEnvelope.tryDecode(envelope().encode());
      expect(back, isNotNull);
      expect(back!.groupId, 'feedface');
      expect(back.messageId, 'msg-1');
      expect(back.innerKind, PayloadKind.text);
      expect(back.body, 'hello group');
      expect(back.mentions, {mentioned});
    });

    test('never nests a group or clipboard kind inside itself', () {
      for (final kind in [
        PayloadKind.group,
        PayloadKind.groupCtl,
        PayloadKind.clipboard,
      ]) {
        final nested = GroupChatEnvelope(
          groupId: 'g',
          messageId: 'm',
          innerKind: kind,
          body: 'x',
        );
        // tryDecode reads the wire form, so hand it the JSON directly.
        final decoded = GroupChatEnvelope.tryDecode(nested.encode());
        expect(decoded, isNull, reason: '$kind must not nest');
      }
    });

    test('answers null for malformed input', () {
      expect(GroupChatEnvelope.tryDecode('plain text'), isNull);
      expect(GroupChatEnvelope.tryDecode('{"v":9}'), isNull);
      expect(
        GroupChatEnvelope.tryDecode(
          jsonEncode({...envelope().toJson(), 'at': 'not-a-list'}),
        ),
        isNull,
      );
      expect(
        GroupChatEnvelope.tryDecode(
          jsonEncode({
            ...envelope().toJson(),
            'at': ['bad-hex'],
          }),
        ),
        isNull,
      );
      expect(
        GroupChatEnvelope.tryDecode(
          jsonEncode({...envelope().toJson(), 'b': 42}),
        ),
        isNull,
      );
    });
  });

  group('GroupPendingMessage', () {
    final peer = _fp('peer');
    final mentioned = _fp('mentioned');

    GroupPendingMessage chat() => GroupPendingMessage(
      groupId: 'abc123',
      messageId: 'm-1',
      peer: peer,
      kind: PayloadKind.group,
      innerKind: PayloadKind.text,
      body: 'queued words',
      mentions: {mentioned},
      at: DateTime.utc(2026, 1, 2, 3, 4, 5),
    );

    GroupPendingMessage ctl() => GroupPendingMessage(
      groupId: 'abc123',
      messageId: 'op-1',
      peer: peer,
      kind: PayloadKind.groupCtl,
      body: '{"v":1}',
      at: DateTime.utc(2026, 1, 2, 3, 4, 5),
      attempts: 2,
    );

    test('round-trips a chat entry', () {
      final back = GroupPendingMessage.tryDecode(chat().toJson());
      expect(back, isNotNull);
      expect(back!.groupId, 'abc123');
      expect(back.messageId, 'm-1');
      expect(back.peer, peer);
      expect(back.kind, PayloadKind.group);
      expect(back.innerKind, PayloadKind.text);
      expect(back.body, 'queued words');
      expect(back.mentions, {mentioned});
      expect(back.attempts, 0);
      expect(back.at, chat().at);
    });

    test('round-trips a management entry and its attempts', () {
      final back = GroupPendingMessage.tryDecode(ctl().toJson());
      expect(back, isNotNull);
      expect(back!.kind, PayloadKind.groupCtl);
      expect(back.innerKind, isNull);
      expect(back.attempts, 2);
      expect(back.withAttempt().attempts, 3);
    });

    test('round-trips a file entry', () {
      final entry = GroupPendingMessage(
        groupId: 'g',
        messageId: 'm',
        peer: peer,
        kind: PayloadKind.group,
        innerKind: PayloadKind.file,
        filePath: '/tmp/a.bin',
        names: const ['a.bin'],
        totalBytes: 10,
        appOwned: true,
        at: DateTime.utc(2026),
      );
      final back = GroupPendingMessage.tryDecode(entry.toJson());
      expect(back, isNotNull);
      expect(back!.filePath, '/tmp/a.bin');
      expect(back.names, ['a.bin']);
      expect(back.totalBytes, 10);
      expect(back.appOwned, isTrue);
    });

    test('answers null for a kind the outbox does not carry', () {
      expect(
        GroupPendingMessage.tryDecode({...chat().toJson(), 'k': 'text'}),
        isNull,
      );
      expect(GroupPendingMessage.tryDecode('nope'), isNull);
      expect(GroupPendingMessage.tryDecode(null), isNull);
    });
  });
}
