import 'dart:convert';

import '../identity/fingerprint.dart';
import '../protocol/messages.dart';
import 'group_record.dart';

/// One chat message inside a group, carried in a `group` Transfer's body.
///
/// The wire shape is deliberately thin: the Transfer already carries the
/// reliability, ordering and verification, so the envelope only has to say
/// *which* group the message belongs to, *which* message it is, and what the
/// message itself is. [innerKind] is the [PayloadKind] the message would have
/// had in a direct conversation — the recipient decodes the Transfer as a
/// group envelope and then renders the inner kind as the bubble.
///
/// [messageId] is minted by the sender once and reused verbatim by every
/// member's copy, which is what makes the message one message: each member's
/// copy lands under the same `group + author + messageId` handle, and a
/// resend of the same envelope is recognised as the same message rather than
/// a second one.
final class GroupChatEnvelope {
  /// Builds an envelope.
  const GroupChatEnvelope({
    required this.groupId,
    required this.messageId,
    required this.innerKind,
    required this.body,
    this.mentions = const {},
    this.mentionTokens = const {},
  });

  /// The group the message belongs to.
  final String groupId;

  /// The sender-minted message id.
  final String messageId;

  /// What the message is, in direct-conversation terms.
  final PayloadKind innerKind;

  /// The message's own body for kinds that carry one inline — the text or
  /// emoji payload. Empty for a file or an image, whose bytes travel as
  /// Transfer items exactly as they would in a direct conversation.
  final String body;

  /// The members this message @-mentions, as Fingerprints.
  final Set<Fingerprint> mentions;

  /// The text token each mention was written as, by member.
  ///
  /// [mentions] alone cannot be verified by the receiver: the token that
  /// named a member is resolved against the *sender's* local names — a
  /// remark only the sender has — so re-parsing the body with the
  /// receiver's names finds nothing and the mention is lost. Carrying the
  /// token itself lets the receiver check the body really contains
  /// `@`[token] without knowing what the sender calls anybody. A member
  /// mentioned without a token (an explicit set, not a parsed `@name`)
  /// simply has no entry here.
  final Map<Fingerprint, String> mentionTokens;

  /// The member Fingerprints a `mentions` JSON array names, or null when the
  /// value is not a list of Fingerprint hex strings.
  static Set<Fingerprint>? _mentionsFrom(Object? json) {
    if (json == null) return const {};
    if (json is! List) return null;
    final mentions = <Fingerprint>{};
    for (final entry in json) {
      if (entry is! String) return null;
      try {
        mentions.add(Fingerprint(entry));
      } on FormatException {
        return null;
      }
    }
    return mentions;
  }

  /// The member → token pairs an `att` JSON array names, or null when the
  /// value is not a list of `{'f': hex, 't': name}` objects.
  static Map<Fingerprint, String>? _mentionTokensFrom(Object? json) {
    if (json == null) return const {};
    if (json is! List) return null;
    final tokens = <Fingerprint, String>{};
    for (final entry in json) {
      if (entry is! Map) return null;
      final map = entry.cast<String, Object?>();
      final fingerprint = map['f'];
      final token = map['t'];
      if (fingerprint is! String ||
          token is! String ||
          token.isEmpty ||
          token.length > 128) {
        return null;
      }
      try {
        tokens[Fingerprint(fingerprint)] = token;
      } on FormatException {
        return null;
      }
    }
    return tokens;
  }

  /// This envelope as JSON.
  Map<String, Object?> toJson() => {
    'v': 1,
    'g': groupId,
    'm': messageId,
    'k': innerKind.wireName,
    'b': body,
    if (mentions.isNotEmpty) 'at': [for (final m in mentions) m.hex],
    if (mentionTokens.isNotEmpty)
      'att': [
        for (final entry in mentionTokens.entries)
          {'f': entry.key.hex, 't': entry.value},
      ],
  };

  /// The envelope's JSON body, as it travels in a Transfer's `text`.
  String encode() => jsonEncode(toJson());

  /// Reads an envelope back, or null when it is not one this build
  /// understands — a peer that sends something unreadable is ignored, not
  /// allowed to fail the Session that carried it.
  static GroupChatEnvelope? tryDecode(String text) {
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
      // fromWireName throws on an unknown kind; the catch below answers null.
      final inner = PayloadKind.fromWireName(_requiredString(json, 'k'));
      if (inner == PayloadKind.group ||
          inner == PayloadKind.groupCtl ||
          inner == PayloadKind.clipboard) {
        return null;
      }
      final body = json['b'];
      if (body != null && body is! String) return null;
      final mentions = _mentionsFrom(json['at']);
      if (mentions == null || mentions.length > kMaxGroupMembers) {
        return null;
      }
      final mentionTokens = _mentionTokensFrom(json['att']);
      if (mentionTokens == null || mentionTokens.length > kMaxGroupMembers) {
        return null;
      }
      final groupId = _requiredString(json, 'g');
      final messageId = _requiredString(json, 'm');
      if (!_isGroupId(groupId) || !_isMessageId(messageId)) return null;
      return GroupChatEnvelope(
        groupId: groupId,
        messageId: messageId,
        innerKind: inner,
        body: body as String? ?? '',
        mentions: mentions,
        mentionTokens: mentionTokens,
      );
    } on Object {
      return null;
    }
  }

  /// Whether [value] is a group id this build minted: 32 lowercase hex.
  static bool _isGroupId(String value) =>
      value.length == 32 && RegExp(r'^[0-9a-f]+$').hasMatch(value);

  /// Whether [value] is a sender-minted message id: bounded hex alphabet.
  static bool _isMessageId(String value) =>
      value.isNotEmpty &&
      value.length <= 64 &&
      RegExp(r'^[0-9a-zA-Z_-]+$').hasMatch(value);

  static String _requiredString(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value is! String) throw const FormatException('a required string');
    return value;
  }

  @override
  String toString() =>
      'GroupChatEnvelope($groupId, $messageId, ${innerKind.wireName})';
}

