import 'dart:convert';

import '../identity/device_descriptor.dart';
import '../identity/fingerprint.dart';

/// The most members one group may hold.
///
/// A bound, not a product decision: every management operation and every
/// chat envelope repeats the roster or the mention list, and an unbounded
/// one is a memory and bandwidth bill a paired Device could run up. Sixty-
/// four is far past any chat a person runs and far below anything that
/// could hurt.
const int kMaxGroupMembers = 64;

/// The highest sequence number a group operation may carry.
///
/// Legitimate sequences count management operations one at a time, so they
/// stay small for the life of any real group; the bound exists so a forged
/// operation cannot plant a sequence no honest operation will ever exceed —
/// which would freeze the group against every later, real update.
const int kMaxGroupSeq = 4096;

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
      name: DeviceDescriptor.sanitiseAlias(_string(json, 'name')),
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
  dissolve('dissolve'),

  /// A member left of its own accord.
  ///
  /// The one management operation whose actor is not the creator: a member
  /// removing *itself* changes nothing about anyone else's rights, so it is
  /// the one roster change a non-creator may announce. Receivers verify it
  /// is exactly that — actor out, everyone else unchanged — and nothing
  /// more.
  leave('leave');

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
  const GroupEvent({required this.kind, this.member, this.members = const []});

  /// What happened.
  final GroupEventKind kind;

  /// Who an add or a remove was about, when the operation names one.
  final Fingerprint? member;

  /// Everyone an add was about, when it was about several.
  ///
  /// [member] stays the single-name field the wire has always carried; an
  /// add of several Devices names them all here so the system line can say
  /// who joined rather than only who the snapshot's actor is.
  final List<Fingerprint> members;

  /// Every Device this event is about, [member] included when set.
  Set<Fingerprint> get subjects => {?member, ...members};

  /// This event as JSON.
  Map<String, Object?> toJson() => {
    'k': kind.wireName,
    if (member != null) 'm': member!.hex,
    if (members.isNotEmpty) 'ms': [for (final m in members) m.hex],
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
    final rawMembers = json['ms'];
    final members = <Fingerprint>[];
    if (rawMembers != null) {
      if (rawMembers is! List || rawMembers.length > kMaxGroupMembers) {
        return null;
      }
      for (final entry in rawMembers) {
        if (entry is! String) return null;
        try {
          members.add(Fingerprint(entry));
        } on FormatException {
          return null;
        }
      }
    }
    return GroupEvent(kind: kind, member: member, members: members);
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
      if (rawMembers is! List || rawMembers.length > kMaxGroupMembers) {
        return null;
      }
      final event = GroupEvent.fromJson(json['event']);
      if (event == null) return null;
      final groupId = _requiredString(json, 'g');
      final eventId = _requiredString(json, 'oid');
      final seq = _requiredInt(json, 'seq');
      if (!_isGroupId(groupId) ||
          !_isMessageId(eventId) ||
          seq < 1 ||
          seq > kMaxGroupSeq) {
        return null;
      }
      return GroupOp(
        groupId: groupId,
        seq: seq,
        name: DeviceDescriptor.sanitiseAlias(_requiredString(json, 'name')),
        members: {
          for (final member in rawMembers)
            Fingerprint(_asString(member, 'members[]')),
        },
        dissolved: json['dissolved'] == true,
        actor: Fingerprint(_requiredString(json, 'actor')),
        eventId: eventId,
        event: event,
      );
    } on Object {
      return null;
    }
  }

  /// Whether [value] is a group id this build minted: 32 lowercase hex.
  ///
  /// Checked on the way in rather than trusted, because the id is half of
  /// every conversation key and handle built from it — a peer that could
  /// name an arbitrary string there could aim records at keys that are not
  /// its to write.
  static bool _isGroupId(String value) =>
      value.length == 32 && RegExp(r'^[0-9a-f]+$').hasMatch(value);

  /// Whether [value] is an id a sender minted: hex, bounded.
  ///
  /// The same alphabet [_newUnsentId] draws from, so a forged id cannot
  /// carry the separators a handle is built with.
  static bool _isMessageId(String value) =>
      value.isNotEmpty &&
      value.length <= 64 &&
      RegExp(r'^[0-9a-zA-Z_-]+$').hasMatch(value);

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
