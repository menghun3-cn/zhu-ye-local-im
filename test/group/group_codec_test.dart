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
      groupId: '0123456789abcdef0123456789abcdef',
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
      expect(back!.groupId, '0123456789abcdef0123456789abcdef');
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

    test('carries a leave event whose actor is not the creator', () {
      final leaver = _fp('leaver');
      final leave = GroupOp(
        groupId: '0123456789abcdef0123456789abcdef',
        seq: 3,
        name: 'crew',
        members: {actor},
        dissolved: false,
        actor: leaver,
        eventId: 'evt-leave',
        event: const GroupEvent(kind: GroupEventKind.leave),
      );
      final back = GroupOp.tryDecode(leave.encode());
      expect(back, isNotNull);
      expect(back!.event.kind, GroupEventKind.leave);
      expect(back.actor, leaver);
      expect(back.members, {actor});
    });

    test('refuses a group id that is not 32 lowercase hex', () {
      for (final bad in ['xyz', 'A' * 32, 'g:abc', '${'a' * 31} ', 'a' * 33]) {
        expect(
          GroupOp.tryDecode(jsonEncode({...op().toJson(), 'g': bad})),
          isNull,
          reason: '"$bad" must not decode',
        );
      }
    });

    test('refuses a roster past the member bound', () {
      final oversized = {
        for (var i = 0; i < kMaxGroupMembers + 1; i++) _fp('m$i'),
      };
      expect(
        GroupOp.tryDecode(
          jsonEncode({
            ...op().toJson(),
            'members': [for (final m in oversized) m.hex],
          }),
        ),
        isNull,
      );
    });

    test('refuses a sequence outside the honest range', () {
      // Zero never starts a sequence, and past kMaxGroupSeq no honest
      // operation can ever arrive — the controller would reject it on
      // every path anyway, so the codec refuses it first.
      for (final seq in [0, -3, kMaxGroupSeq + 1, 1 << 40]) {
        expect(
          GroupOp.tryDecode(jsonEncode({...op(seq: seq).toJson()})),
          isNull,
          reason: 'seq $seq must not decode',
        );
      }
      expect(
        GroupOp.tryDecode(jsonEncode({...op(seq: kMaxGroupSeq).toJson()})),
        isNotNull,
        reason: 'the bound itself is still a legal sequence',
      );
    });
  });

  group('GroupChatEnvelope', () {
    final mentioned = _fp('mentioned');

    GroupChatEnvelope envelope() => GroupChatEnvelope(
      groupId: 'fedcba9876543210fedcba9876543210',
      messageId: 'msg-1',
      innerKind: PayloadKind.text,
      body: 'hello group',
      mentions: {mentioned},
    );

    test('round-trips through encode/tryDecode', () {
      final back = GroupChatEnvelope.tryDecode(envelope().encode());
      expect(back, isNotNull);
      expect(back!.groupId, 'fedcba9876543210fedcba9876543210');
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
          groupId: '0123456789abcdef0123456789abcdef',
          messageId: 'm',
          innerKind: kind,
          body: 'x',
        );
        // tryDecode reads the wire form, so hand it the JSON directly.
        final decoded = GroupChatEnvelope.tryDecode(nested.encode());
        expect(decoded, isNull, reason: '$kind must not nest');
      }
    });

    test('round-trips mention tokens beside the fingerprints', () {
      final withTokens = GroupChatEnvelope(
        groupId: 'fedcba9876543210fedcba9876543210',
        messageId: 'msg-2',
        innerKind: PayloadKind.text,
        body: '@老王 在吗',
        mentions: {mentioned},
        mentionTokens: {mentioned: '老王'},
      );
      final back = GroupChatEnvelope.tryDecode(withTokens.encode());
      expect(back, isNotNull);
      expect(back!.mentions, {mentioned});
      expect(back.mentionTokens, {mentioned: '老王'});
    });

    test('rejects malformed mention tokens', () {
      for (final att in [
        'not-a-list',
        ['not-a-map'],
        [
          {'f': 'bad-hex', 't': 'x'},
        ],
        [
          {'f': mentioned.hex},
        ],
        [
          {'f': mentioned.hex, 't': ''},
        ],
      ]) {
        expect(
          GroupChatEnvelope.tryDecode(
            jsonEncode({...envelope().toJson(), 'att': att}),
          ),
          isNull,
          reason: '$att',
        );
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

  group('mentionTokenRanges', () {
    test('matches whole names across latin and CJK text', () {
      final ranges = mentionTokenRanges('@小明。看 @Alice 和 @小明你好', [
        '小明',
        'Alice',
      ]);
      // "@小明。" ends at the ideographic full stop; "@小明你好" does not
      // count because the name continues; "@Alice" does.
      expect(ranges, hasLength(2));
      expect(ranges.first.start, 0);
      expect(ranges.first.end, '@小明'.length);
      expect(ranges.last.start, '@小明。看 '.length);
    });

    test('does not match inside another token or an email address', () {
      final ranges = mentionTokenRanges('mail@alice @bob @bobby', [
        'alice',
        'bob',
      ]);
      // "mail@alice" has a name character before the @; "@bob" inside
      // "@bobby" has a name character after the name.
      expect(ranges, hasLength(1));
      expect(ranges.single.start, 'mail@alice '.length);
      expect(ranges.single.end, 'mail@alice @bob'.length);
    });

    test('hangul and kana names behave like ideographs', () {
      final ranges = mentionTokenRanges('@김철수 안녕 @たなか。', ['김철수', 'たなか']);
      expect(ranges, hasLength(2));
    });
  });

  group('GroupPendingMessage', () {
    final peer = _fp('peer');
    final mentioned = _fp('mentioned');

    GroupPendingMessage chat() => GroupPendingMessage(
      groupId: 'abc123abc123abc123abc123abc123ab',
      messageId: 'm-1',
      peer: peer,
      kind: PayloadKind.group,
      innerKind: PayloadKind.text,
      body: 'queued words',
      mentions: {mentioned},
      at: DateTime.utc(2026, 1, 2, 3, 4, 5),
    );

    GroupPendingMessage ctl() => GroupPendingMessage(
      groupId: 'abc123abc123abc123abc123abc123ab',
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
      expect(back!.groupId, 'abc123abc123abc123abc123abc123ab');
      expect(back.messageId, 'm-1');
      expect(back.peer, peer);
      expect(back.kind, PayloadKind.group);
      expect(back.innerKind, PayloadKind.text);
      expect(back.body, 'queued words');
      expect(back.mentions, {mentioned});
      expect(back.mentionTokens, isEmpty);
      expect(back.attempts, 0);
      expect(back.at, chat().at);
    });

    test('round-trips mention tokens on a queued chat entry', () {
      final entry = GroupPendingMessage(
        groupId: '0123456789abcdef0123456789abcdef',
        messageId: 'm-2',
        peer: peer,
        kind: PayloadKind.group,
        innerKind: PayloadKind.text,
        body: '@老王 在吗',
        mentions: {mentioned},
        mentionTokens: {mentioned: '老王'},
        at: DateTime.utc(2026),
      );
      final back = GroupPendingMessage.tryDecode(entry.toJson());
      expect(back, isNotNull);
      expect(back!.mentions, {mentioned});
      expect(back.mentionTokens, {mentioned: '老王'});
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
        groupId: '0123456789abcdef0123456789abcdef',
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

    test('rejects an attempt count that would never retry', () {
      // A negative count sits under the retry ceiling forever; one past it
      // reads as already exhausted. Both are corruption, not state.
      for (final tries in [-100, -1, 1001]) {
        expect(
          GroupPendingMessage.tryDecode({...chat().toJson(), 'tries': tries}),
          isNull,
          reason: 'tries $tries must not decode',
        );
      }
      expect(
        GroupPendingMessage.tryDecode({...chat().toJson(), 'tries': 1000}),
        isNotNull,
        reason: 'the ceiling itself is still legal',
      );
    });

    test('rejects a timestamp too far in the future to ever expire', () {
      final future = DateTime.now()
          .add(const Duration(days: 30))
          .toIso8601String();
      expect(
        GroupPendingMessage.tryDecode({...chat().toJson(), 'ts': future}),
        isNull,
      );
      // A timestamp already past is fine — it simply retries immediately.
      final past = DateTime.now()
          .subtract(const Duration(days: 30))
          .toIso8601String();
      expect(
        GroupPendingMessage.tryDecode({...chat().toJson(), 'ts': past}),
        isNotNull,
      );
    });

    test('rejects a nested kind the envelope could never carry', () {
      for (final inner in ['group', 'groupCtl', 'clipboard']) {
        expect(
          GroupPendingMessage.tryDecode({...chat().toJson(), 'ik': inner}),
          isNull,
          reason: 'ik $inner must not decode',
        );
      }
    });

    test('clamps a negative byte count rather than trusting it', () {
      final back = GroupPendingMessage.tryDecode({
        ...chat().toJson(),
        'ik': 'file',
        'z': -5,
      });
      // A chat entry has no byte count; the file path is what carries
      // `z`, and a negative one is read as none rather than failing the
      // whole outbox file.
      expect(back, isNotNull);
      expect(back!.totalBytes, 0);
    });
  });
}
