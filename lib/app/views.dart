import 'dart:io';
import 'dart:math' as math;

import '../core/core.dart';

/// How reachable a peer is right now.
///
/// This is a reading of the live Session table, not of internet connectivity
/// and not of whether the other machine is powered on. A peer that Discovery
/// has just heard but that has no usable Session is [offline] unless it is
/// visibly in the middle of establishing one.
enum PeerPresence { online, connecting, offline }

/// What this Device says about itself, for a header or a settings screen.
final class SelfView {
  const SelfView({
    required this.fingerprint,
    required this.alias,
    required this.platform,
    required this.capability,
    required this.isPaired,
    required this.groupLength,
    required this.openSessions,
  });

  /// This Device's stable identity.
  final Fingerprint fingerprint;

  /// The Alias this Device announces.
  final String alias;

  /// The platform this Device runs on.
  final DevicePlatform platform;

  /// What this Device can do with a clipboard, given [platform].
  final ClipboardCapability capability;

  /// Whether this Device holds a group secret, and can therefore hold a
  /// Session at all.
  ///
  /// False means an unpaired Device: it discovers and is discovered, but every
  /// handshake fails because it has no secret to authenticate one with.
  final bool isPaired;

  /// How many Devices are in the Owner Group, this one included.
  final int groupLength;

  /// How many Sessions are open right now.
  final int openSessions;

  /// The first bytes of the Fingerprint, for a compact label.
  String get shortFingerprint => fingerprint.short();

  /// What to call this Device on screen.
  ///
  /// The Alias when it has one, the Fingerprint otherwise — the same rule
  /// [PeerView.displayName] follows for a peer, so that an unnamed Device
  /// labels itself the way it labels everyone else. An Alias is a non-nullable
  /// empty-able string here rather than a nullable one: the profile's own name
  /// is always set, and `DeviceDescriptor.sanitiseAlias` is what decides
  /// whether it is a real name.
  String get displayName {
    final name = alias;
    return name.isEmpty ? shortFingerprint : name;
  }
}

/// One Device in the list a UI shows.
///
/// Assembled from four sources with different amounts of knowledge — the Owner
/// Group (a Fingerprint and nothing else), the Known Devices record, whatever
/// Discovery last heard, and a live Session — so most fields are nullable: a
/// Device that is in the group but has never been met has a name of null, and
/// that is a fact about what this Device knows, not a gap in the UI.
final class PeerView {
  const PeerView({
    required this.fingerprint,
    required this.alias,
    required this.platform,
    required this.address,
    required this.sessionPort,
    this.pairingPort,
    required this.isConnected,
    this.isConnecting = false,
    required this.isInGroup,
    required this.isFavorite,
    required this.lastSeen,
    this.remark,
  });

  /// The Device's stable identity.
  final Fingerprint fingerprint;

  /// The Alias the peer last announced. Self-reported, and shown as such.
  final String? alias;

  /// The platform the peer last announced.
  final DevicePlatform? platform;

  /// The address the peer was last seen at, if it was ever seen.
  final String? address;

  /// The port the peer accepts Sessions on, if it announced one.
  ///
  /// Null means the peer is not accepting Sessions at all — which is what an
  /// unpaired Device announces — so there is nothing to dial.
  final int? sessionPort;

  /// The port the peer answers automatic Pairing attempts on, if announced.
  ///
  /// Null is normal before the peer's listener starts; Discovery announces the
  /// actual port when it is ready.
  final int? pairingPort;

  /// Whether a Session with this peer is open right now.
  final bool isConnected;

  /// Whether this Device is establishing trust or opening a Session now.
  final bool isConnecting;

  /// Whether this peer is in the Owner Group.
  final bool isInGroup;

  /// Whether Transfers to this peer skip the per-Transfer confirmation.
  final bool isFavorite;

  /// When this Device last heard from the peer, or last had a Session with it.
  final DateTime? lastSeen;