/// Whether [ch] can be part of a name an `@`-mention is written against.
///
/// The boundary rule for mention matching, shared by the controller that
/// resolves mentions and the bubble that highlights them: ASCII word
/// characters plus the scripts aliases are actually written in — CJK
/// ideographs, kana, hangul — and nothing else. `。` ends a mention;
/// `你` continues one.
bool isMentionNameChar(String ch) {
  if (ch.isEmpty) return false;
  final code = ch.codeUnitAt(0);
  return code == 0x5f ||
      (code >= 0x30 && code <= 0x39) ||
      (code >= 0x41 && code <= 0x5a) ||
      (code >= 0x61 && code <= 0x7a) ||
      // Hiragana, katakana and the CJK iteration marks.
      (code >= 0x3040 && code <= 0x30ff) ||
      code == 0x3005 ||
      code == 0x3007 ||
      // CJK unified ideographs, extension A, and compatibility ideographs.
      (code >= 0x3400 && code <= 0x4dbf) ||
      (code >= 0x4e00 && code <= 0x9fff) ||
      (code >= 0xf900 && code <= 0xfaff) ||
      // Hangul syllables and jamo.
      (code >= 0xac00 && code <= 0xd7af) ||
      (code >= 0x1100 && code <= 0x11ff);
}

/// The ranges of whole-token `@`[name] occurrences inside [text], for every
/// name in [names].
///
/// The same rule the controller's mention resolution uses, so what the
/// composer counted as a mention is what a bubble highlights: a token only
/// counts when the characters on both of its sides cannot be part of a
/// name. Ranges may overlap when one name is a prefix of another — callers
/// that draw them sort and de-duplicate.
List<({int start, int end})> mentionTokenRanges(
  String text,
  Iterable<String> names,
) {
  final ranges = <({int start, int end})>[];
  for (final name in names) {
    if (name.isEmpty) continue;
    final token = '@$name';
    var index = text.indexOf(token);
    while (index >= 0) {
      final before = index == 0 ? '' : text[index - 1];
      final afterIndex = index + token.length;
      final after = afterIndex >= text.length ? '' : text[afterIndex];
      if (!isMentionNameChar(before) && !isMentionNameChar(after)) {
        ranges.add((start: index, end: afterIndex));
      }
      index = text.indexOf(token, index + 1);
    }
  }
  ranges.sort((a, b) => a.start.compareTo(b.start));
  return ranges;
}

/// A group message waiting for a member that is not reachable yet.
///
/// The queue is deliberately dumb: it stores exactly what a send would have
/// carried — the member, the message id, and enough of the payload to rebuild
/// the Transfer when the member's Session comes up. Nothing here is trusted;
/// it is re-decoded and re-validated on flush exactly as a fresh send would
/// be, so a corrupted entry fails the same way a corrupted composer would.
final class GroupPendingMessage {
  /// Builds a pending entry.
  const GroupPendingMessage({
    required this.groupId,
    required this.messageId,
    required this.peer,
    required this.kind,
    this.innerKind,
    this.body,
    this.mentions = const {},
    this.mentionTokens = const {},
    this.filePath,
    this.names = const [],
    this.totalBytes = 0,
    this.appOwned = false,
    required this.at,
    this.attempts = 0,
  });

  /// The group the message belongs to.
  final String groupId;

  /// The sender-minted message id.
  final String messageId;

  /// The member this copy is queued for.
  final Fingerprint peer;

  /// The wire kind of the Transfer that will carry it: `group` for a chat
  /// message, `groupCtl` for a management operation.
  final PayloadKind kind;

  /// For a queued chat message, the kind the bubble will show.
  final PayloadKind? innerKind;

  /// For a queued chat message, the inline body (text or emoji payload).
  /// For a queued management operation, the operation's JSON.
  final String? body;

  /// For a queued chat message, who it @-mentions.
  final Set<Fingerprint> mentions;

  /// For a queued chat message, the token each mention was written as —
  /// see [GroupChatEnvelope.mentionTokens].
  final Map<Fingerprint, String> mentionTokens;

  /// For a queued file or image, the local path the bytes are read from on
  /// flush.
  final String? filePath;

  /// The names the file or image will be offered under.
  final List<String> names;

