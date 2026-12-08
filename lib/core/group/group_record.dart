import 'dart:convert';

import '../identity/fingerprint.dart';

/// The key a group conversation is stored and addressed under.
///
/// A direct conversation is keyed by the peer's Fingerprint hex; a group
/// conversation is keyed by this prefix plus the group's id, so the two can
/// never collide — a Fingerprint is 64 hex characters and a group id is 32,
/// and neither contains the separator.
String groupConversationKey(String groupId) => 'g:$groupId';

/// Whether [key] names a group conversation rather than a direct one.
bool isGroupConversationKey(String key) => key.startsWith('g:');

/// The group id inside a [groupConversationKey], or null for a direct key.
String? groupIdOfConversationKey(String key) =>
    isGroupConversationKey(key) ? key.substring(2) : null;

/// One chat group as this Device knows it.
///
/// A group is a named subset of the Owner Group roster: every member is a
/// Device that already paired into the same Owner Group, which is what makes
/// a Session — and therefore a message — possible between any two of them
/// without any new trust machinery. Membership and name are *state*, not a
/// log: every management operation carries the whole resulting snapshot, so
/// a Device that sees a newer [seq] simply replaces what it held and two
/// members can never disagree about what the group is.
///
/// [creator] is the only Device allowed to change [name], [members] or
/// [dissolved]: every member may chat, and only the creator manages. That is
/// enforced twice — the creator only ever sends management operations, and a
/// receiver drops any operation whose actor is not the recorded creator.
final class GroupRecord {
  /// Builds a group from explicit fields.
  const GroupRecord({
    required this.id,
    required this.name,
    required this.creator,
    required this.members,
    required this.seq,
    this.dissolved = false,
  });

  /// This group's stable id, 32 lowercase hex characters.
  final String id;

  /// What the group is called. Sanitised like an Alias before it is kept.
  final String name;

  /// The Device that created the group and alone may manage it.
  final Fingerprint creator;

  /// Every Device in the group, this one included when it is a member.
  final Set<Fingerprint> members;

  /// The sequence number of the newest management operation applied.
  ///
  /// Operations only ever move forward: an operation whose [GroupOp.seq] is
  /// not greater than this is a duplicate or an older snapshot and is
  /// dropped. Because every operation carries the full resulting state,
  /// applying the newest one is all the convergence there is.
  final int seq;

  /// Whether the creator dissolved the group.
  ///
  /// A dissolved group keeps its conversation as read-only history — the
  /// messages stay, the composer goes — which is why the record survives
  /// rather than being deleted on the operation that ended it.
  final bool dissolved;

  /// Whether this Device is still in [members].
  ///
  /// A Device removed from a group keeps the record and its history but can
  /// neither send nor receive in it; the conversation list hides it.
  bool has(Fingerprint fingerprint) => members.contains(fingerprint);

  /// Whether the group still takes messages from this Device.
  bool get isLive => !dissolved;

  /// This group as JSON.
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'creator': creator.hex,
    'members': [for (final member in members) member.hex],
    'seq': seq,
    if (dissolved) 'dissolved': true,
  };

  /// Reads a group back, throwing [FormatException] on anything malformed.
  ///
  /// Strict for the same reason a message record is: the file is written by
  /// this code, so a shape it does not recognise is a bug or a hand-edit.
  static GroupRecord fromJson(Map<String, Object?> json) {
    final rawMembers = json['members'];
    if (rawMembers is! List) {
      throw const FormatException('"members" must be a list');
    }
    return GroupRecord(
      id: _string(json, 'id'),
      name: _string(json, 'name'),
      creator: Fingerprint(_string(json, 'creator')),
      members: {
        for (final member in rawMembers)
          Fingerprint(_asString(member, 'members[]')),
      },
      seq: _int(json, 'seq'),
      dissolved: json['dissolved'] == true,
    );
  }

  static String _string(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value is! String) {
      throw FormatException('"$key" must be a string');
    }
    return value;
  }

  static String _asString(Object? value, String where) {
    if (value is! String) {
      throw FormatException(
        '$where must be a string, got ${value.runtimeType}',
      );
    }
    return value;
  }

  static int _int(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value is! int) {
      throw FormatException('"$key" must be an integer');
    }
    return value;
  }

  @override
  String toString() =>
      'GroupRecord($id, "$name", ${members.length} members, seq $seq)';
}

/// What kind of change a management operation announces, for the system
/// line a group conversation draws.
///
/// The operation itself carries the whole resulting [GroupRecord] state, so
/// the event is decoration: it exists so a member's screen can say *what
/// happened* rather than only *that something did*. [member] names who an
/// add or a remove was about, when there was one.
enum GroupEventKind {
  /// The group was created.
  create('create'),

  /// The group was renamed.
  rename('rename'),

  /// Members were added.
  add('add'),

  /// A member was removed.
  remove('remove'),

  /// The group was dissolved.
  dissolve('dissolve');