  /// The name the user gave this peer on this Device, or null.
  ///
  /// A Remark is local user data, not something the peer announced: it comes
  /// from this Device's own profile, wins over every other name on screen,
  /// and is never sent anywhere. See `DeviceProfile.setRemark`.
  final String? remark;

  /// Whether there is both an address and a port to dial.
  bool get isDiallable => address != null && sessionPort != null;

  /// How this peer reads at a glance.
  ///
  /// A live Session is the strongest fact, so it wins over a dial that happens
  /// to still be in progress. Everything else that is not connecting has no
  /// usable Session right now.
  PeerPresence get presence {
    if (isConnected) return PeerPresence.online;
    if (isConnecting) return PeerPresence.connecting;
    return PeerPresence.offline;
  }

  /// Whether the user named this peer on this Device.
  bool get hasRemark => remark != null && remark!.isNotEmpty;

  /// What to show for this peer, in order of how much it tells a person.
  ///
  /// A Remark first: it is the name the *user of this Device* chose, which is
  /// the only name in the list that answers "which of my contacts is this"
  /// rather than "what does the wire call it". Then an Alias, because it is
  /// what the peer chose to be called and it is
  /// the only name anyone recognises. A Device that announces no name still
  /// announces *something* — the sanitiser substitutes
  /// [DeviceDescriptor.fallbackAlias] before the descriptor ever reaches the
  /// wire — so the placeholder arrives here as an ordinary alias, and it is
  /// rejected: a name every nameless Device shares would put the same two
  /// words on every row in every list.
  ///
  /// Failing a name, **the address**. On a local network that is the one thing
  /// about a peer a person can act on — it is what they would type into a
  /// router, a `ping`, or a firewall rule — and it is what tells two nameless
  /// Devices apart at a glance, which the Fingerprint also does but in eight
  /// characters of hex nobody chose. This is the order
  /// `2026-10-08-a-nameless-peer-shows-its-address.md` argued for, restored by
  /// request after a day of the Fingerprint being preferred: "which machine is
  /// this" turned out to be the question the lists are actually asked.
  ///
  /// The Fingerprint stays as the last resort rather than being dropped,
  /// because the address is the one fallback that can be *absent*: a peer that
  /// is in the Owner Group but has never been heard from has no address at all,
  /// and a row still has to be called something.
  String get displayName {
    if (hasRemark) return remark!;
    final named = alias;
    if (named != null &&
        named.isNotEmpty &&
        named != DeviceDescriptor.fallbackAlias) {
      return named;
    }
    final placed = address;
    if (placed != null && placed.isNotEmpty) return placed;
    return fingerprint.short();
  }

  /// The first bytes of the Fingerprint, for a compact label.
  String get shortFingerprint => fingerprint.short();

  /// What to draw in this peer's avatar, when the name is not what should be
  /// drawn there.
  ///
  /// Null for a Device that announced a name — or that the user named: the
  /// first letter of a name is what an avatar is for, and every other avatar
  /// in the application is drawn that way. A Device named by its address would otherwise get the first
  /// character of the address, which is a `1` on every peer in the list —
  /// the one thing an avatar must never be is the same for everybody. What
  /// identifies the machine there is the last number, so `192.168.1.115` puts
  /// `115` in the circle.
  String? get avatarLabel =>
      hasRemark || hasRealAlias ? null : lastOctetOf(address ?? '');

  /// Whether the peer announced a name of its own choosing.
  ///
  /// [displayName] folds the placeholder away, but a screen that wants to say
  /// "no name was announced" in so many words asks this instead.
  bool get hasRealAlias =>
      alias != null &&
      alias!.isNotEmpty &&
      alias != DeviceDescriptor.fallbackAlias;
}

/// One Transfer, as a UI renders it.
final class TransferView {
  const TransferView({
    required this.id,
    required this.direction,
    required this.kind,
    required this.peer,
    required this.at,
    required this.state,
    required this.transferredBytes,
    required this.totalBytes,
    required this.names,
    required this.text,
    required this.offer,
    this.localPath,
    this.appOwned = false,
    this.settledAt,
    this.send,
    this.unsent = false,
    this.group,
    this.mentions = const [],
    this.mentionsMe = false,
    this.groupQueued = false,
    this.groupOwed = 0,
  });