  /// The byte count the file or image declares.
  final int totalBytes;

  /// Whether a queued image came from the clipboard rather than a picked
  /// file — it keeps the app-owned flag so the receiver lands it the same
  /// way a direct send would.
  final bool appOwned;

  /// When the message was queued.
  final DateTime at;

  /// How many times a flush has tried and failed, for diagnostics.
  final int attempts;

  /// This entry with [attempts] incremented.
  GroupPendingMessage withAttempt() => GroupPendingMessage(
    groupId: groupId,
    messageId: messageId,
    peer: peer,
    kind: kind,
    innerKind: innerKind,
    body: body,
    mentions: mentions,
    mentionTokens: mentionTokens,
    filePath: filePath,
    names: names,
    totalBytes: totalBytes,
    appOwned: appOwned,
    at: at,
    attempts: attempts + 1,
  );

  /// This entry as JSON.
  Map<String, Object?> toJson() => {
    'g': groupId,
    'm': messageId,
    'p': peer.hex,
    'k': kind.wireName,
    if (innerKind != null) 'ik': innerKind!.wireName,
    if (body != null) 'b': body,
    if (mentions.isNotEmpty) 'at': [for (final m in mentions) m.hex],
    if (mentionTokens.isNotEmpty)
      'att': [
        for (final entry in mentionTokens.entries)
          {'f': entry.key.hex, 't': entry.value},
      ],
    if (filePath != null) 'f': filePath,
    if (names.isNotEmpty) 'n': names,
    if (totalBytes > 0) 'z': totalBytes,
    if (appOwned) 'ao': true,
    'ts': at.toIso8601String(),
    'tries': attempts,
  };

  /// Reads an entry back, or null when it is not one this build understands.
  static GroupPendingMessage? tryDecode(Object? json) {
    if (json is! Map) return null;
    try {
      final map = json.cast<String, Object?>();
      final kind = PayloadKind.fromWireName(_string(map, 'k'));
      if (kind != PayloadKind.group && kind != PayloadKind.groupCtl) {
        return null;
      }
      PayloadKind? innerKind;
      final rawInner = map['ik'];
      if (rawInner != null) {
        if (rawInner is! String) return null;
        try {
          innerKind = PayloadKind.fromWireName(rawInner);
        } on FormatException {
          return null;
        }
        // The same nesting rule the envelope enforces: a queued entry must
        // never claim to carry a group or clipboard payload inside itself.
        if (innerKind == PayloadKind.group ||
            innerKind == PayloadKind.groupCtl ||
            innerKind == PayloadKind.clipboard) {
          return null;
        }
      }
      final rawMentions = map['at'];
      final mentions = <Fingerprint>{};
      if (rawMentions != null) {
        if (rawMentions is! List || rawMentions.length > kMaxGroupMembers) {
          return null;
        }
        for (final entry in rawMentions) {
          if (entry is! String) return null;
          mentions.add(Fingerprint(entry));
        }
      }
      final mentionTokens = GroupChatEnvelope._mentionTokensFrom(map['att']);
      if (mentionTokens == null || mentionTokens.length > kMaxGroupMembers) {
        return null;
      }
      final rawNames = map['n'];
      final names = <String>[];
      if (rawNames != null) {
        if (rawNames is! List) return null;
        for (final entry in rawNames) {
          if (entry is! String) return null;
          names.add(entry);
        }
      }
      final groupId = _string(map, 'g');
      final messageId = _string(map, 'm');
      if (!GroupChatEnvelope._isGroupId(groupId) ||
          !GroupChatEnvelope._isMessageId(messageId)) {
        return null;
      }
      final rawTries = map['tries'];
      // A negative or absurd attempt count is a corrupted entry, not a
      // fresh one: `-100` would sit under the retry ceiling forever and a
      // huge value would read as already exhausted.
      if (rawTries != null &&
          (rawTries is! int || rawTries < 0 || rawTries > 1000)) {
        return null;
      }
      final queuedAt = DateTime.parse(_string(map, 'ts'));
      // A timestamp far in the future would never age past the TTL — the
      // entry would be owed forever. A day of skew is generous; anything
      // beyond it is a hand-edited file.
      if (queuedAt.isAfter(DateTime.now().add(const Duration(days: 1)))) {
        return null;
      }
      return GroupPendingMessage(
        groupId: groupId,
        messageId: messageId,
        peer: Fingerprint(_string(map, 'p')),
        kind: kind,
        innerKind: innerKind,
        body: map['b'] as String?,
        mentions: mentions,
        mentionTokens: mentionTokens,
        filePath: map['f'] as String?,
        names: names,
        totalBytes: map['z'] is int && (map['z'] as int) >= 0
            ? map['z'] as int
            : 0,
        appOwned: map['ao'] == true,
        at: queuedAt,
        attempts: rawTries is int ? rawTries : 0,
      );
    } on Object {
      return null;
    }
  }

  static String _string(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value is! String) throw const FormatException('a required string');
    return value;
  }

  @override
  String toString() =>
      'GroupPendingMessage($groupId, $messageId -> ${peer.short()}, '
      '${kind.wireName})';
}