  const GroupEventKind(this.wireName);

  /// The value used inside the operation's JSON.
  final String wireName;

  /// Resolves a wire value, or null when it is not one this build knows.
  static GroupEventKind? fromWireName(String value) {
    for (final kind in GroupEventKind.values) {
      if (kind.wireName == value) return kind;
    }
    return null;
  }
}

/// The decorative half of a management operation: what happened, to whom.
final class GroupEvent {
  /// Builds an event.
  const GroupEvent({required this.kind, this.member});

  /// What happened.
  final GroupEventKind kind;

  /// Who an add or a remove was about, when the operation names one.
  final Fingerprint? member;

  /// This event as JSON.
  Map<String, Object?> toJson() => {
    'k': kind.wireName,
    if (member != null) 'm': member!.hex,
  };

  /// Reads an event back, or null when it is not one this build understands.
  static GroupEvent? fromJson(Object? json) {
    if (json is! Map) return null;
    final raw = json['k'];
    if (raw is! String) return null;
    final kind = GroupEventKind.fromWireName(raw);
    if (kind == null) return null;
    final rawMember = json['m'];
    Fingerprint? member;
    if (rawMember != null) {
      if (rawMember is! String) return null;
      try {
        member = Fingerprint(rawMember);
      } on FormatException {
        return null;
      }
    }
    return GroupEvent(kind: kind, member: member);
  }
}

/// One management operation: a full snapshot of the group after a change.
///
/// It travels as the body of a `groupCtl` Transfer, so it inherits the whole
/// reliable-delivery path a chat message does — sealed channel, ordered
/// delivery per Session, digest-free inline body. [seq] is what makes the
/// snapshots converge: the creator increments it on every change and a
/// receiver applies an operation only when it is newer than what it holds.
final class GroupOp {
  /// Builds an operation.
  const GroupOp({
    required this.groupId,
    required this.seq,
    required this.name,
    required this.members,
    required this.dissolved,
    required this.actor,
    required this.eventId,
    required this.event,
  });

  /// The group this operation is about.
  final String groupId;

  /// The sequence number of the resulting state.
  final int seq;

  /// The group's name after the operation.
  final String name;

  /// The group's members after the operation.
  final Set<Fingerprint> members;

  /// Whether the group is dissolved after the operation.
  final bool dissolved;

  /// The Device that issued it — always the creator, enforced on receipt.
  final Fingerprint actor;

  /// This operation's own id, unique per operation.
  ///
  /// What names the system message an applied operation leaves in the group
  /// conversation, the way a chat message's id names the message.
  final String eventId;

  /// What the operation announces, for the system line.
  final GroupEvent event;

  /// The [GroupRecord] this operation produces.
  GroupRecord get record => GroupRecord(
    id: groupId,
    name: name,
    creator: actor,
    members: members,
    seq: seq,
    dissolved: dissolved,
  );

  /// This operation as JSON.
  Map<String, Object?> toJson() => {
    'v': 1,
    'g': groupId,
    'seq': seq,
    'name': name,
    'members': [for (final member in members) member.hex],
    'dissolved': dissolved,
    'actor': actor.hex,
    'oid': eventId,
    'event': event.toJson(),
  };

  /// The operation's JSON body, as it travels in a Transfer's `text`.
  String encode() => jsonEncode(toJson());

  /// Reads an operation back, or null when it is not one this build
  /// understands.
  ///
  /// Null rather than a throw: an operation arrives over the wire from a
  /// peer, and a peer that sends something unreadable is answered by
  /// ignoring it, not by failing the Session that carried it.
  static GroupOp? tryDecode(String text) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on Object {
      return null;
    }
    if (decoded is! Map) return null;
    final json = decoded.cast<String, Object?>();
    if (json['v'] != 1) return null;
    try {
      final rawMembers = json['members'];
      if (rawMembers is! List) return null;
      final event = GroupEvent.fromJson(json['event']);
      if (event == null) return null;
      return GroupOp(
        groupId: _requiredString(json, 'g'),
        seq: _requiredInt(json, 'seq'),
        name: _requiredString(json, 'name'),
        members: {
          for (final member in rawMembers)
            Fingerprint(_asString(member, 'members[]')),
        },
        dissolved: json['dissolved'] == true,
        actor: Fingerprint(_requiredString(json, 'actor')),
        eventId: _requiredString(json, 'oid'),
        event: event,
      );
    } on Object {
      return null;
    }
  }

  static String _requiredString(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value is! String) throw FormatException('"$key" must be a string');
    return value;
  }

  static int _requiredInt(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value is! int) throw FormatException('"$key" must be an integer');
    return value;
  }

  static String _asString(Object? value, String where) {
    if (value is! String) {
      throw FormatException(
        '$where must be a string, got ${value.runtimeType}',
      );
    }
    return value;
  }

  @override
  String toString() => 'GroupOp($groupId, seq $seq, ${event.kind.wireName})';
}