  /// The Transfer's id, unique within the Session it belongs to.
  final String id;

  /// Whether this Device is sending or receiving.
  final TransferDirection direction;

  /// Whether the Transfer carries text, files, or clipboard content.
  final PayloadKind kind;

  /// The Device on the other end.
  ///
  /// For a message inside a group this is the *author* — the member that
  /// said it, or this Device for its own copy — because a group message is
  /// one message however many Sessions carried it, and the question a bubble
  /// asks of [peer] is "who said this", not "which wire did it arrive on".
  /// [group] is what says which conversation it belongs to.
  final Fingerprint peer;

  /// The group this message belongs to, or null for a direct conversation.
  final String? group;

  /// The members a group message @-mentions.
  final List<Fingerprint> mentions;

  /// Whether this Device is one of the mentioned members.
  ///
  /// What turns a mention into the badge a mentioned member sees — the same
  /// fact on every member's screen, because it is a property of the message
  /// rather than of who is looking.
  final bool mentionsMe;

  /// Whether this is a group message still owed to members that were
  /// unreachable when it was sent.
  ///
  /// The group counterpart of [unsent]: nothing is in flight and nothing was
  /// refused — the message is queued and will go out when the member's
  /// Session comes up. It is drawn with the same "not delivered yet" weight
  /// an unsent draft carries, but it is not a draft: there is no resend for
  /// the user to press, because the queue retries on its own.
  final bool groupQueued;

  /// How many member copies of this group message are still owed.
  ///
  /// A group message is one message however many members it goes to, and
  /// the outbox keeps a copy per unreachable member. Once the first copy
  /// lands the message itself is real — but "sent" is only half the truth
  /// while copies are still owed, so this counts them: zero means every
  /// member has it or refused it, a positive number is what a "still
  /// reaching N members" marker is drawn from. Always zero for a direct
  /// conversation, which has exactly one recipient.
  final int groupOwed;

  /// When this Transfer entered the conversation.
  ///
  /// The app layer's clock, not the protocol's: the engine's own `Transfer`
  /// has no timestamp, and one that read the wall clock at render time would
  /// put a *different* time on the same message every time the list rebuilt.
  /// Newest-first ordering already comes from the list, so this is only ever
  /// read to *print*, and printing is the one job that needs a stored value.
  final DateTime at;

  /// When this Transfer ended, or null while it is still going.
  ///
  /// The far end of the interval [at] opens, read from the same clock and
  /// stored for the same reason: a duration worked out at render time would
  /// keep ticking after the thing it measures has stopped. Null until the
  /// Transfer settles, which is also what tells a screen there is a finished
  /// interval to print rather than a live one to count.
  final DateTime? settledAt;

  /// Where the Transfer has got to.
  final TransferState state;

  /// Bytes moved so far.
  final int transferredBytes;

  /// Bytes in total, over every accepted item.
  final int totalBytes;

  /// The names of the items, in the order the sender listed them.
  final List<String> names;

  /// The body of a text Payload, as it was offered.
  ///
  /// Carried separately from [names] because a text item is named after its
  /// kind on the wire — the body is in the Offer, not in an item name — so a
  /// screen that wants to show what somebody said has to read it here.
  final String? text;

  /// The live offer while one is waiting to be answered, else null.
  ///
  /// Handed out so a UI can call `accept` or `reject` on it; the controller
  /// will not answer a *file* offer on the user's behalf. Text is never handed
  /// out here, and neither is an image the controller has a folder to put in:
  /// it answers both itself, on arrival, so there is never a decision for a UI
  /// to draw.
  final IncomingTransfer? offer;

  /// Where this Transfer's bytes live on this machine, when they do.
  ///
  /// Two features read it, and each has its own rule about when it is
  /// trustworthy. A conversation draws an image from it, so a *received* image
  /// is given a path only once its bytes are all present: rendering a
  /// thumbnail means reading a file, and a path still being written to would
  /// draw half a picture or fail outright. A "show me where this went" action
  /// resolves it to a folder, so a received file names the first item that
  /// landed and a file this Device sent names the file the user chose.
  ///
  /// Null for a text or clipboard Transfer, which has no file at all; for a
  /// file offer not yet answered; for a received Transfer whose bytes are still
  /// on the wire; and for a multi-item send, whose sources stream from
  /// somewhere that is not required to name a path.
  final String? localPath;

  /// Whether this message's file is a temporary file this app created.
  ///
  /// Live transfers are told by the controller at the moment they are
  /// tracked; a message read back from disk carries the flag its record was
  /// written with. A UI that needs to dispose of a staged paste uses this.
  final bool appOwned;

  /// The live send this Device is making, while it can still be abandoned.
  ///
  /// Handed out for the same reason [offer] is: a UI needs a handle on the
  /// object itself to act on it, and the sender's own Transfer is the one thing
  /// whose "stop" the user can press — an offer nobody answers, a payload
  /// crawling over a dead link, a file picked by mistake a breath too late.
  /// The peer is told, so its side settles too rather than filling forever.
  ///
  /// Null for a received Transfer — the receiver's counterpart is [reject] on
  /// an offer it has not answered, and a transfer already under way is the
  /// sender's to stop — and for anything settled, which includes everything
  /// this Device sends that already ended. A `cancel()` on a settled send
  /// would be a no-op anyway; handing out null is what keeps a settled
  /// message from drawing a button for it.
  final OutgoingTransfer? send;

  /// Whether this message was never sent: the peer had no Session when the
  /// user tried, so it is a draft owed to them rather than a Transfer that
  /// ran.
  ///
  /// Always outgoing, always settled as far as [state] is concerned (there
  /// is nothing in flight to report), and the one flag that tells a
  /// conversation to draw the resend marker instead of treating the message
  /// as delivered or failed on the wire. See `LocalTransferController`'s
  /// unsent list.
  final bool unsent;

  /// What names this message for as long as this Device keeps it.
  ///
  /// [id] alone is unique only within the Session that carried the Transfer,
  /// and a conversation outlives every Session that wrote to it — so a message
  /// that has to be found again after a restart is named by the pair. A group
  /// message is named by the triple its sender minted: see [groupMessageHandle].
  String get handle {
    final groupId = group;
    return groupId == null
        ? messageHandle(peer, id)
        : groupMessageHandle(groupId, peer, id);
  }

  /// Whether this Device has to answer before anything moves.
  bool get needsDecision =>
      offer != null && state == TransferState.awaitingDecision;

  /// Whether this message's content can be sent again to another Device.
  ///
  /// A forward is a new send of what the message already carries, so the
  /// question is whether that content is still *here* to send: the words of a
  /// text or a face are inside the TransferView itself, while a file or a
  /// picture is forwarded from the copy on this machine — which only a
  /// single-item send leaves behind as [localPath]. A multi-item send names
  /// no one path, so half a folder is not the folder and the message is not
  /// forwardable as a whole.
  ///
  /// Anything still in flight is excluded for the same reason a file's path
  /// is only trusted once it is whole: forwarding bytes that are still
  /// moving would send a partial file under the full file's name. An unsent
  /// draft is excluded too — it is owed to the peer it was written for, and
  /// "forwarding" it would deliver it twice.
  bool get canForward {
    if (unsent || !state.isSettled) return false;
    return switch (kind) {
      PayloadKind.text || PayloadKind.emoji => text != null && text!.isNotEmpty,
      PayloadKind.file ||
      PayloadKind.image => localPath != null && names.length == 1,
      // Group envelopes and management operations are not content a forward
      // could carry: the envelope names a group this Device may not share
      // with the target, and an operation is a fact about one group's state,
      // not a message to pass on.
      PayloadKind.clipboard ||
      PayloadKind.group ||
      PayloadKind.groupCtl => false,
    };
  }

  /// How far along the Transfer is, as a fraction in `0..1`.
  double get fraction {
    if (totalBytes <= 0) return 0;
    final value = transferredBytes / totalBytes;
    if (value <= 0) return 0;
    if (value >= 1) return 1;
    return value;
  }
}

/// A byte count as a person reads it, in binary units.
///
/// Binary because that is what everything below counts in — a chunk is 512
/// KiB, not 512 kB — and a label that quietly rescaled to decimal would
/// disagree with the protocol about a number the user can see twice.
///
/// One decimal below ten units and none above it, because a progress line is
/// read at a glance: "1.5 MiB" is worth the precision, "200 KiB" is not worth
/// the characters.
String formatBytes(int bytes) {
  assert(bytes >= 0, 'a byte count is never negative');
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  const units = ['KiB', 'MiB', 'GiB', 'TiB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  final rendered = value < 10
      ? value.toStringAsFixed(1)
      : value.toStringAsFixed(0);
  return '$rendered ${units[unit]}';
}

/// The last path segment of [path], under either separator convention.
///
/// What a file is *called*, which is what a list or a bubble shows: the folder
/// it happens to sit in is a fact about where, and both surfaces that name a
/// file already say where it is some other way.
String fileNameOf(String path) {
  final cut = path.lastIndexOf(RegExp(r'[/\\]'));
  return cut < 0 ? path : path.substring(cut + 1);
}

/// The last number of a dotted address, or null when the address has no dots.
///
/// What an unnamed Device is drawn as inside its avatar. `192.168.1.115` reads
/// as `115`, which is short enough for a circle and is the part of an address
/// two machines on one network differ in — the first two octets are the same
/// for everybody on the network, so a label built from them would be identical
/// on every row.
///
/// Null for anything else — a bare IPv6 address, an address with a trailing
/// dot, an empty string — and the caller falls back to the name's first
/// character, because a whole address does not fit in an avatar and half of one
/// identifies nobody.
String? lastOctetOf(String address) {
  final cut = address.lastIndexOf('.');
  if (cut < 0) return null;
  final tail = address.substring(cut + 1);
  return tail.isEmpty ? null : tail;
}

/// Where a received file is allowed to land.
///
/// Peer-supplied names are untrusted input: a name is allowed to *name* a file
/// inside the directory the user picked, and is never allowed to escape it. The
/// two functions here are the whole of that rule, kept together so it can be
/// read and tested as one thing.
///
/// There is no path library in this project's dependencies, and a peer-supplied
/// name needs far less than one: no separator survives, so no name can address
/// anything outside the directory it lands in.
String sanitiseIncomingName(String raw) {
  final buffer = StringBuffer();
  for (final rune in raw.runes) {
    // Path separators from either convention, plus the characters Windows
    // refuses in a filename, plus control characters. Replacing rather than
    // dropping keeps two distinct names distinct.
    if (rune == 0x2f || rune == 0x5c) {
      buffer.write('_');
      continue;
    }
    if (rune < 0x20 || rune == 0x7f) continue;
    if (const {0x3c, 0x3e, 0x3a, 0x22, 0x7c, 0x3f, 0x2a}.contains(rune)) {
      buffer.write('_');
      continue;
    }
    buffer.writeCharCode(rune);
  }
  // Windows silently drops trailing dots and spaces, which makes two different
  // names collide on one path; a name that is only dots would address a
  // directory, not a file.
  var name = buffer.toString().replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty || name == '.' || name == '..') {
    name = 'received';
  }
  return name;
}

/// A path inside [directory] that no other file is using.
///
/// [name] is peer-supplied and is sanitised first; a clash is resolved by
/// numbering rather than by overwriting, because the existing file may be the
/// user's.
///
/// This decides the name a received file *finally* has, so it is asked at the
/// moment the bytes are published rather than when the Transfer is answered:
/// a name that was free when the Offer was accepted may have been taken by the
/// time the bytes arrive, and numbering is still better than overwriting.
File incomingPathFor(Directory directory, String name) {
  final safe = sanitiseIncomingName(name);
  var candidate = File('${directory.path}${Platform.pathSeparator}$safe');
  if (!candidate.existsSync()) return candidate;
  final dot = safe.lastIndexOf('.');
  final stem = dot > 0 ? safe.substring(0, dot) : safe;
  final suffix = dot > 0 ? safe.substring(dot) : '';
  for (var index = 2; index < 10000; index++) {
    candidate = File(
      '${directory.path}${Platform.pathSeparator}$stem ($index)$suffix',
    );
    if (!candidate.existsSync()) return candidate;
  }
  throw AppStateException(AppRefusal.noFreeFileName, safe);
}

/// Where a received item finally lands: the directory it sits in and its bare
/// name inside it.
///
/// A peer's item name is untrusted input, and a folder send makes it a path:
/// the sender encodes a file's place in the tree as `/`-separated segments
/// (`photos/2024/beach.jpg`), and this is where those segments become a place
/// on this Device's disk. The rules are the same ones [sanitiseIncomingName]
/// already keeps — every segment is sanitised on its own, so no segment can
/// carry a separator, a control character or a trailing dot — which means no
/// combination of segments can address anything outside [root]. A `..`
/// segment sanitises to `received`, exactly as a bare `..` name does: it stays
/// inside the tree under a name that says nothing.
///
/// A name with no `/` is an ordinary file name and lands directly in [root],
/// the same answer [incomingPathFor] has always given. Empty and `.` segments
/// are dropped rather than sanitised, because they carry no name at all —
/// `a//b` and `a/./b` are the same path, and honouring the difference would
/// only let a peer mint directories that differ by nothing.
({Directory directory, String name}) incomingLandingFor(
  Directory root,
  String raw,
) {
  if (!raw.contains('/')) {
    return (directory: root, name: sanitiseIncomingName(raw));
  }
  final segments = <String>[];
  for (final part in raw.split('/')) {
    if (part.isEmpty || part == '.') continue;
    segments.add(sanitiseIncomingName(part));
  }
  if (segments.isEmpty) {
    return (directory: root, name: 'received');
  }
  var directory = root;
  for (final segment in segments.sublist(0, segments.length - 1)) {
    directory = Directory('${directory.path}${Platform.pathSeparator}$segment');
  }
  return (directory: directory, name: segments.last);
}

/// A path inside [directory] for bytes that are still on their way.
///
/// A Transfer writes here, not to its final name, and is renamed once every byte
/// has been verified. Two things follow, and both are the point.
///
/// A Transfer that dies leaves a name that says what it is — `.part` — rather
/// than an empty file wearing the peer's name, which is a thing users read as
/// "the file arrived and is broken".
///
/// And it never takes a name the next attempt would then have to number around.
/// Writing straight to the final name made a failed transfer look like an
/// existing file, so the retry of a file that never arrived came out as
/// "report (2).pdf" beside a zero-byte "report.pdf" nobody could open.
///
/// The token keeps two attempts at the same name apart, so a live transfer is
/// not disturbed by a second one for a file of the same name, and the staged
/// file cannot itself collide with a name the user already owns.
File stagingPathFor(Directory directory, String name) {
  final safe = sanitiseIncomingName(name);
  final token = _stagingToken();
  return File('${directory.path}${Platform.pathSeparator}$safe.$token.part');
}

/// Four random 16-bit words as hex.
///
/// Random rather than derived from the Transfer's id because the id comes from
/// the peer: a name built from it would be peer-influenced, and this name is
/// ours alone. Sixteen hex digits also make a collision between two concurrent
/// attempts at one name something that does not happen by accident.
String _stagingToken() {
  final random = math.Random.secure();
  final buffer = StringBuffer();
  for (var word = 0; word < 4; word++) {
    buffer.write(random.nextInt(0x10000).toRadixString(16).padLeft(4, '0'));
  }
  return buffer.toString();
}

/// The kinds of thing the app layer refuses.
///
/// A refusal is a closed set — "you asked to send with no Session open" — so it
/// is *named* here rather than written out as a sentence. That is what lets the
/// reason reach a screen in the user's language: `lib/app` may not import
/// Flutter (see `app.dart`), so it cannot translate anything itself, and a name
/// is the only kind of answer the UI can act on.
enum AppRefusal {
  /// A Session was asked for with a peer already wired up.
  sessionAlreadyOpen,

  /// A peer was dialled that Discovery has never placed.
  peerAddressUnknown,

  /// An address was dialled with nothing in the address field.
  noAddressGiven,

  /// A port outside `1..65535`.
  portNotAPort,

  /// An offer that has already been accepted or refused.
  offerAlreadyAnswered,

  /// A send was attempted with nothing connected.
  noPeerConnected,

  /// A send named a peer with no Session to it.
  noSessionOpen,

  /// A send named no peer while several were connected.
  severalPeersConnected,

  /// Something that needs the Session layer was asked for before group trust.
  notPaired,

  /// Every candidate name in the destination folder is taken.
  noFreeFileName,

  /// An address was given that is not an IP address.
  invalidAddress,

  /// No Device answered the unicast probe at the address given.
  deviceNotReachable,

  /// A folder send was attempted on a folder with no files in it.
  emptyFolder,

  /// A folder send named more files than one Offer may carry.
  tooManyFiles,

  /// A group was asked for that this Device no longer holds, or that has
  /// been dissolved.
  groupUnavailable,

  /// A folder send totals more bytes than one Offer may carry.
  filesTooLarge,

  /// A folder send holds a file over the per-item size limit.
  fileTooLarge,

  /// A forwarded file's path no longer names anything on this machine.
  localFileMissing,
}

/// Raised when the app layer is asked for something its current state does not
/// allow — sending with no Session, dialling a peer whose address is unknown.
///
/// Distinct from the core layers' exceptions on purpose: those say what the
/// protocol did, this says what the *caller* asked for and did not get.
///
/// [detail] carries the data the refusal is about and never prose: a
/// Fingerprint, a port number, a file name. Making the sentence belongs to the
/// UI, which is the only layer that knows what language the user reads.
final class AppStateException implements Exception {
  const AppStateException(this.refusal, [this.detail]);

  /// What was refused.
  final AppRefusal refusal;

  /// What it was refused about, when the refusal names something.
  final String? detail;

  @override
  String toString() => detail == null
      ? 'AppStateException: $refusal'
      : 'AppStateException: $refusal ($detail)';
}

/// One chat group, as a UI renders it.
///
/// The conversation-list counterpart of [PeerView]: assembled from the
/// stored [GroupRecord] plus what is true right now — which members have a
/// Session — so the list can say "3 of 5 online" without asking the record
/// anything it does not know.
final class GroupView {
  const GroupView({
    required this.id,
    required this.name,
    required this.members,
    required this.onlineCount,
    required this.creator,
    required this.isCreator,
    required this.dissolved,
  });

  /// The group's stable id.
  final String id;

  /// What the group is called.
  final String name;

  /// Every member's Fingerprint, this Device included when it is one.
  final Set<Fingerprint> members;

  /// How many members have a Session open right now, this Device included.
  final int onlineCount;

  /// The member that created the group — the one a member list marks as
  /// its owner, whatever this Device's own seat in it is.
  final Fingerprint creator;

  /// Whether this Device created the group — and so alone may rename it,
  /// change its membership or dissolve it.
  final bool isCreator;

  /// Whether the group was dissolved. Its conversation stays as read-only
  /// history; it simply stops taking messages.
  final bool dissolved;

  /// How many members the group has, online or not.
  int get memberCount => members.length;

  /// Whether [fingerprint] is in the group.
  bool has(Fingerprint fingerprint) => members.contains(fingerprint);
}

/// The conversation key [view] belongs to.
///
/// A peer's fingerprint hex for a direct conversation, a `g:`-prefixed id
/// for a group — the same key [ConversationReading] marks opened and the
/// conversation list selects by, so unread counts and selection can never
/// disagree about which conversation a message is in.
String conversationKeyOf(TransferView view) {
  final group = view.group;
  return group == null ? view.peer.hex : groupConversationKey(group);
}
