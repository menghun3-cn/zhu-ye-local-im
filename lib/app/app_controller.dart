import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/core.dart';
import 'folder_listing.dart';
import 'views.dart';

export 'views.dart';

/// The one object a user interface talks to.
///
/// Everything below this lives in `lib/core` and knows nothing about a screen;
/// everything above it is a widget tree that draws what this reports and calls
/// what this exposes. That split is the reason this file imports no Flutter:
/// the whole application — discovery, pairing, Sessions, Transfers, clipboard
/// mirroring — can therefore be driven from a plain `dart test`, over real
/// sockets, with no widget tree and no rendering engine involved.
///
/// ## What it owns
///
/// * a [DiscoveryService] over an injected [BeaconTransport];
/// * a [PairingService] over an injected [ProfileStore], answering every
///   discovered Device's automatic Pairing attempt;
/// * a [LinkManager] — but only once this Device holds a group secret, because
///   a Device with no secret has nothing to authenticate a peer with, so it
///   serves no Sessions and announces no port;
/// * one [TransferEngine] per live Session;
/// * a [ClipboardMirror] over an injected [SystemClipboard].
///
/// ## What it does not do
///
/// It never answers an incoming *file* Transfer on the user's behalf. An offer
/// arrives on [incoming] and appears in [transfers] with [TransferView.offer]
/// set; only [acceptInto] or [reject] settles it.
///
/// Text and images are the exceptions, and deliberately so. Both are answered
/// the moment they arrive, without a prompt, because neither raises a question
/// the user could answer differently. A text item carries its body inside the
/// offer, takes no sink, and lands nowhere on disk — accepting one asks about
/// nothing. An image does stream bytes and does land on disk, but the folder is
/// not a decision the arrival introduces: it is a setting this Device already
/// has, and the dialog an image used to raise was pre-filled with the answer it
/// was going to be given anyway. Files stay prompted because they are the case
/// that question exists for — a file is something the user goes looking for
/// later, and where it was filed is worth being asked about.
///
/// It treats discovery as the connection gesture. Once another copy of the
/// application is visible on the local link, the two Devices prove their Owner
/// identities, establish a group secret and open a Session automatically.
/// Sending still requires choosing a recipient, file acceptance stays a
/// per-Transfer decision, and sharing the clipboard remains a separate
/// per-Device opt-in.
final class LocalTransferController {
  /// Builds a controller over the seams a platform provides.
  ///
  /// [beaconTransport], [clipboard] and [store] are held rather than created:
  /// the app passes the real ones, and a test passes in-memory ones, with no
  /// branch between the two. [sessionListenPort] and [pairingPort] accept 0,
  /// which binds any free port — what a test wants, and what a second copy of
  /// the app on one host would need. A non-zero [sessionListenPort] or
  /// [pairingPort] is a preference rather than a requirement: when the operating
  /// system refuses it, that listener binds any free port instead.
  ///
  /// [defaultIncomingDirectory] is where an offer the controller answers on its
  /// own lands when the profile names no folder of its own to prefer. It is
  /// injected rather than looked up because where that is depends on the
  /// platform — the user's Downloads folder on Windows, the app's private
  /// directory on Android — and `lib/app` may not ask a platform anything.
  /// Null therefore means "nowhere", which is exactly what the one desktop
  /// platform this build has not implemented resolves to; see [_landingFor].
  ///
  /// [messageStore] is where the conversation is remembered between runs, and
  /// null is a real answer there too: a Device with nowhere durable to write
  /// keeps its conversation for as long as the process, exactly as it keeps its
  /// identity. It is a store of its own rather than the profile's because the
  /// two have nothing to do with each other — losing a conversation must not
  /// cost a Device its identity, and the profile is rewritten rarely while a
  /// conversation changes every time somebody types.
  LocalTransferController({
    required ProfileStore store,
    required BeaconTransport beaconTransport,
    required SystemClipboard clipboard,
    DevicePlatform platform = DevicePlatform.windows,
    String? alias,
    int sessionListenPort = defaultSessionPort,
    int pairingPort = defaultPairingPort,
    ClipboardMode clipboardMode = ClipboardMode.off,
    String? defaultIncomingDirectory,
    MessageStore? messageStore,
    HostShell? hostShell,
    DateTime Function()? clock,
    this.keepAliveInterval = defaultKeepAliveInterval,
    this.keepAliveTimeout = defaultKeepAliveTimeout,
    this.wrapSocket,
    this.dialSocket,
    this.pairingDialTransport,
    this.addressProbe,
    TailscaleDirectory? tailscaleDirectory,
    String? bubbleSkinDirectory,
  }) : // A named parameter cannot be a private field, so each of these is
       // assigned here. The lint that asks for an initializing formal cannot be
       // satisfied when the field is private and the parameter is named.
       // ignore: prefer_initializing_formals
       _store = store,
       _beacon = beaconTransport,
       _systemClipboard = clipboard,
       // ignore: prefer_initializing_formals
       _platform = platform,
       // ignore: prefer_initializing_formals
       _alias = alias,
       // ignore: prefer_initializing_formals
       _sessionListenPort = sessionListenPort,
       // ignore: prefer_initializing_formals
       _pairingPort = pairingPort,
       // ignore: prefer_initializing_formals
       _clipboardMode = clipboardMode,
       // ignore: prefer_initializing_formals
       _defaultIncomingDirectory = defaultIncomingDirectory,
       // ignore: prefer_initializing_formals
       _messages = messageStore,
       // ignore: prefer_initializing_formals
       _hostShell = hostShell,
       // ignore: prefer_initializing_formals
       _tailscale = tailscaleDirectory ?? TailscaleDirectory(),
       // ignore: prefer_initializing_formals
       _bubbleSkinDirectory = bubbleSkinDirectory,
       _clock = clock ?? DateTime.now;

  final ProfileStore _store;
  final BeaconTransport _beacon;
  final SystemClipboard _systemClipboard;
  final DevicePlatform _platform;
  final String? _alias;
  final int _sessionListenPort;
  final int _pairingPort;
  final ClipboardMode _clipboardMode;

  /// Where a Transfer the controller answers by itself lands when the profile
  /// has not been told where to put things.
  final String? _defaultIncomingDirectory;

  /// Where the conversation is kept between runs, or null for nowhere.
  ///
  /// Held as an optional rather than a mandatory store with an in-memory
  /// fallback, because "this Device has nowhere to write" and "this Device is
  /// a test" are the same case and both are served by remembering nothing:
  /// with no store there is no history to load, nothing is archived, and the
  /// live list is the whole of the conversation — which is what every test
  /// that predates the history was written against.
  final MessageStore? _messages;

  /// The window and startup facts this host will change, or null on a platform
  /// that has none.
  ///
  /// Optional for the same reason [MessageStore] is: "this Device has no window
  /// to control" and "this Device is a test" are the same case, and both are
  /// served by doing nothing. A platform that has one answers every call, so
  /// there is no branch on the platform anywhere below here.
  final HostShell? _hostShell;

  final DateTime Function() _clock;

  /// How often a liveness probe goes out on an open Session.
  ///
  /// Zero turns the probing off, which is what a peer on a build without the
  /// probe gets — it is never sent one, and its disappearance is noticed the
  /// way it was before, when the socket finally errors out. The default is a
  /// real interval, because a Session whose peer has vanished silently is a
  /// Session that looks connected and is not.
  final Duration keepAliveInterval;

  /// How long a peer may go without answering before the Session is lost.
  ///
  /// Only a test shortens this: the shipped value is several times the
  /// probing interval, because a peer that is merely slow is not a peer that
  /// is gone.
  final Duration keepAliveTimeout;

  /// Wraps the socket an accepted Session runs on.
  ///
  /// The seam exists for the black-hole case: a connection that stays open
  /// and silently swallows everything written to it is what a lost route
  /// looks like, and it cannot be produced by closing a socket — a closed
  /// socket reports itself. Only a test replaces it.
  final ByteTransport Function(Socket socket)? wrapSocket;

  /// Dials a peer, for the seam the same reason [wrapSocket] exists.
  ///
  /// Only a test replaces it, and only to make a dial fail the way a dial
  /// fails while the network is down.
  final Future<Socket> Function(String host, int port)? dialSocket;

  /// Dials a Pairing port, for the seam the same reason [dialSocket] exists.
  ///
  /// Only a test replaces it, and only to make an automatic Pairing dial fail
  /// the way a peer whose inbound ports are unreachable fails.
  final Future<ByteTransport> Function(String host, int port)?
  pairingDialTransport;

  /// Resolves the Device answering at an address a user typed.
  ///
  /// Only a test replaces it: production asks [DiscoveryService.probeHost],
  /// which needs a live beacon transport a test link cannot always model —
  /// especially one where two Devices are deliberately not on the same
  /// broadcast domain.
  final Future<DiscoveredPeer?> Function(String host)? addressProbe;

  /// Where tailnet peer addresses come from, for unicast discovery probes.
  ///
  /// Only a test replaces it: production reads tailscaled's local API, which
  /// a test link cannot and should not model.
  final TailscaleDirectory _tailscale;

  /// Where copies of user-picked bubble-skin pictures are kept, or null when
  /// this Device has nowhere durable to write.
  ///
  /// Injected rather than looked up for the same reason
  /// [_defaultIncomingDirectory] is: where that is depends on the platform,
  /// and `lib/app` may not ask a platform anything. Null means image skins
  /// cannot be adopted — the picker seam still offers them, and the import
  /// below answers null so the surface can say why nothing was saved.
  final String? _bubbleSkinDirectory;

  final StreamController<void> _changes = StreamController<void>.broadcast();

  /// Offers waiting for the user to answer them — a file, never a text or an
  /// image.
  ///
  /// A broadcast controller does **not** hold on to an event that has not been
  /// delivered yet: the event is kept alive by whatever [add] captured, and
  /// falls out of reach the moment that is the only reference left. So a caller
  /// that adds an offer and then drops its own last reference to it has created
  /// a race with its own listeners. [_pruneTransfers] obeys that rule rather
  /// than relying on this stream to be patient.
  final StreamController<IncomingTransfer> _incoming =
      StreamController<IncomingTransfer>.broadcast();
  final Map<String, _WiredSession> _wired = {};
  final List<_Tracked> _transfers = [];
  final List<MessageRecord> _history = [];

  /// Messages the user tried to send while the peer had no Session.
  ///
  /// A third list beside the live Transfers and the remembered history,
  /// because a draft is neither: it never reached the wire, so there is no
  /// Transfer to track, and it has not happened yet, so it is not history.
  /// What it shares with history is persistence — the conversation file
  /// keeps it under its own key, so a draft survives a restart the way a
  /// sent message does.
  final List<UnsentMessage> _unsent = [];

  /// Chat groups this Device knows about, by group id.
  ///
  /// A group is a named subset of the Owner Group roster — see
  /// [GroupRecord]. Membership here is what a group *is*; the messages in it
  /// are ordinary [MessageRecord]s distinguished by their `group` field, and
  /// what could not be delivered yet waits in [_groupOutbox].
  final Map<String, GroupRecord> _groups = {};

  /// Group messages owed to members that had no capable Session when they
  /// were sent, oldest first.
  ///
  /// The group counterpart of [_unsent], and automatic where the draft is
  /// manual: a member that comes back gets its owed messages without the
  /// user asking, which is the whole point of a group — a message to "the
  /// group" is owed to every member, not to the one that happened to be
  /// reachable.
  final List<GroupPendingMessage> _groupOutbox = [];

  /// The peers a group-outbox flush is currently running for.
  ///
  /// A flush sends every entry owed to one peer in order, and a slow file
  /// can hold it open longer than the reconnect sweep's tick — without the
  /// guard, the next tick would start a second flush over the same entries
  /// and deliver them twice.
  final Set<String> _flushingGroupPeers = {};

  /// Mints draft ids. Random rather than sequential for the same reason a
  /// Transfer id is: two Devices queueing at the same moment must not pick
  /// the same name for different messages.
  final math.Random _unsentIds = math.Random.secure();

  /// The sends owed to each peer, taken one at a time in the order they
  /// were asked for.
  ///
  /// A draft's automatic flush and a manual resend can both be waiting on
  /// the same conversation — a Session can blink up while the user taps
  /// 重发 — and without the turn queue the same draft could be carried
  /// twice, or a later draft could pass an earlier one still in flight.
  final Map<String, Future<void>> _sendTurns = {};

  /// What the user has read of the conversation, and where they were last.
  ///
  /// A value object rather than fields spread across this class, because the
  /// two facts in it are persisted together and forgotten together: see
  /// [ConversationReading]. Always present — a Device that remembers nothing
  /// still has a reading state, it simply never records anything in it, and
  /// every message in it is unread.
  ConversationReading _reading = ConversationReading();

  final List<StreamSubscription<Object?>> _watch = [];
  final List<String> _notices = [];

  LocalProfile? _local;
  PairingService? _pairing;
  DiscoveryService? _discovery;
  LinkManager? _manager;
  ClipboardMirror? _clipboard;
  StreamSubscription<Object?>? _discoveryWatch;
  StreamSubscription<LinkEvent>? _linkWatch;
  String? _discoveryKey;
  String? _managerKey;
  PairingSecret? _managerSecret;
  List<DiscoveredPeer> _discovered = const [];
  bool _started = false;
  bool _closed = false;

  /// Whether this app is set to start with the system, as the host last
  /// reported it.
  ///
  /// Cached here rather than written to the profile because the operating
  /// system is where the entry lives; this is a reading of it, taken at
  /// startup and again after every change. See [setAutostart].
  bool _autostart = false;

  /// Fires whenever anything a UI renders has changed.
  ///
  /// Coarse on purpose — a single "something moved" tick, not one stream per
  /// field — so a widget rebuilds once per change rather than subscribing to a
  /// dozen streams and racing them.
  Stream<void> get changes => _changes.stream;

  /// Offers that are waiting for this Device to answer them.
  ///
  /// The live [IncomingTransfer] rather than a view, because answering one
  /// means calling it.
  ///
  /// Text and images never reach this stream: both are answered on arrival (see
  /// the class doc), so by the time a listener could act the offer is already
  /// settled. What arrives here is what genuinely needs an answer — a file,
  /// whose landing directory only the user can name.
  Stream<IncomingTransfer> get incoming => _incoming.stream;

  /// Everything that went wrong in a way that was not fatal, newest last.
  ///
  /// Refusals and notices the core layers report through `onNotice` land here,
  /// so a UI can show them without the app layer inventing its own error
  /// vocabulary for things that are not errors.
  List<String> get notices => List.unmodifiable(_notices);

  /// The clipboard entries this Device has staged but not applied.
  List<ClipboardEntry> get stagedEntries => _mirror.stagedEntries;

  /// The clipboard entries this Device has applied, in application order.
  ///
  /// A hard conversation deletion clears a Device's applied entries from this
  /// list, and the Clipboard surface draws from it so the history disappears
  /// with the Device it belonged to.
  List<ClipboardEntry> get appliedEntries => _mirror.appliedEntries;

  /// Clipboard entries that arrive while staging.
  Stream<ClipboardEntry> get staged => _mirror.staged;

  /// Clipboard entries this Device put on the system clipboard.
  Stream<ClipboardEntry> get applied => _mirror.applied;

  /// How the clipboard is being treated.
  ClipboardMode get clipboardMode => _mirror.mode;

  /// Whether a Session can be held at all, i.e. whether this Device paired.
  bool get isPaired => _local?.hasGroupSecret ?? false;

  /// Whether a peer can be dialled, i.e. whether this Device is serving.
  bool get isServing => _manager?.isServing ?? false;

  /// Whether this Device can accept automatic connections right now.
  bool get isAutomaticConnectionsReady => _pairing?.isReceiving ?? false;

  /// The port automatic Pairing attempts are answered on, if one is bound.
  int? get pairingPort => _pairing?.receivingPort;

  /// The port Sessions are accepted on, or null when not serving.
  int? get listenPort => _manager?.listenPort;

  /// The Sessions currently open, most recently established first.
  List<ManagedSession> get sessions => _manager?.sessions ?? const [];

  /// What this Device says about itself.
  SelfView get self {
    final local = _requireLocal();
    return SelfView(
      fingerprint: local.profile.self,
      alias: local.profile.alias,
      platform: local.profile.platform,
      capability: ClipboardCapability.forPlatform(local.profile.platform),
      isPaired: local.hasGroupSecret,
      groupLength: local.profile.group.length,
      openSessions: _wired.length,
    );
  }

  /// Every Device this one knows of, from every source it has.
  ///
  /// Connected peers first, then by name: a list that reorders as devices come
  /// and go is worse than useless when the user is trying to click one.
  List<PeerView> get peers {
    final local = _local;
    if (local == null) return const [];
    final profile = local.profile;
    final facts = <String, _PeerFacts>{};

    _PeerFacts at(Fingerprint fingerprint) =>
        facts.putIfAbsent(fingerprint.hex, () => _PeerFacts(fingerprint));

    // Weakest knowledge first; each later source overwrites what it knows.
    //
    // With one exception, and it is the whole reason `_PeerFacts.fromDiscovery`
    // exists: a Session's handshake is the *oldest* thing here about a name —
    // it is a snapshot taken when the Session opened and never refreshed — so
    // it is applied last only for the facts a Session is the authority on
    // (where the peer is, and that it is reachable there). For the name it
    // yields to anything live, or a rename would be invisible to every peer
    // already connected to the Device that renamed itself.
    for (final member in profile.group.members) {
      if (member == profile.self) continue;
      at(member);
    }
    for (final known in profile.knownDevices) {
      final entry = at(known.fingerprint);
      entry
        ..alias = known.alias
        ..platform = known.platform
        ..address = known.lastAddress
        ..lastSeen = known.lastSeen;
    }
    for (final discovered in _discovered) {
      final entry = at(discovered.fingerprint);
      entry
        ..alias = discovered.device.alias
        ..platform = discovered.device.platform
        ..address = discovered.address.address
        ..sessionPort = discovered.sessionPort
        ..pairingPort = discovered.pairingPort
        ..lastSeen ??= discovered.lastSeen
        ..fromDiscovery = true;
    }
    for (final wired in _wired.values) {
      final session = wired.session;
      final entry = at(session.peer);
      // A handshake is a *snapshot*: what the peer called itself at the moment
      // the Session was opened. It does not change for as long as the Session
      // lives, and `rename` documents that a peer's rename costs it every open
      // Session precisely because of this. Discovery is the live answer — the
      // peer re-announces every few seconds — so where Discovery has placed
      // this Device, its name is the fresher of the two and wins. Without
      // this, renaming a Device leaves the old name on every peer that still
      // holds a Session to it, which is every peer that was connected when the
      // rename happened, and the stale name outlives the rename by as long as
      // that Session survives.
      if (!entry.fromDiscovery) {
        entry
          ..alias = session.handshake.device.alias
          ..platform = session.handshake.device.platform;
      }
      entry
        // The address the Session is actually running on, which is the one
        // piece of knowledge here that is not a memory: Discovery may have
        // restarted and a Known Device record may never have been written, but
        // a live Session is where the peer demonstrably is. Falling back to
        // what is already known keeps the record rather than blanking it.
        ..address = session.address?.address ?? entry.address
        ..sessionPort = session.handshake.device.listenPort ?? entry.sessionPort
        ..connected = true
        ..lastSeen = _clock().toUtc();
    }

    final views = [
      for (final entry in facts.values)
        PeerView(
          fingerprint: entry.fingerprint,
          alias: entry.alias,
          platform: entry.platform,
          address: entry.address,
          sessionPort: entry.sessionPort,
          pairingPort: entry.pairingPort,
          isConnected: entry.connected,
          isConnecting:
              _autoPairing.contains(entry.fingerprint.hex) ||
              _autoConnecting.contains(entry.fingerprint.hex),
          isInGroup: profile.group.contains(entry.fingerprint),
          isFavorite: profile.isFavorite(entry.fingerprint),
          lastSeen: entry.lastSeen,
          remark: profile.remarkFor(entry.fingerprint),
        ),
    ];
    views.sort((a, b) {
      if (a.isConnected != b.isConnected) return a.isConnected ? -1 : 1;
      final byName = a.displayName.toLowerCase().compareTo(
        b.displayName.toLowerCase(),
      );
      return byName != 0 ? byName : a.fingerprint.compareTo(b.fingerprint);
    });
    return views;
  }

  /// The Devices Discovery currently hears, exactly as it reports them.
  ///
  /// Unlike [peers] this is not merged with the group, the Known Devices
  /// record, or live Sessions: it is only what was heard lately, and every
  /// address each peer was heard at — which is what a share link needs to
  /// pick a local address on a link a recipient can actually reach.
  List<DiscoveredPeer> get discoveredPeers => _discovered;

  /// Every group this Device is a member of, dissolved ones included.
  ///
  /// A dissolved group stays in the list because its conversation stays as
  /// read-only history — the record has to outlive the operation that ended
  /// it, and so does the row that opens it.
  List<GroupView> get groups {
    final local = _local;
    if (local == null) return const [];
    final self = local.profile.self;
    return [
      for (final record in _groups.values)
        if (record.members.contains(self))
          GroupView(
            id: record.id,
            name: record.name,
            members: record.members,
            onlineCount:
                1 +
                record.members
                    .where((member) => member != self)
                    .where((member) => _wired.containsKey(member.hex))
                    .length,
            creator: record.creator,
            isCreator: record.creator == self,
            dissolved: record.dissolved,
          ),
    ];
  }

  /// Creates a group named [name] with [members], and tells every member.
  ///
  /// [members] may name any Device in the Owner Group; this Device is added
  /// implicitly, and members that are not in the group are ignored rather
  /// than refused — a stale selection is a smaller wrong than a failed
  /// create. At least one other member must remain: a group of one is a
  /// direct conversation wearing a group's clothes.
  ///
  /// The operation goes out as a `groupCtl` Transfer to every member that
  /// has a capable Session, and waits in the group outbox for the rest —
  /// the same delivery rule a chat message follows, because membership *is*
  /// delivered state: a member that was offline learns the group exists when
  /// it comes back.
  Future<GroupRecord> createGroup({
    required String name,
    required Set<Fingerprint> members,
  }) async {
    final local = _requireLocal();
    if (!local.hasGroupSecret) {
      throw const AppStateException(AppRefusal.notPaired);
    }
    final self = local.profile.self;
    final roster = {
      for (final member in members)
        if (member != self && local.profile.group.contains(member)) member,
    };
    if (roster.isEmpty) {
      throw ArgumentError.value(members, 'members', 'no groupable members');
    }
    if (roster.length + 1 > kMaxGroupMembers) {
      throw ArgumentError.value(
        members,
        'members',
        'a group holds at most $kMaxGroupMembers members',
      );
    }
    final trimmed = DeviceDescriptor.sanitiseAlias(name);
    if (trimmed.isEmpty) {
      throw ArgumentError.value(name, 'name', 'a group needs a name');
    }
    final id = _newGroupId();
    final record = GroupRecord(
      id: id,
      name: trimmed,
      creator: self,
      members: {self, ...roster},
      seq: 1,
    );
    final op = GroupOp(
      groupId: id,
      seq: 1,
      name: record.name,
      members: record.members,
      dissolved: false,
      actor: self,
      eventId: _newUnsentId(),
      event: const GroupEvent(kind: GroupEventKind.create),
    );
    _groups[id] = record;
    await _broadcastGroupOp(op);
    _notify();
    await _persistHistory();
    return record;
  }

  /// Renames [groupId] to [name]. Creator only.
  Future<void> renameGroup(String groupId, String name) =>
      _changeGroup(groupId, name: name, event: GroupEventKind.rename);

  /// Adds [members] to [groupId]. Creator only.
  ///
  /// Only Devices in the Owner Group can be added — the same trust boundary
  /// the group itself lives inside — and Devices already in it are ignored.
  Future<void> addGroupMembers(String groupId, Set<Fingerprint> members) =>
      _changeGroup(groupId, added: members, event: GroupEventKind.add);

  /// Removes [member] from [groupId]. Creator only.
  ///
  /// The creator cannot remove itself: leaving is what dissolving is for,
  /// and a group whose creator is not in it has nobody who may manage it.
  Future<void> removeGroupMember(String groupId, Fingerprint member) {
    final self = _requireLocal().profile.self;
    if (member == self) {
      throw ArgumentError.value(
        member,
        'member',
        'the creator leaves by dissolving the group',
      );
    }
    return _changeGroup(
      groupId,
      removed: member,
      event: GroupEventKind.remove,
      eventMember: member,
    );
  }

  /// Dissolves [groupId]. Creator only.
  ///
  /// The conversation stays as read-only history on every member's Device —
  /// the record is kept, marked dissolved, exactly as a removed member's is.
  /// Messages still owed to unreachable members are dropped with it: there
  /// is nobody left to owe them to.
  Future<void> dissolveGroup(String groupId) =>
      _changeGroup(groupId, dissolved: true, event: GroupEventKind.dissolve);

  /// Leaves [groupId]. Any member may — except the creator, whose leaving
  /// is what dissolving is for.
  ///
  /// The one management operation a non-creator may announce: the actor is
  /// the member itself, and receivers verify the roster is exactly the old
  /// one minus the actor before believing it. This Device keeps the record
  /// and its history like a member the creator removed — the row simply
  /// stops being a conversation it can write to.
  Future<void> leaveGroup(String groupId) async {
    final record = _groups[groupId];
    final self = _requireLocal().profile.self;
    if (record == null || record.dissolved || !record.members.contains(self)) {
      throw AppStateException(AppRefusal.groupUnavailable, groupId);
    }
    if (record.creator == self) {
      throw ArgumentError.value(
        groupId,
        'groupId',
        'the creator leaves by dissolving the group',
      );
    }
    final roster = {...record.members}..remove(self);
    final op = GroupOp(
      groupId: groupId,
      seq: record.seq + 1,
      name: record.name,
      members: roster,
      dissolved: false,
      actor: self,
      eventId: _newUnsentId(),
      event: const GroupEvent(kind: GroupEventKind.leave),
    );
    _applyGroupOp(op, self);
    await _broadcastGroupOp(op);
    _notify();
    await _persistHistory();
  }

  /// Sends [text] to every member of [groupId].
  ///
  /// One message, one id, one copy per member: each reachable member gets its
  /// own Transfer carrying the same envelope, and each unreachable one gets
  /// a copy in the group outbox that flushes when its Session comes up. See
  /// [_sendGroupPayload].
  ///
  /// [mentions] names the members the message @-mentions; a member that is
  /// not in the group is ignored. Pass the result of
  /// [_mentionsInText] or an explicit set — the composer parses `@alias`
  /// tokens before calling.
  Future<void> sendGroupText(
    String groupId,
    String text, {
    Set<Fingerprint> mentions = const {},
  }) async {
    final record = _requireLiveGroup(groupId);
    final body = text.trim();
    if (body.isEmpty) {
      throw ArgumentError.value(text, 'text', 'a message needs a body');
    }
    await _sendGroupPayload(
      record: record,
      messageId: _newUnsentId(),
      innerKind: PayloadKind.text,
      body: body,
      mentions: mentions,
    );
  }

  /// Sends [file] to every member of [groupId] as an image message.
  ///
  /// [appOwned] marks the one file this app may take away again — the
  /// temporary image a paste writes — exactly as [sendAppOwnedImage] does
  /// for a direct send.
  Future<void> sendGroupImage(
    String groupId,
    File file, {
    bool appOwned = false,
    Set<Fingerprint> mentions = const {},
  }) => _sendGroupPayload(
    record: _requireLiveGroup(groupId),
    messageId: _newUnsentId(),
    innerKind: PayloadKind.image,
    file: file,
    appOwned: appOwned,
    mentions: mentions,
  );

  /// Sends [file] to every member of [groupId] as a file message.
  Future<void> sendGroupFile(
    String groupId,
    File file, {
    Set<Fingerprint> mentions = const {},
  }) => _sendGroupPayload(
    record: _requireLiveGroup(groupId),
    messageId: _newUnsentId(),
    innerKind: PayloadKind.file,
    file: file,
    mentions: mentions,
  );

  /// Removes every message in [groupId]'s conversation.
  ///
  /// The group counterpart of [clearConversation]: messages, queued copies
  /// and the reading mark all go, the group itself stays. Messages still in
  /// flight are flagged rather than cancelled, so their endings cannot put
  /// the cleared history back — and copies still owed to other members are
  /// dropped with them, because a message the sender deleted is not owed to
  /// anyone.
  Future<void> clearGroupConversation(String groupId) async {
    for (final tracked in _transfers) {
      if (tracked.group == groupId) tracked.dismissed = true;
    }
    _transfers.removeWhere((tracked) => tracked.group == groupId);
    _history.removeWhere((record) => record.group == groupId);
    // Chat copies are owed to nobody once the conversation is cleared, but a
    // management operation still is: a pending remove or dissolve is the
    // correction a member who was offline when it was issued is still owed,
    // and dropping it here would leave that member believing a group this
    // Device has already ended. The prune keeps the same exemption.
    _groupOutbox.removeWhere(
      (entry) => entry.groupId == groupId && entry.kind != PayloadKind.groupCtl,
    );
    _reading.forgetKey(groupConversationKey(groupId));
    _notify();
    await _persistHistory();
  }

  /// Deletes [groupId]'s conversation and forgets the group on this Device.
  ///
  /// Local, like [deleteConversation]: the other members keep their copy of
  /// the group and are told nothing. What goes is this Device's record of
  /// it — the messages, the queued copies, the reading mark — plus the
  /// group itself, so a group this Device is no longer in simply stops
  /// existing here. A member removed by the creator keeps the same ending:
  /// the record arrives marked with them absent and the row disappears.
  Future<void> deleteGroupConversation(String groupId) async {
    await clearGroupConversation(groupId);
    _groups.remove(groupId);
    await _persistHistory();
    _notify();
  }

  /// The group [groupId], when this Device is still in it and it is live.
  GroupRecord _requireLiveGroup(String groupId) {
    final record = _groups[groupId];
    final self = _requireLocal().profile.self;
    if (record == null || record.dissolved || !record.members.contains(self)) {
      throw AppStateException(AppRefusal.groupUnavailable, groupId);
    }
    return record;
  }

  /// A new group id: 16 random bytes as 32 lowercase hex characters.
  String _newGroupId() {
    final bytes = Uint8List(16);
    for (var index = 0; index < bytes.length; index++) {
      bytes[index] = _unsentIds.nextInt(256);
    }
    return toHex(bytes);
  }

  /// The members [text] @-mentions, resolved against [record]'s roster.
  ///
  /// The composer has no picker: a mention is written `@alias` like it is
  /// typed everywhere else, and this resolves the token against what each
  /// member is called *here*. Matching is on the announced alias — the name
  /// the sender sees and the name the receiver will see — falling back to
  /// the address and then the fingerprint short form, the same order
  /// [PeerView.displayName] uses. A token that matches nobody mentions
  /// nobody, which is the honest answer: `@typo` is words, not a mention.
  Set<Fingerprint> mentionsInGroupText(String groupId, String text) =>
      _mentionsInGroupText(groupId, text).keys.toSet();

  /// [mentionsInGroupText] with this Device counted as a possible mention.
  ///
  /// The composer resolves what *it* writes and never mentions itself; the
  /// receiving side verifies what *it* was named in, which is the opposite
  /// exclusion — so the same walk runs with [includeSelf] flipped, and self
  /// answers to the alias this Device announces rather than to a PeerView
  /// that, by construction, does not list it.
  Set<Fingerprint> _verifiedMentionsInGroupText(String groupId, String text) =>
      _mentionsInGroupText(groupId, text, includeSelf: true).keys.toSet();

  /// The members [text] @-mentions, mapped to the name each was written
  /// as, resolved against [record]'s roster.
  ///
  /// The composer has no picker: a mention is written `@alias` like it is
  /// typed everywhere else, and this resolves the token against what each
  /// member is called *here*. Matching is on the announced alias — the name
  /// the sender sees and the name the receiver will see — falling back to
  /// the address and then the fingerprint short form, the same order
  /// [PeerView.displayName] uses. A token that matches nobody mentions
  /// nobody, which is the honest answer: `@typo` is words, not a mention.
  ///
  /// The token travels with the fingerprint in the envelope's `att` field:
  /// the name that matched is a *local* fact — a remark only this Device
  /// knows — so the receiver could never reproduce the mapping, but it can
  /// check the body really contains the token that was claimed.
  Map<Fingerprint, String> _mentionsInGroupText(
    String groupId,
    String text, {
    bool includeSelf = false,
  }) {
    final record = _groups[groupId];
    if (record == null) return const {};
    final self = _requireLocal().profile.self;
    final mentions = <Fingerprint, String>{};
    for (final member in record.members) {
      if (!includeSelf && member == self) continue;
      final names = _mentionNamesFor(member);
      for (final name in names) {
        if (_mentionsName(text, name)) {
          mentions[member] = name;
          break;
        }
      }
    }
    return mentions;
  }

  /// The names [member] answers to in an `@`-mention on this Device.
  ///
  /// The announced alias and display name when a PeerView knows the member,
  /// the fingerprint short form always, and — for this Device itself, which
  /// no PeerView lists — the alias it announces.
  Set<String> _mentionNamesFor(Fingerprint member) {
    final view = _peerViewFor(member);
    final names = <String>{
      if (view != null) view.alias ?? '',
      if (view != null) view.displayName,
      member.short(),
    }..removeWhere((name) => name.isEmpty);
    final local = _local;
    if (view == null && local != null && member == local.profile.self) {
      names.add(local.profile.alias);
    }
    return names;
  }

  /// Whether [text] contains `@`[name] as a whole token.
  ///
  /// A substring test is not enough: `@Al` must not fire inside `@Alice`,
  /// and `mail@alice` is an address, not a mention. The boundaries are the
  /// characters a name can be made of — ASCII word characters and the
  /// scripts aliases are actually written in (CJK ideographs, kana, hangul)
  /// — so `@小明。` matches while `@小明你好` does not: `。` is punctuation,
  /// `你` is a name character.
  static bool _mentionsName(String text, String name) {
    if (name.isEmpty) return false;
    final token = '@$name';
    var index = text.indexOf(token);
    while (index >= 0) {
      final before = index == 0 ? '' : text[index - 1];
      final afterIndex = index + token.length;
      final after = afterIndex >= text.length ? '' : text[afterIndex];
      if (!isMentionNameChar(before) && !isMentionNameChar(after)) {
        return true;
      }
      index = text.indexOf(token, index + 1);
    }
    return false;
  }

  PeerView? _peerViewFor(Fingerprint fingerprint) {
    for (final peer in peers) {
      if (peer.fingerprint == fingerprint) return peer;
    }
    return null;
  }

  /// Applies a management change this Device is entitled to make.
  ///
  /// Only the creator may change a group, and the check is here rather than
  /// only in the public methods so that the wire path — which never calls
  /// them — is held to the same rule. [added] and [removed] are deltas; the
  /// operation itself carries the whole resulting roster, which is what
  /// every member converges on.
  Future<void> _changeGroup(
    String groupId, {
    String? name,
    Set<Fingerprint>? added,
    Fingerprint? removed,
    bool dissolved = false,
    required GroupEventKind event,
    Fingerprint? eventMember,
  }) async {
    final record = _groups[groupId];
    final self = _requireLocal().profile.self;
    if (record == null || record.creator != self || record.dissolved) {
      throw AppStateException(AppRefusal.groupUnavailable, groupId);
    }
    final local = _requireLocal();
    final roster = {...record.members};
    if (added != null) {
      roster.addAll(
        added.where(
          (member) => member != self && local.profile.group.contains(member),
        ),
      );
    }
    if (removed != null) roster.remove(removed);
    if (!dissolved && !roster.contains(self)) {
      // The creator cannot be removed from its own group: the roster it
      // computed would leave nobody entitled to manage what is left.
      throw AppStateException(AppRefusal.groupUnavailable, groupId);
    }
    if (roster.length > kMaxGroupMembers) {
      throw AppStateException(AppRefusal.groupUnavailable, groupId);
    }
    final trimmed = name == null ? null : DeviceDescriptor.sanitiseAlias(name);
    final op = GroupOp(
      groupId: groupId,
      seq: record.seq + 1,
      name: trimmed == null || trimmed.isEmpty ? record.name : trimmed,
      members: roster,
      dissolved: dissolved || record.dissolved,
      actor: self,
      eventId: _newUnsentId(),
      event: GroupEvent(
        kind: event,
        member: eventMember,
        // An add names everyone it actually added — the delta, not the
        // request, so Devices already in the group are not announced as
        // joining twice. Sorted so the wire form is stable.
        members: [
          if (event == GroupEventKind.add)
            ...roster.difference(record.members).toList()
              ..sort((a, b) => a.hex.compareTo(b.hex)),
        ],
      ),
    );
    // The previous roster is told as well as the new one: a removed member
    // is not in [op.members] but is exactly the Device that most needs the
    // operation — without it, its copy of the group would stay live forever.
    _applyGroupOp(op, self);
    await _broadcastGroupOp(op, alsoNotify: record.members);
    _notify();
    await _persistHistory();
  }

  /// Sends [op] to every member that can hear it, queueing the rest.
  ///
  /// A member is reachable for this purpose when it has a Session whose
  /// handshake advertised the groups capability — an older build would
  /// decode the kind but render the envelope as message text, which is
  /// exactly what the capability exists to prevent. Everyone else gets a
  /// `groupCtl` entry in the outbox, delivered when their Session comes up.
  ///
  /// [alsoNotify] names Devices outside [op.members] that still have to hear
  /// it — today that is only the member a remove operation just took out,
  /// whose own copy of the roster is the stale one being corrected.
  Future<void> _broadcastGroupOp(
    GroupOp op, {
    Set<Fingerprint>? alsoNotify,
  }) async {
    final self = _requireLocal().profile.self;
    final body = op.encode();
    final recipients = {...op.members, ...?alsoNotify};
    for (final member in recipients) {
      if (member == self) continue;
      final pending = GroupPendingMessage(
        groupId: op.groupId,
        messageId: op.eventId,
        peer: member,
        kind: PayloadKind.groupCtl,
        body: body,
        at: _clock(),
      );
      final wired = _wired[member.hex];
      if (wired == null || !wired.session.handshake.groups) {
        _enqueueGroup(pending);
        continue;
      }
      // Queued before the Offer goes out, like a chat copy: an operation
      // lost between send and settle would leave this Device and the
      // member on different snapshots until the next change, and there
      // may never be one.
      _enqueueGroup(pending);
      final key = _pendingKey(pending);
      _groupSendsInFlight.add(key);
      try {
        final transfer = await wired.engine.sendEnvelope(
          kind: PayloadKind.groupCtl,
          text: body,
        );
        _track(
          transfer,
          member,
          group: op.groupId,
          messageId: op.eventId,
          author: self,
          shownKind: PayloadKind.groupCtl,
        );
        _watchGroupSend(transfer, pending);
      } on Object catch (error) {
        _groupSendsInFlight.remove(key);
        _notice(
          'a group update for ${op.groupId} could not be sent to '
          '${member.short()}: $error',
        );
      }
    }
    _pruneGroupOutbox();
    await _persistHistory();
  }

  /// Fans one group message out to every member of [record].
  ///
  /// The sender mints [messageId] once and every copy carries it, which is
  /// what makes N Transfers one message: each member's copy lands under the
  /// same `group + author + messageId` handle, and a resent copy is
  /// recognised as the same message rather than a second one.
  ///
  /// A member with no capable Session gets a [GroupPendingMessage] instead
  /// of a Transfer; [_flushGroupOutbox] delivers it when the Session comes
  /// up. A member whose send *fails* is queued the same way — the message
  /// is owed, and owing it is what the outbox is for.
  Future<void> _sendGroupPayload({
    required GroupRecord record,
    required String messageId,
    required PayloadKind innerKind,
    String? body,
    File? file,
    bool appOwned = false,
    Set<Fingerprint> mentions = const {},
  }) async {
    final self = _requireLocal().profile.self;
    // The tokens the mentions were written as, for the envelope's `att`
    // field: re-resolved here rather than taken from the caller because the
    // names that matched are a local fact, and only the text can say which
    // token named which member. Mentions passed explicitly — outside what
    // the body @-names — carry no token and are verified the old way.
    final mentionTokens = body == null
        ? const <Fingerprint, String>{}
        : {
            for (final entry in _mentionsInGroupText(record.id, body).entries)
              if (mentions.contains(entry.key)) entry.key: entry.value,
          };
    final envelope = GroupChatEnvelope(
      groupId: record.id,
      messageId: messageId,
      innerKind: innerKind,
      body: body ?? '',
      mentions: mentions,
      mentionTokens: mentionTokens,
    ).encode();
    final mentionsList = mentions.toList();
    for (final member in record.members) {
      if (member == self) continue;
      final wired = _wired[member.hex];
      if (wired == null || !wired.session.handshake.groups) {
        _enqueueGroup(
          _pendingFor(
            record: record,
            messageId: messageId,
            member: member,
            innerKind: innerKind,
            body: body,
            file: file,
            appOwned: appOwned,
            mentions: mentions,
            mentionTokens: mentionTokens,
          ),
        );
        continue;
      }
      final pending = _pendingFor(
        record: record,
        messageId: messageId,
        member: member,
        innerKind: innerKind,
        body: body,
        file: file,
        appOwned: appOwned,
        mentions: mentions,
        mentionTokens: mentionTokens,
      );
      // Every copy is owed from the moment it is queued, online or not:
      // `sendEnvelope` only writes the Offer, and a process that dies
      // before the Transfer settles would otherwise leave the message
      // nowhere — not in the history, not in the outbox. Queued first and
      // marked in flight, the entry is what a restart flushes, and the
      // receiver's message-id dedup makes a delivered-again copy harmless.
      _enqueueGroup(pending);
      final key = _pendingKey(pending);
      _groupSendsInFlight.add(key);
      try {
        final transfer = file == null
            ? await wired.engine.sendEnvelope(
                kind: PayloadKind.group,
                text: envelope,
              )
            : await _offerGroupFile(wired.engine, envelope, file, innerKind);
        _track(
          transfer,
          member,
          group: record.id,
          messageId: messageId,
          author: self,
          mentions: mentionsList,
          body: _inlineBodyOf(innerKind, body),
          shownKind: innerKind,
          localPath: file?.path,
          appOwned: appOwned,
        );
        _watchGroupSend(transfer, pending);
      } on Object catch (error) {
        _groupSendsInFlight.remove(key);
        _notice(
          'a group message for ${record.id} could not be sent to '
          '${member.short()}: $error',
        );
      }
    }
    _pruneGroupOutbox();
    _notify();
    await _persistHistory();
  }

  /// The body a tracked group message shows for [innerKind], or null when
  /// the kind carries none — a file or image's content is its items, and
  /// the envelope it travelled in is metadata, not words.
  static String? _inlineBodyOf(PayloadKind innerKind, String? body) {
    if (innerKind == PayloadKind.text || innerKind == PayloadKind.emoji) {
      return body;
    }
    return null;
  }

  /// The outbox entry a member's copy of a group message becomes when it
  /// cannot be sent now.
  GroupPendingMessage _pendingFor({
    required GroupRecord record,
    required String messageId,
    required Fingerprint member,
    required PayloadKind innerKind,
    String? body,
    File? file,
    bool appOwned = false,
    Set<Fingerprint> mentions = const {},
    Map<Fingerprint, String> mentionTokens = const {},
  }) {
    final inline =
        innerKind == PayloadKind.text || innerKind == PayloadKind.emoji;
    return GroupPendingMessage(
      groupId: record.id,
      messageId: messageId,
      peer: member,
      kind: PayloadKind.group,
      innerKind: innerKind,
      // The inner body, not the envelope: the envelope is rebuilt from the
      // entry's own fields at flush time, so what is stored is what the
      // bubble will show.
      body: inline ? body : null,
      mentions: mentions,
      mentionTokens: mentionTokens,
      filePath: file?.path,
      names: file == null ? [innerKind.wireName] : [fileNameOf(file.path)],
      totalBytes: inline
          ? utf8.encode(body ?? '').length
          : file == null
          ? 0
          : file.existsSync()
          ? file.lengthSync()
          : 0,
      appOwned: appOwned,
      at: _clock(),
    );
  }

  /// Offers [file]'s bytes under a group envelope, one item, digest-checked
  /// — the same shape [sendImage] and [sendFile] produce for a direct send,
  /// with the envelope riding in `text` the way a direct image's does not.
  Future<OutgoingTransfer> _offerGroupFile(
    TransferEngine engine,
    String envelope,
    File file,
    PayloadKind innerKind,
  ) async {
    // A fresh source per member: each engine hashes and streams its own
    // copy, and a source is not safe to read from two engines at once.
    final source = await ChunkedFileByteSource.open(file);
    try {
      return await engine.sendEnvelope(
        kind: PayloadKind.group,
        text: envelope,
        items: [OutgoingItem(name: fileNameOf(file.path), source: source)],
      );
    } on Object {
      await source.close();
      rethrow;
    }
  }

  /// Settles [entry]'s outbox copy against [transfer]'s outcome.
  ///
  /// The entry is already queued — every copy is owed from the moment it
  /// is sent, so a crash between the Offer and the outcome still has the
  /// message on record. What the outcome decides is only whether the debt
  /// is paid: [TransferCompleted] and [TransferRejected] both retire the
  /// entry (a rejection is an answer, and asking again on every sweep
  /// would only ask the same question twice), while anything else leaves
  /// it queued for the next flush — a Session that dies mid-transfer, a
  /// link that drops, a member that lets the offer lapse.
  void _watchGroupSend(OutgoingTransfer transfer, GroupPendingMessage entry) {
    final key = _pendingKey(entry);
    unawaited(
      transfer.outcome.then(
        (outcome) {
          _groupSendsInFlight.remove(key);
          if (outcome is TransferCompleted) {
            _groupOutbox.removeWhere((e) => _pendingKey(e) == key);
            _notify();
            unawaited(_persistHistory());
            return;
          }
          if (outcome is TransferRejected) {
            _groupOutbox.removeWhere((e) => _pendingKey(e) == key);
            _notice(
              'a group ${entry.kind == PayloadKind.groupCtl ? 'update' : 'message'} '
              'for ${entry.groupId} was refused by ${entry.peer.short()}',
            );
            _notify();
            unawaited(_persistHistory());
            return;
          }
          _pendingSendFailed(entry);
        },
        onError: (Object _) {
          _groupSendsInFlight.remove(key);
          _pendingSendFailed(entry);
        },
      ),
    );
  }

  /// Queues [entry] for its member, bounded the way the history is.
  ///
  /// The bound is per *message*, not per member-copy: a group keeps at most
  /// [_maxPendingGroupMessages] distinct queued messages, and queueing one
  /// more drops the oldest message's copies for every member — with a
  /// system line in the group saying so, because a message that silently
  /// never arrives is worse than one that never arrives and says why.
  void _enqueueGroup(GroupPendingMessage entry) {
    final groupEntries = _groupOutbox
        .where((e) => e.groupId == entry.groupId)
        .toList();
    final messageIds = <String>{for (final e in groupEntries) e.messageId};
    if (!messageIds.contains(entry.messageId) &&
        messageIds.length >= _maxPendingGroupMessages) {
      // The oldest queued message for this group goes: the outbox is
      // append-ordered, so its first entry's position marks it. A message
      // whose copy is already on the wire is not a candidate — evicting it
      // would leave its in-flight lock pointed at an entry that no longer
      // exists, and the retry it was owed would never run. When every
      // queued message is in flight the bound is exceeded for a moment
      // rather than broken: the locks clear when the Transfers settle.
      String? oldest;
      for (final candidate in groupEntries) {
        final key = _pendingKey(candidate);
        if (!_groupSendsInFlight.contains(key)) {
          oldest = candidate.messageId;
          break;
        }
      }
      oldest ??= groupEntries.first.messageId;
      _groupOutbox.removeWhere(
        (e) => e.groupId == entry.groupId && e.messageId == oldest,
      );
      _rememberGroupNotice(entry.groupId, 'queueFull');
    }
    _groupOutbox.add(entry);
  }

  /// The most distinct messages one group may owe at once.
  static const int _maxPendingGroupMessages = 100;

  /// How long a queued group message is owed before it is dropped.
  static const Duration _groupOutboxTtl = Duration(days: 7);

  /// How many failed flushes a queued message survives before it is
  /// dropped. Each attempt is a Session that came up and could not carry
  /// it — a file that has been moved, a member that keeps refusing — and
  /// ten of those is a message that is not going to arrive.
  static const int _maxPendingAttempts = 10;

  /// Queued entries whose Transfer is already on the wire.
  ///
  /// An entry stays in [_groupOutbox] until its Transfer's outcome arrives,
  /// which can be minutes for a file the member has not answered yet — and
  /// the reconcile sweep asks for a flush every couple of seconds. Without
  /// this set each sweep would offer the same message again.
  final Set<String> _groupSendsInFlight = {};

  /// What names one queued copy while its Transfer is in flight.
  ///
  /// NUL-separated like the handles the messages themselves are named by:
  /// no wire decoder lets a separator character into any of these fields,
  /// so two different copies can never build one key.
  static String _pendingKey(GroupPendingMessage entry) =>
      '${entry.groupId}\u0000${entry.peer.hex}\u0000${entry.messageId}\u0000'
      '${entry.kind.wireName}';

  /// Counts one failed delivery attempt against [entry].
  ///
  /// Shared by the two ways a queued send fails: `sendEnvelope` throwing
  /// before the Offer exists, and the Transfer settling to anything but
  /// [TransferCompleted] after it does. At [_maxPendingAttempts] the entry
  /// is dropped and the group is told, because a message that never arrived
  /// and never said so is worse than one that never arrives.
  void _pendingSendFailed(GroupPendingMessage entry, {Object? error}) {
    final attempts = entry.attempts + 1;
    final index = _groupOutbox.indexOf(entry);
    if (index >= 0) {
      if (attempts >= _maxPendingAttempts) {
        _rememberGroupNotice(entry.groupId, 'sendFailed');
        _groupOutbox.removeAt(index);
      } else {
        _groupOutbox[index] = entry.withAttempt();
      }
    }
    _notice(
      'a queued group message for ${entry.groupId} could not be sent to '
      '${entry.peer.short()}'
      '${error == null ? '' : ': $error'}',
    );
    unawaited(_persistHistory());
  }

  /// Writes a system line into [groupId]'s conversation.
  ///
  /// The group's own events — a queue that overflowed, a message that could
  /// not be delivered — are facts about the conversation, so they are kept
  /// the way a management operation's record is: a `groupCtl` message whose
  /// body is a `sys:` marker rather than an operation, which the
  /// conversation renders as a notice instead of an event.
  void _rememberGroupNotice(String groupId, String code) {
    final self = _local?.profile.self;
    if (self == null) return;
    _history.add(
      MessageRecord(
        peer: self,
        id: 'sys-$code-${_newUnsentId()}',
        direction: TransferDirection.outgoing,
        kind: PayloadKind.groupCtl,
        at: _clock(),
        state: TransferState.completed,
        names: const [],
        totalBytes: 0,
        text: 'sys:$code',
        group: groupId,
      ),
    );
    if (_history.length > maxRememberedMessages) {
      _history.removeRange(0, _history.length - maxRememberedMessages);
    }
  }

  /// Drops outbox entries that can never be delivered again.
  ///
  /// Three ways an entry stops being owed: its group is gone or this Device
  /// is no longer in it, the message is older than [_groupOutboxTtl], or it
  /// has failed [_maxPendingAttempts] flushes. Pruned on every enqueue,
  /// broadcast and flush, so the queue cannot grow for the life of the
  /// install.
  void _pruneGroupOutbox() {
    final self = _local?.profile.self;
    final cutoff = _clock().subtract(_groupOutboxTtl);
    _groupOutbox.removeWhere((entry) {
      final group = _groups[entry.groupId];
      if (group == null) return true;
      // A chat copy is owed only to a current member of a live group, by a
      // Device that is still in it. A `groupCtl` operation is owed whoever
      // has not heard it yet — which is exactly the member a remove, a
      // leave or a dissolve just took out, or the member who was offline
      // when the group ended — so it survives this Device's own departure
      // from the roster. Pruning those by the *new* state would silence the
      // correction itself: a leave that never flushes is a member everyone
      // else still believes is here.
      if (entry.kind != PayloadKind.groupCtl) {
        if (self == null ||
            !group.members.contains(self) ||
            group.dissolved ||
            !group.members.contains(entry.peer)) {
          return true;
        }
      }
      return entry.at.isBefore(cutoff) || entry.attempts >= _maxPendingAttempts;
    });
  }

  /// Delivers every outbox entry owed to [peer], now that its Session is up.
  ///
  /// Called when a Session is adopted — the one moment "the member is
  /// reachable" becomes true. Each entry is sent as the Transfer it would
  /// have been originally, with the same envelope and the same message id,
  /// so the member's copy is indistinguishable from a fresh send and this
  /// Device's own copy lands under the same handle the queued bubble did.
  Future<void> _flushGroupOutbox(Fingerprint peer) async {
    if (!_flushingGroupPeers.add(peer.hex)) return;
    try {
      await _flushGroupOutboxInner(peer);
    } finally {
      _flushingGroupPeers.remove(peer.hex);
    }
  }

  Future<void> _flushGroupOutboxInner(Fingerprint peer) async {
    final wired = _wired[peer.hex];
    final self = _local?.profile.self;
    if (wired == null ||
        self == null ||
        !wired.session.handshake.groups ||
        _groupOutbox.isEmpty) {
      return;
    }
    final due = [
      for (final entry in _groupOutbox)
        if (entry.peer == peer) entry,
    ];
    if (due.isEmpty) return;
    for (final entry in due) {
      final group = _groups[entry.groupId];
      // The same rule the prune keeps: a chat copy goes only to a current
      // member of a live group, from a Device still in it, while a
      // management operation goes to whomever is reachable — a removed
      // member, a group that has since dissolved, or this Device itself
      // after it left, is owed the operation that changed the state.
      final isCtl = entry.kind == PayloadKind.groupCtl;
      if (group == null ||
          (!isCtl &&
              (!group.members.contains(self) ||
                  group.dissolved ||
                  !group.members.contains(peer)))) {
        continue;
      }
      final key = _pendingKey(entry);
      if (_groupSendsInFlight.contains(key)) continue;
      try {
        final transfer = await _sendPending(entry, wired.engine, self);
        // The entry is owed until the Transfer's outcome says otherwise:
        // `sendEnvelope` only writes the Offer, and a Session that dies — a
        // crossed dial losing its race, a link that drops mid-offer — fails
        // the Transfer rather than throwing here. Removing the entry now
        // would lose the message exactly when it is most owed.
        _groupSendsInFlight.add(key);
        unawaited(
          transfer.outcome.then(
            (outcome) {
              _groupSendsInFlight.remove(key);
              if (outcome is TransferCompleted) {
                _groupOutbox.remove(entry);
                _notify();
                unawaited(_persistHistory());
              } else if (outcome is TransferRejected) {
                // The member answered and said no: that is a delivered
                // attempt, not a failure to retry — offering it again on the
                // next sweep would only ask the same question twice.
                _groupOutbox.remove(entry);
                _notify();
                unawaited(_persistHistory());
              } else {
                _pendingSendFailed(entry);
              }
            },
            onError: (Object _) {
              _groupSendsInFlight.remove(key);
              _pendingSendFailed(entry);
            },
          ),
        );
      } on Object catch (error) {
        _pendingSendFailed(entry, error: error);
      }
    }
    _pruneGroupOutbox();
    _notify();
    await _persistHistory();
  }

  /// Sends one queued entry as the Transfer it stands for, and returns it.
  ///
  /// The caller keeps the outbox entry until the returned Transfer's outcome
  /// arrives — see [_flushGroupOutboxInner].
  Future<OutgoingTransfer> _sendPending(
    GroupPendingMessage entry,
    TransferEngine engine,
    Fingerprint self,
  ) async {
    if (entry.kind == PayloadKind.groupCtl) {
      final body = entry.body;
      if (body == null) {
        throw StateError('a queued group operation carries no body');
      }
      final transfer = await engine.sendEnvelope(
        kind: PayloadKind.groupCtl,
        text: body,
      );
      _track(
        transfer,
        entry.peer,
        group: entry.groupId,
        messageId: entry.messageId,
        author: self,
        shownKind: PayloadKind.groupCtl,
      );
      return transfer;
    }
    final inner = entry.innerKind;
    if (inner == null) {
      throw StateError('a queued group message names no inner kind');
    }
    final group = _groups[entry.groupId];
    if (group == null) {
      throw StateError('the group a queued message belongs to is gone');
    }
    final envelope = GroupChatEnvelope(
      groupId: entry.groupId,
      messageId: entry.messageId,
      innerKind: inner,
      body: entry.body ?? '',
      mentions: entry.mentions,
      mentionTokens: entry.mentionTokens,
    ).encode();
    final path = entry.filePath;
    final OutgoingTransfer transfer;
    if (path == null) {
      transfer = await engine.sendEnvelope(
        kind: PayloadKind.group,
        text: envelope,
      );
    } else {
      final file = File(path);
      if (!await file.exists()) {
        throw StateError('the queued file is gone: $path');
      }
      final source = await ChunkedFileByteSource.open(file);
      try {
        transfer = await engine.sendEnvelope(
          kind: PayloadKind.group,
          text: envelope,
          items: [
            OutgoingItem(
              name: entry.names.isEmpty ? fileNameOf(path) : entry.names.first,
              source: source,
            ),
          ],
        );
      } on Object {
        await source.close();
        rethrow;
      }
    }
    _track(
      transfer,
      entry.peer,
      group: entry.groupId,
      messageId: entry.messageId,
      author: self,
      mentions: entry.mentions.toList(),
      body: _inlineBodyOf(inner, entry.body),
      shownKind: inner,
      localPath: path,
      appOwned: entry.appOwned,
    );
    return transfer;
  }

  /// Applies a management operation this Device received or made itself.
  ///
  /// Convergence is the whole rule: an operation only ever moves a group
  /// forward, so it is applied when its [GroupOp.seq] is newer than what is
  /// held, and the actor must be the recorded creator — membership and name
  /// are the creator's alone to change, and a member that sends an
  /// operation anyway is ignored rather than obeyed. For a group this
  /// Device has never seen, the operation is adopted only when it names
  /// this Device as a member: a group you were never in is not yours to
  /// hold.
  void _applyGroupOp(GroupOp op, Fingerprint actor) {
    final self = _local?.profile.self;
    if (self == null) return;
    if (op.actor != actor) {
      _notice(
        'ignored a group update for ${op.groupId}: the Session peer '
        '${actor.short()} is not the operation\'s actor ${op.actor.short()}',
      );
      return;
    }
    final existing = _groups[op.groupId];
    GroupRecord record;
    if (existing != null) {
      if (op.event.kind == GroupEventKind.leave) {
        // A leave is the one operation whose actor is not the creator, and
        // it is checked before the sequence gate: two members leaving in
        // the same tick mint the same seq, so the second leave legitimately
        // arrives with seq == existing.seq rather than strictly newer. The
        // roster it produces is computed here, not trusted from the
        // operation — "actor left" means the held roster minus the actor,
        // whatever the sender claimed the rest of it was.
        if (!_isMemberLeaveOp(op, existing)) {
          _notice(
            'ignored a group update for ${op.groupId} from '
            '${op.actor.short()}: not a valid leave',
          );
          return;
        }
        record = GroupRecord(
          id: op.groupId,
          name: existing.name,
          creator: existing.creator,
          members: existing.members.difference({op.actor}),
          seq: op.seq,
          dissolved: existing.dissolved,
        );
      } else {
        if (op.seq <= existing.seq || op.seq > kMaxGroupSeq) return;
        if (op.actor != existing.creator || !_groupOpInvariantsHold(op)) {
          _notice(
            'ignored a group update for ${op.groupId} from '
            '${op.actor.short()}: only the creator manages a group',
          );
          return;
        }
        record = op.record;
      }
    } else {
      // The same adoption rule [_groupOpApplies] checks: a group this Device
      // was never in is not adopted — unless the op is the kind allowed to
      // birth or tombstone one. A leave is never adopted: its actor is not
      // the creator, so the record it would build has the wrong one. Any
      // other operation naming this Device as a member is adopted whatever
      // its kind: the first operation a Device sees may be an add, a
      // rename or a remove just as easily as the create, and refusing those
      // would lock a member out of a group it was legitimately told about.
      final selfMember = op.members.contains(self);
      final adoptable =
          op.event.kind != GroupEventKind.leave &&
          op.seq <= kMaxGroupSeq &&
          _groupOpInvariantsHold(op) &&
          (selfMember || op.event.subjects.contains(self));
      if (!adoptable) {
        _notice(
          'ignored a group update for ${op.groupId}: this Device is not '
          'a member',
        );
        return;
      }
      if (_groups.length >= _maxGroups) {
        // The cap exists so a peer cannot mint group ids until the map is
        // a memory bill — but a flat refusal also locks this Device out of
        // every *legitimate* group adopted afterwards. Records this Device
        // is not in exist only so out-of-order operations can be sorted,
        // so the oldest of those is the cheapest thing to give up.
        String? victim;
        for (final held in _groups.values) {
          if (!held.members.contains(self) &&
              (victim == null || held.seq < _groups[victim]!.seq)) {
            victim = held.id;
          }
        }
        if (victim == null) {
          _notice(
            'ignored a group update for ${op.groupId}: too many groups held',
          );
          return;
        }
        _groups.remove(victim);
        _groupOutbox.removeWhere((entry) => entry.groupId == victim);
      }
      record = op.record;
    }
    _groups[op.groupId] = record;
    _pruneGroupOutbox();
    _notify();
    unawaited(_persistHistory());
  }

  /// The most groups this Device holds at once, member or not.
  ///
  /// Records for groups this Device is not in exist only so out-of-order
  /// operations can be sorted; without a bound a peer could mint group ids
  /// until the map was a memory bill.
  static const int _maxGroups = 64;

  /// Every message in every conversation this Device has had, newest first.
  ///
  /// Two sources, and the live one wins. A Transfer this process took part in
  /// is a [_Tracked] with real state and real byte counts, so a UI draws it
  /// from there — including after it ends, which is when it is archived:
  /// settling is what turns a Transfer into history, and the record stays in
  /// both lists until the live one is pruned. A message remembered from an
  /// earlier run has no live state at all, and is drawn from the record.
  ///
  /// The two are joined on [TransferView.handle] rather than by position,
  /// because for a settled message in the current run they describe the same
  /// thing and drawing it twice would be the visible bug.
  ///
  /// Newest first, because the conversation list draws itself reversed — the
  /// newest message is at the bottom, which is where a conversation is read
  /// from.
  List<TransferView> get transfers {
    final owed = _groupOwedIndex();
    final live = <String, TransferView>{};
    for (final tracked in _transfers) {
      live[_handleOf(tracked)] = _viewOf(tracked, owed);
    }
    final covered = <String>{
      ...live.keys,
      for (final record in _history) record.handle,
      for (final message in _unsent) message.handle,
    };
    final views = <TransferView>[
      for (final record in _history)
        if (!live.containsKey(record.handle)) _viewOfRecord(record, owed),
      for (final message in _unsent) _viewOfUnsent(message),
      ...live.values,
      ..._pendingGroupViews(covered),
    ];
    views.sort(_newestFirst);
    return views;
  }

  /// How many outbox copies each queued group message still owes, indexed
  /// by `groupId + messageId`.
  ///
  /// Built once per [transfers] read rather than per view: the outbox is a
  /// list a view would otherwise rescan for every message on screen.
  Map<String, int> _groupOwedIndex() {
    if (_groupOutbox.isEmpty) return const {};
    final owed = <String, int>{};
    for (final entry in _groupOutbox) {
      final key = '${entry.groupId}\u0000${entry.messageId}';
      owed[key] = (owed[key] ?? 0) + 1;
    }
    return owed;
  }

  /// The owed count [owed] reports for a group message, or zero.
  static int _owedOf(Map<String, int> owed, String? group, String id) {
    if (group == null) return 0;
    return owed['$group\u0000$id'] ?? 0;
  }

  /// The group messages still owed to unreachable members, as one view per
  /// message rather than per member.
  ///
  /// A queued message is one message however many members have not got it —
  /// the outbox keeps a copy per member, but the conversation shows the
  /// message once, marked as still owed. [covered] is every handle the live
  /// Transfers, the history and the drafts already account for, so a message
  /// whose first copy has landed — or is in flight — is not drawn twice.
  List<TransferView> _pendingGroupViews(Set<String> covered) {
    if (_groupOutbox.isEmpty) return const [];
    final self = _local?.profile.self;
    if (self == null) return const [];
    // Grouped by (group, message id): the outbox's unit is a member's copy,
    // the conversation's unit is the message.
    final byMessage = <String, Map<String, List<GroupPendingMessage>>>{};
    for (final entry in _groupOutbox) {
      byMessage
          .putIfAbsent(entry.groupId, () => {})
          .putIfAbsent(entry.messageId, () => [])
          .add(entry);
    }
    final views = <TransferView>[];
    for (final group in byMessage.entries) {
      final record = _groups[group.key];
      // A group this Device is no longer in — removed, or the record gone —
      // owes nothing on screen; its entries are pruned on the next persist.
      if (record == null || !record.members.contains(self)) continue;
      for (final message in group.value.entries) {
        final entries = message.value;
        final handle = groupMessageHandle(group.key, self, message.key);
        if (covered.contains(handle)) continue;
        final first = entries.first;
        views.add(
          TransferView(
            id: message.key,
            direction: TransferDirection.outgoing,
            kind: first.innerKind ?? first.kind,
            peer: self,
            at: first.at,
            state: TransferState.failed,
            transferredBytes: 0,
            totalBytes: first.totalBytes,
            names: first.names,
            text: first.body,
            localPath: first.filePath,
            appOwned: first.appOwned,
            offer: null,
            send: null,
            group: group.key,
            mentions: first.mentions.toList(),
            mentionsMe: first.mentions.contains(self),
            groupQueued: true,
          ),
        );
      }
    }
    return views;
  }

  /// How many messages from [peer] the user has not read.
  ///
  /// Counted from the same list the conversation draws, so a badge and the
  /// messages under it can never disagree: whatever is in [transfers] for this
  /// peer and is incoming and newer than the watermark is exactly what a user
  /// would find by opening it. Clipboard entries are left out for the same
  /// reason the conversation list leaves them out — a mirrored clipboard is not
  /// something anybody reads.
  int unreadCount(Fingerprint peer) => unreadCountIn(peer.hex);

  /// How many messages in the conversation keyed [key] the user has not read.
  ///
  /// [key] is a peer's fingerprint hex for a direct conversation or a
  /// `g:`-prefixed id for a group — the same key [ConversationReading] and
  /// the conversation list use, so a badge and the messages under it can
  /// never disagree.
  int unreadCountIn(String key) {
    return _reading.unreadForKey(key, () sync* {
      for (final view in _conversationViews(key)) {
        yield (
          incoming: view.direction == TransferDirection.incoming,
          at: view.at,
        );
      }
    }());
  }

  /// How many unread messages every conversation holds together.
  ///
  /// The shell reads this to decide whether the taskbar icon needs a marker.
  /// Clipboard entries are excluded for the same reason they are excluded from
  /// every conversation: a mirrored clipboard is not something anybody reads.
  int get totalUnread {
    var total = 0;
    final self = _local?.profile.self;
    final keys = <String>{};
    for (final view in transfers) {
      if (view.kind == PayloadKind.clipboard) continue;
      // A group this Device is no longer in keeps its history but loses its
      // row, so its unread must not reach the badge: there is no conversation
      // left to open and clear it with.
      final groupId = view.group;
      if (groupId != null) {
        final record = _groups[groupId];
        if (record == null || self == null || !record.members.contains(self)) {
          continue;
        }
      }
      keys.add(conversationKeyOf(view));
    }
    for (final key in keys) {
      total += unreadCountIn(key);
    }
    return total;
  }

  /// Whether this Device has ever opened [peer]'s conversation.
  ///
  /// What tells "everything here is new" from "nothing new since last time",
  /// which are the two answers a first-ever launch and an ordinary one give to
  /// the same question.
  bool hasOpenedConversation(Fingerprint peer) => _reading.hasOpened(peer);

  /// Whether the conversation keyed [key] has ever been opened.
  bool hasOpenedConversationKey(String key) => _reading.hasOpenedKey(key);

  /// The conversation the user was last in, as its key, or null for none.
  ///
  /// What the Conversations surface opens with, so that arriving there is
  /// coming back to where you were rather than to a blank pane. Null on a
  /// Device that has never opened one, which is the honest answer and the one
  /// the empty-state hint is written for. The key is a peer's fingerprint hex
  /// or a `g:`-prefixed group id — see [groupConversationKey].
  String? get lastConversationKey {
    final key = _reading.lastPeer;
    if (key == null) return null;
    // A group this Device is no longer in has no row to reopen; answering
    // its key would land the user on an empty pane.
    final groupId = groupIdOfConversationKey(key);
    if (groupId != null) {
      final record = _groups[groupId];
      final self = _local?.profile.self;
      if (record == null || self == null || !record.members.contains(self)) {
        return null;
      }
    }
    return key;
  }

  /// The conversation the user was last in, when it is a direct one.
  ///
  /// Kept for callers that only ever dealt in peers; a group conversation's
  /// key is not a Fingerprint and answers null here — [lastConversationKey]
  /// is the form that covers both.
  Fingerprint? get lastConversation {
    final key = _reading.lastPeer;
    if (key == null || isGroupConversationKey(key)) return null;
    return Fingerprint(key);
  }

  /// Records that [peer]'s conversation has been read, as of now.
  ///
  /// Called when a conversation is on screen. The whole of the unread rule is
  /// in this call and the comparison it feeds: everything already there is read
  /// the moment the user is looking at it, and anything that arrives afterwards
  /// is not.
  ///
  /// Written only when the mark would actually move something — a conversation
  /// never opened before, a different one from the one opened last, or one
  /// still holding messages the watermark does not cover — and otherwise it
  /// returns before it touches the file or notifies. That has to *hold*, not
  /// merely be intended: the surface calls this from `build` through a
  /// post-frame callback, `build` runs a great many times per second, and the
  /// notification this makes is what triggers the next build. A guard that
  /// compares the new mark's time against the old one looks sufficient and is
  /// not — the clock has always moved by the next call, so every call advanced
  /// the watermark, notified and wrote, and the notification rebuilt the
  /// surface that scheduled the next call. One conversation left open on
  /// screen therefore rewrote the file once a frame, forever.
  Future<void> markConversationOpened(Fingerprint peer) =>
      markConversationKeyOpened(peer.hex);

  /// Records that the conversation keyed [key] has been read, as of now.
  ///
  /// The key form of [markConversationOpened], covering group conversations
  /// the same way — the watermark, the last-conversation pointer and the
  /// write-once-per-change rule are all keyed already.
  Future<void> markConversationKeyOpened(String key) async {
    final before = _reading.openedThroughKey(key);
    final movedLast = _reading.lastPeer != key;
    if (before != null && !movedLast && unreadCountIn(key) == 0) return;
    final now = _clock();
    _reading
      ..markOpenedKey(key, now)
      ..lastPeer = key;
    _notify();
    await _persistHistory();
  }

  /// Every remembered message in the conversation keyed [key], newest first,
  /// clipboard aside.
  ///
  /// A helper for [unreadCountIn] rather than a public accessor: the surface
  /// that draws a conversation already has [transfers], and handing out a
  /// second way to ask the same question would be a second thing to keep in
  /// step.
  Iterable<TransferView> _conversationViews(String key) => transfers.where(
    (view) =>
        conversationKeyOf(view) == key && view.kind != PayloadKind.clipboard,
  );

  /// Orders two messages the way a conversation reads.
  ///
  /// The tie-break is not decoration: `List.sort` is not stable, so two
  /// messages stamped in the same millisecond — which a resumed Transfer and
  /// the message beside it can be — would swap places from one rebuild to the
  /// next without it, and a list that reorders itself while somebody reads it
  /// is a bug whatever order the two "should" be in.
  static int _newestFirst(TransferView a, TransferView b) {
    final byTime = b.at.compareTo(a.at);
    return byTime != 0 ? byTime : b.id.compareTo(a.id);
  }

  /// Loads or mints this Device's identity and brings the layers up.
  ///
  /// Must complete before anything else is used. Idempotent.
  Future<void> start() async {
    if (_closed) throw StateError('this controller is closed');
    if (_started) return;
    _started = true;
    // Read before the profile is loaded or minted: "no profile yet" is the one
    // fact that tells a first launch from an install that has been running.
    final isNewDevice = (await _store.load()) == null;
    final local = await loadOrGenerateLocalProfile(
      _store,
      platform: _platform,
      alias: _alias,
    );
    _local = local;
    // The window is clickable from the first frame, so the close button is told
    // what to do before anything slower happens. The runner starts out hiding
    // the window — the default — and this is the answer for a user who chose
    // otherwise; see [CloseBehaviour].
    await _hostShell?.setCloseToTray(
      local.profile.closeBehaviour == CloseBehaviour.minimiseToTray,
    );
    // Read rather than remembered: the operating system holds the entry, so
    // this one call reports both what the app last wrote and what a user has
    // changed behind its back.
    _autostart = await _hostShell?.autostartEnabled() ?? false;
    // Starting with Windows is the default, but only for a Device that has
    // never been asked. The profile records whether the choice exists: a fresh
    // Device gets the default written once, an install that predates it keeps
    // exactly what it had, and either way the entry itself is still read from
    // the operating system on every launch.
    if (_hostShell != null &&
        _platform == DevicePlatform.windows &&
        local.profile.autostartPreference == null) {
      if (isNewDevice) {
        if (!_autostart) {
          await setAutostart(true);
        } else {
          local.profile.autostartPreference = true;
          await _persist();
        }
      } else {
        local.profile.autostartPreference = _autostart;
        await _persist();
      }
    }
    // The conversation is read before anything can add to it. Both the load
    // and the archive work on `_history`, and a Transfer that settled while the
    // file was still being read would be appended to a list that was about to
    // be replaced by what the file holds.
    await _loadHistory();
    final clipboard =
        ClipboardMirror(
            group: local.profile.group,
            capability: ClipboardCapability.forPlatform(_platform),
            clipboard: _systemClipboard,
            mode: _clipboardMode,
            onNotice: _notice,
          )
          // The whitelist starts as the profile has it, so a Device that restarts
          // keeps sharing with exactly the peers its user left on the list.
          ..setAllowedPeers(local.profile.clipboardPeers)
          ..start();
    _clipboard = clipboard;
    // A staged entry is something a screen renders and a user has to answer, so
    // it has to *reach* the screen rather than wait for an unrelated rebuild to
    // happen to carry it there. The mirror reports it on its own stream and not
    // through `onNotice` — it is a waiting item, not a notice — so the tick that
    // says "something moved" is wired up here. Without it the Clipboard surface
    // sits on a stale list until the user navigates away and back.
    _watch.add(clipboard.staged.listen((_) => _notify()));
    final pairing = PairingService(
      local: local,
      store: _store,
      dialTransport: pairingDialTransport,
      onNotice: _notice,
    );
    _pairing = pairing;
    _watch.add(
      pairing.changes.listen(
        _onProfileChanged,
        // Not `_notice` directly: a stream's error handler has to accept an
        // Object, and that mismatch is a run-time failure rather than a
        // compile-time one.
        onError: (Object error) =>
            _notice('automatic connection failed: $error'),
      ),
    );
    _watch.add(
      pairing.requests.listen(
        (request) => unawaited(_acceptPairingAutomatically(request)),
        onError: (Object error) => _notice('automatic pairing failed: $error'),
      ),
    );
    await _syncLayers();
    await _syncPairingListener();
    _startReconnectSweep();
    _notify();
  }

  /// Stops listening, drops every Session, and releases the layers.
  ///
  /// The injected [SystemClipboard] and [BeaconTransport] are **not** closed:
  /// this controller did not create them and does not own them.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _persistTimer?.cancel();
    _persistTimer = null;
    await _flushPersist();
    _stopReconnectSweep();
    await _teardownSessionLayer();
    await _discoveryWatch?.cancel();
    _discoveryWatch = null;
    final discovery = _discovery;
    _discovery = null;
    _discoveryKey = null;
    if (discovery != null) await discovery.close();
    for (final subscription in _watch) {
      await subscription.cancel();
    }
    _watch.clear();
    await _pairing?.close();
    await _clipboard?.close();
    if (!_incoming.isClosed) await _incoming.close();
    if (!_changes.isClosed) await _changes.close();
  }

  /// Pairs with a Device that answers automatic attempts at [host].
  ///
  /// This is the lower-level initiating half used by automatic discovery and
  /// by tests. Resolving still leaves the attempt to be confirmed by both sides;
  /// the controller performs that confirmation automatically.
  Future<PairingAttempt> pairWith({required String host, int? port}) =>
      _requirePairing().joinOpen(
        host: host,
        port: port ?? _pairingPortAt(host) ?? defaultPairingPort,
      );

  /// Opens a Session with [peer] right after a Pairing has completed.
  ///
  /// The peer brings its own Session layer up as its Pairing commits, and its
  /// beacon only re-announces the port that layer listens on on its next
  /// cycle — meanwhile this Device's own discovery has restarted to carry the
  /// new port, with an empty registry until then. So the first dial can
  /// arrive too early in two ways: nothing listening there yet, or no
  /// address known for the peer at all. A dial that fails for either reason
  /// is retried with a bound, re-resolving the target each time, rather than
  /// left to the user to click again on a race they did not cause. A Session
  /// that is already open is returned as it stands.
  Future<ManagedSession> connectAfterPairing(Fingerprint peer) async {
    if (_manager == null) await _syncLayersInTurn();
    Object? failure;
    for (var tries = 0; tries < 24; tries++) {
      final existing = _wired[peer.hex]?.session;
      if (existing != null) return existing;
      try {
        return await connect(peer);
      } on HandshakeException catch (error) {
        failure = error;
      } on SocketException catch (error) {
        failure = error;
      } on AppStateException catch (error) {
        // Discovery has not re-learnt where the peer listens yet; the next
        // announce fixes that, which is what waiting is for.
        failure = error;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    throw failure!;
  }

  /// Changes the Alias this Device announces.
  ///
  /// Costs every open Session: what a peer pins is the descriptor a Device
  /// announced, and that descriptor is fixed for the life of a [LinkManager],
  /// so a new name means a new manager and a fresh Session. The group secret is
  /// untouched, so no re-pairing is needed — peers redial and are recognised.
  Future<void> rename(String alias) async {
    final local = _requireLocal();
    final sanitised = DeviceDescriptor.sanitiseAlias(alias);
    if (local.profile.alias == sanitised) return;
    local.profile.alias = sanitised;
    await _persist();
    await _syncLayers();
    _notify();
  }

  /// Sets whether Transfers to [peer] skip the per-Transfer confirmation.
  void setFavorite(Fingerprint peer, {required bool value}) {
    _requireLocal().profile.setFavorite(peer, value: value);
    unawaited(_persist());
    _notify();
  }

  /// Sets the Remark [peer] is shown under on this Device, or clears it.
  ///
  /// A Remark is local user data — see `DeviceProfile.setRemark` — so this
  /// costs nothing on the wire: no Session is touched, no peer is told, and
  /// the change is a profile write and a repaint. A blank [remark] clears it.
  void setPeerRemark(Fingerprint peer, String? remark) {
    _requireLocal().profile.setRemark(peer, remark);
    unawaited(_persist());
    _notify();
  }

  /// The faces this Device's recent-emoji strip should draw, newest first.
  List<String> get recentEmojis =>
      _local?.profile.recentEmojis ?? const <String>[];

  /// Makes [face] the most recently used, and persists the strip.
  ///
  /// A face the picker does not know is refused by the profile; persisting
  /// here uses the same store everything else in the profile writes to, so a
  /// strip survives a restart. The notification is what lets a picker already
  /// on screen move the face to the front.
  void rememberEmoji(String face) {
    _requireLocal().profile.rememberEmoji(face);
    unawaited(_persist());
    _notify();
  }

  /// Whether [peer] is on this Device's clipboard-sharing whitelist.
  bool isClipboardPeer(Fingerprint peer) =>
      _local?.profile.isClipboardPeer(peer) ?? false;

  /// Where the user wants received files to land, or null for the platform's
  /// own default.
  ///
  /// The convention the shell reads: a chosen folder wins, and the seam's
  /// default is what "no choice" resolves to. The two are kept apart here
  /// rather than collapsed into one value so that clearing the choice goes
  /// back to the platform default instead of pinning whatever it was when the
  /// screen was last opened.
  String? get incomingDirectory => _local?.profile.incomingDirectory;

  /// Sets where received files should land, and persists it.
  ///
  /// Takes [path] as the user gave it. Nothing is created or checked here: a
  /// folder the user names may be on a drive that is not mounted yet, and a
  /// settings screen that refused to remember it would be one that cannot be
  /// set up before the drive is.
  Future<void> setIncomingDirectory(String? path) async {
    final local = _requireLocal();
    local.profile.setIncomingDirectory(path);
    await _persist();
    _notify();
  }

  /// What the window's close button does.
  CloseBehaviour get closeBehaviour =>
      _local?.profile.closeBehaviour ?? CloseBehaviour.minimiseToTray;

  /// Sets what the window's close button does, tells the host, and persists it.
  ///
  /// All three, in that order. The running window first because that is what
  /// the user is looking at; the profile second because that is what a restart
  /// reads. A setter that wrote one and not the other would leave the setting
  /// describing a window other than the one on screen — and the window is the
  /// one thing that cannot remember a choice about itself.
  Future<void> setCloseBehaviour(CloseBehaviour value) async {
    final local = _requireLocal();
    if (local.profile.closeBehaviour == value) return;
    local.profile.closeBehaviour = value;
    await _hostShell?.setCloseToTray(value == CloseBehaviour.minimiseToTray);
    await _persist();
    _notify();
  }

  /// The bubble skin for messages this Device sends, or null for the theme's
  /// own colours.
  BubbleSkin? get outgoingBubbleSkin => _local?.profile.outgoingBubbleSkin;

  /// The bubble skin for messages this Device receives, or null for the
  /// theme's own colours.
  BubbleSkin? get incomingBubbleSkin => _local?.profile.incomingBubbleSkin;

  /// Sets the bubble skin for one side of the conversation, and persists it.
  ///
  /// [outgoing] picks which side: true is what this Device sends, false what
  /// it receives. A null [skin] restores the theme's own colours. Gradient
  /// and bundled-image skins pass straight through; a *file* image skin must
  /// come through [importBubbleSkinImage] first, so that what is stored is
  /// the app's own copy rather than the picker path — this setter does not
  /// re-check that, because the profile is also where an older build's skin
  /// is read back from and refusing it there would lose the user's choice.
  Future<void> setBubbleSkin({
    required bool outgoing,
    required BubbleSkin? skin,
  }) async {
    final local = _requireLocal();
    if (outgoing) {
      if (local.profile.outgoingBubbleSkin == skin) return;
      local.profile.outgoingBubbleSkin = skin;
    } else {
      if (local.profile.incomingBubbleSkin == skin) return;
      local.profile.incomingBubbleSkin = skin;
    }
    await _persist();
    _notify();
  }

  /// Copies [sourcePath] — a picture the user just picked — into this
  /// Device's bubble-skin directory and answers the stored path, or null
  /// when there is nowhere to put it or the copy failed.
  ///
  /// The copy is the whole point: a picker answer is a path into somebody
  /// else's directory (on Android, often a `content://` URI surfaced as a
  /// cache file the OS may purge at any time), and a skin that silently
  /// reverts because its picture moved is worse than one that was never
  /// offered. What the profile stores is the copy's path, which this Device
  /// owns.
  Future<String?> importBubbleSkinImage(String sourcePath) async {
    final directory = _bubbleSkinDirectory;
    if (directory == null) return null;
    final source = File(sourcePath);
    if (!source.existsSync()) return null;
    try {
      await Directory(directory).create(recursive: true);
      // A timestamp-plus-random name: two picks in the same second must not
      // overwrite each other, and a name the user can recognise in the
      // directory is a name that reads like a cache entry — which it is.
      final stamp = _clock().millisecondsSinceEpoch;
      final suffix = _unsentIds.nextInt(1 << 32).toRadixString(16);
      final extension = _extensionOf(sourcePath);
      final target = '$directory/skin-$stamp-$suffix$extension';
      await source.copy(target);
      return target;
    } on Object {
      return null;
    }
  }

  /// The file extension [path] ends with, dot included, lower-cased — or the
  /// empty string when it has none. The copy keeps the picked format because
  /// the decoder reads it back by the same bytes.
  static String _extensionOf(String path) {
    final dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return '';
    return path.substring(dot).toLowerCase();
  }

  /// How often this Device asks GitHub whether a newer build has been
  /// published.
  UpdateCheckInterval get updateCheckInterval =>
      _local?.profile.updateCheckInterval ?? UpdateCheckInterval.hourly;

  /// Sets how often the update question is asked, and persists it.
  Future<void> setUpdateCheckInterval(UpdateCheckInterval value) async {
    final local = _requireLocal();
    if (local.profile.updateCheckInterval == value) return;
    local.profile.updateCheckInterval = value;
    await _persist();
    _notify();
  }

  /// Whether the screenshot feature is switched on.
  ///
  /// Read from the profile rather than remembered: the answer has to survive
  /// restarts because what it gates — a global hotkey and a screen-capture
  /// overlay — is exactly the kind of thing a user turns off and expects to
  /// stay off. See [DeviceProfile.screenshotEnabled] for what "off" leaves
  /// running.
  bool get screenshotEnabled => _local?.profile.screenshotEnabled ?? false;

  /// Switches the screenshot feature on or off, and persists it.
  ///
  /// 所有 `saveLocalProfile` 落盘统一经过这一把实例级串行锁：
  /// 无锁 `_persist` 若在改键/回滚写盘前已用旧 profile 快照排队，晚到的
  /// 旧快照会把磁盘重新写回新键 B（尤其回滚内存 A 不写盘时），造成重启后
  /// 内存/磁盘/原生热键撕裂。统一走 [_profileSaveLock] 保证磁盘写入顺序
  /// 与内存变更顺序一致。非可重入：锁内不得再调用任何同样获取本锁的方法。
  final AsyncMutex _profileSaveLock = AsyncMutex();

  Future<T> _serializedScreenshotSave<T>(Future<T> Function() body) =>
      _profileSaveLock.run(body);

  /// 原生正式注册新键失败后的兜底恢复：把内存中的截图快捷键恢复为旧键，
  /// 随后在当前锁内**重试一次写盘**，使磁盘也回到旧键。
  ///
  /// 若这一次重试写盘仍然失败，内存仍保持旧键 A 并 rethrow（调用方负责
  /// 恢复原生旧键并如实提示磁盘未写回、重启后可能回到 B），避免通用
  /// `setScreenshotHotkey` 失败回滚把内存退回新键 B。
  Future<void> restoreInMemoryScreenshotHotkey(String accelerator) {
    return _serializedScreenshotSave(() async {
      final local = _requireLocal();
      local.profile.screenshotHotkey = accelerator;
      _notify();
      try {
        await saveLocalProfile(local, _store);
      } on Object {
        // 保持内存为旧键 A（不退回 previous 的 B），但如实抛出写盘错误。
        rethrow;
      }
    });
  }

  Future<void> setScreenshotEnabled(bool value) {
    return _serializedScreenshotSave(() async {
      final local = _requireLocal();
      if (local.profile.screenshotEnabled == value) return;
      final previous = local.profile.screenshotEnabled;
      try {
        local.profile.screenshotEnabled = value;
        await saveLocalProfile(local, _store);
      } on Object {
        local.profile.screenshotEnabled = previous;
        // Re-notify so hosts re-sync the system hotkey to the restored value
        // in case a listener already synced the transient value.
        _notify();
        rethrow;
      }
      _notify();
    });
  }

  /// The accelerator that summons the capture overlay.
  String get screenshotHotkey =>
      _local?.profile.screenshotHotkey ?? defaultScreenshotHotkey;

  /// Sets the capture hotkey, and persists it.
  ///
  /// [accelerator] must satisfy [isScreenshotHotkey]; anything else is
  /// refused here rather than at registration time, where a failure would
  /// look like the feature simply not working. The running registration is
  /// re-synced by the host that owns it — the controller only remembers the
  /// choice.
  Future<void> setScreenshotHotkey(String accelerator) {
    final normalized = normalizeCaptureHotkey(accelerator);
    if (normalized == null ||
        normalized != accelerator ||
        !isScreenshotHotkey(normalized)) {
      return Future<void>.error(
        ArgumentError.value(accelerator, 'accelerator'),
      );
    }
    return _serializedScreenshotSave(() async {
      final local = _requireLocal();
      if (local.profile.screenshotHotkey == normalized) return;
      final previous = local.profile.screenshotHotkey;
      try {
        local.profile.screenshotHotkey = normalized;
        await saveLocalProfile(local, _store);
      } on Object {
        // 写盘失败必须回滚内存值并保持抛错，调用方据此把系统热键也回滚到
        // 原绑定，保证「内存、磁盘、系统注册、界面显示」四者一致。
        local.profile.screenshotHotkey = previous;
        _notify();
        rethrow;
      }
      _notify();
    });
  }

  /// The key bindings inside the capture overlay, by [CaptureAction].
  ///
  /// Read from the profile like the summon hotkey: what the settings page
  /// edits is what the next capture honours, because the overlay receives
  /// the bindings through its launch arguments rather than a live link.
  Map<CaptureAction, String> get screenshotCaptureKeys =>
      _local?.profile.captureKeys ?? defaultCaptureKeys;

  /// The same bindings in wire form — action name to accelerator — which is
  /// what [ScreenshotWindowArgs] carries into the capture window.
  Map<String, String> get screenshotCaptureKeyWire => {
    for (final action in CaptureAction.values)
      action.wireName:
          _local?.profile.captureKey(action) ?? defaultCaptureKey(action),
  };

  /// Sets one overlay binding, and persists it.
  ///
  /// [accelerator] must satisfy [isCaptureHotkey] and must not collide with
  /// another action's binding or with [screenshotHotkey] — a key that is
  /// both the summon chord and an in-overlay action would re-open the
  /// overlay on every press. The profile enforces the action collisions;
  /// the hotkey check lives here because only the controller sees both.
  Future<void> setScreenshotCaptureKey(
    CaptureAction action,
    String accelerator,
  ) {
    final normalized = normalizeCaptureHotkey(accelerator);
    if (normalized == null || !isAllowedOverlayHotkey(normalized)) {
      return Future<void>.error(
        ArgumentError.value(accelerator, 'accelerator'),
      );
    }
    return _serializedScreenshotSave(() async {
      final local = _requireLocal();
      final hotkey = normalizeCaptureHotkey(screenshotHotkey);
      if (normalized == hotkey) {
        throw ArgumentError.value(
          accelerator,
          'accelerator',
          'equals the global hotkey',
        );
      }
      if (local.profile.captureKey(action) == normalized) return;
      final previous = local.profile.captureKey(action);
      local.profile.setCaptureKey(action, normalized);
      try {
        await saveLocalProfile(local, _store);
      } on Object {
        local.profile.setCaptureKey(action, previous);
        _notify();
        rethrow;
      }
      _notify();
    });
  }

  /// Whether this app starts with the system.
  bool get autostartEnabled => _autostart;

  /// Turns starting with the system on or off.
  ///
  /// The operating system holds the entry, and a second copy of *that* fact
  /// could only disagree with it — but the profile does record that the choice
  /// has been made ([DeviceProfile.autostartPreference]), because the default
  /// may only apply once. What ends up in [_autostart] is read off the host
  /// *after* the change, so the switch reports what will happen rather than
  /// what was asked for — a write that failed and a user who removed the entry
  /// by hand both show up as the truth, which is what a switch with nothing
  /// behind it cannot do.
  Future<void> setAutostart(bool value) async {
    final shell = _hostShell;
    if (shell == null) return;
    final local = _requireLocal();
    await shell.setAutostart(value);
    final real = await shell.autostartEnabled();
    // Recorded even when the write did not take: what was asked for is a fact
    // about the user, and it is what stops the default from applying again.
    local.profile.autostartPreference = value;
    await _persist();
    if (real == _autostart) return;
    _autostart = real;
    _notify();
  }

  /// Whether the startup firewall offer has been settled.
  ///
  /// See [DeviceProfile.firewallCheckDone]: the offer is once per install,
  /// and this is the persisted record of that. The shell asks before it
  /// probes, so a Device that already answered never pays for the check.
  bool get firewallCheckDone => _local?.profile.firewallCheckDone ?? false;

  /// Records that the startup firewall offer has run its course.
  ///
  /// Called for every settled outcome — ports open, the question not
  /// applicable, or the user answering the dialog either way — and *not*
  /// called when the probe could not answer, so an unanswerable check is
  /// retried on the next launch rather than silently never offered.
  Future<void> markFirewallCheckDone() async {
    final local = _requireLocal();
    if (local.profile.firewallCheckDone) return;
    local.profile.firewallCheckDone = true;
    await _persist();
  }

  /// Sets whether [peer] may share the clipboard with this Device, and
  /// persists it.
  ///
  /// The whitelist is the user's per-device consent, kept in the profile and
  /// mirrored into the running [ClipboardMirror] here: the profile is what a
  /// restart reads, the mirror is what the running traffic consults, and a
  /// setter that updated one and not the other would make the switch lie
  /// about itself until the next restart.
  void setClipboardPeer(Fingerprint peer, {required bool value}) {
    final local = _requireLocal();
    if (local.profile.isClipboardPeer(peer) == value) return;
    local.profile.setClipboardPeer(peer, value: value);
    _mirror.setAllowedPeers(local.profile.clipboardPeers);
    unawaited(_persist());
    _notify();
  }

  /// Opens a Session with [peer] at the address Discovery last saw it at.
  ///
  /// Throws [AppStateException] when nothing is known about where to dial, when
  /// this Device is not paired, and when a Session is already open; throws
  /// [HandshakeException] when the dial fails.
  Future<ManagedSession> connect(Fingerprint peer) async {
    if (_wired.containsKey(peer.hex)) {
      throw AppStateException(AppRefusal.sessionAlreadyOpen, peer.short());
    }
    final manager = _requireManager();
    final target = _dialTargetFor(peer);
    if (target == null) {
      throw AppStateException(AppRefusal.peerAddressUnknown, peer.short());
    }
    return manager.connect(
      target.address,
      target.port,
      expectedFingerprint: peer,
    );
  }

  /// Opens a Session with whatever Device answers at [address]:[port].
  ///
  /// This is the Manual Address path: the user typed where to look, so nothing
  /// was discovered and there is no Fingerprint to pin. The handshake still
  /// holds — a peer has to prove it knows the Pairing Secret, so a stranger on
  /// that address is refused rather than admitted — and what is given up is
  /// only the narrower guarantee that the Device answering a *known* address is
  /// the one expected there.
  ///
  /// [port] defaults to [defaultSessionPort], which is where a Device with the
  /// standard configuration listens. Throws [AppStateException] when this
  /// Device is unpaired, when no address was given, or when the port is not a
  /// port; throws [HandshakeException] when the dial fails or the peer cannot
  /// prove it belongs in the group.
  Future<ManagedSession> connectTo({required String address, int? port}) async {
    final manager = _requireManager();
    final host = address.trim();
    if (host.isEmpty) {
      throw const AppStateException(AppRefusal.noAddressGiven);
    }
    final target = port ?? defaultSessionPort;
    if (target <= 0 || target > 65535) {
      throw AppStateException(AppRefusal.portNotAPort, '$target');
    }
    return manager.connect(host, target);
  }

  /// Connects to the Device at [address], pairing first when needed.
  ///
  /// This is the Conversations manual-IP path: the user typed where to look,
  /// so the first step is a unicast Discovery probe rather than a blind dial.
  /// The probe is still unauthenticated — it only learns which Fingerprint and
  /// ports the Device claims — and the trust decision stays where it always
  /// was: a Device already in the Owner Group is pinned by Fingerprint for the
  /// Session dial, and a Device outside it has to complete the same
  /// cryptographic Pairing as one found by broadcast.
  ///
  /// Throws [AppStateException] for a blank or non-IP [address], and when no
  /// Device answers the probe; throws [HandshakeException] when the dial or
  /// Pairing fails.
  Future<ManagedSession> connectByAddress({required String address}) async {
    final host = address.trim();
    final ip = InternetAddress.tryParse(host);
    if (host.isEmpty || ip == null) {
      throw const AppStateException(AppRefusal.invalidAddress);
    }
    final peer = _peerAtAddress(host) ?? await _probeAddress(host);
    if (peer == null) {
      throw AppStateException(AppRefusal.deviceNotReachable, host);
    }
    _rememberDiscovered(peer);
    final existing = _wired[peer.fingerprint.hex]?.session;
    if (existing != null) return existing;

    final local = _local;
    final canSession =
        local != null &&
        local.hasGroupSecret &&
        local.profile.group.contains(peer.fingerprint) &&
        peer.sessionPort != null;
    if (canSession) {
      if (_manager == null) await _syncLayersInTurn();
      return _requireManager().connect(
        host,
        peer.sessionPort!,
        expectedFingerprint: peer.fingerprint,
      );
    }
    if (peer.pairingPort == null) {
      throw AppStateException(AppRefusal.deviceNotReachable, host);
    }

    final attempt = await pairWith(host: host, port: peer.pairingPort);
    if (attempt.peer.fingerprint != peer.fingerprint) {
      await attempt.cancel();
      throw const PairingException(
        'the Device that answered the probe is not the one that paired',
      );
    }
    await _confirmPairing(attempt);
    return connectAfterPairing(attempt.peer.fingerprint);
  }

  /// Sends [text] to a peer as a Transfer.
  Future<OutgoingTransfer> sendText(String text, {Fingerprint? to}) async {
    final target = _target(to);
    final transfer = await target.engine.sendText(text);
    _track(transfer, target.peer);
    return transfer;
  }

  /// Sends [face] to a peer as an emoji Transfer.
  Future<OutgoingTransfer> sendEmoji(String face, {Fingerprint? to}) async {
    final target = _target(to);
    final transfer = await target.engine.sendEmoji(face);
    _track(transfer, target.peer);
    return transfer;
  }

  /// Sends [file]'s contents to a peer as a Transfer.
  Future<OutgoingTransfer> sendFile(File file, {Fingerprint? to}) async {
    // Resolved before the file is opened, so a call that cannot be sent never
    // takes a handle it will not hand over.
    final target = _target(to);
    final source = await FileByteSource.open(file);
    final OutgoingTransfer transfer;
    try {
      transfer = await target.engine.sendFiles([
        OutgoingItem(name: fileNameOf(file.path), source: source),
      ]);
    } on Object {
      // The engine takes ownership of a source only once the Transfer exists;
      // one that failed to be offered would otherwise leak its file handle.
      await source.close();
      rethrow;
    }
    // Recorded straight away, the way a sent image is: this file is the user's
    // own and already whole on disk, so there is nothing to wait for, and it is
    // what a "show me where this is" action resolves to.
    _track(transfer, target.peer, localPath: file.path);
    return transfer;
  }

  /// Sends [file] to a peer as an image message.
  ///
  /// The bytes take the same road as [sendFile] — a digest, a sink, a
  /// verification — and only the kind on the offer differs, so that the far
  /// side draws the picture rather than naming a file. There is no thumbnail
  /// or downscale here: re-encoding a photograph to save bandwidth would
  /// change the bytes the sender chose to send, and a transfer tool that
  /// silently altered its payload would be lying about its digest.
  Future<OutgoingTransfer> sendImage(File file, {Fingerprint? to}) async {
    final target = _target(to);
    final source = await FileByteSource.open(file);
    final OutgoingTransfer transfer;
    try {
      transfer = await target.engine.sendImages([
        OutgoingItem(name: fileNameOf(file.path), source: source),
      ]);
    } on Object {
      await source.close();
      rethrow;
    }
    // Recorded as the tracked Transfer's path straight away, unlike a received
    // image: this file is the user's own and already whole on disk, so there is
    // nothing to wait for.
    _track(transfer, target.peer, localPath: file.path);
    return transfer;
  }

  /// Sends [file] to a peer as an image message, recording that the bytes
  /// live in a temporary file this application created.
  ///
  /// The paste path is the one file the app may take away again: deleting a
  /// conversation must never touch a picture the user chose or received, and
  /// the only way to tell the two apart later is to say so now. Absolutely
  /// nothing else about the send differs from [sendImage].
  Future<OutgoingTransfer> sendAppOwnedImage(
    File file, {
    Fingerprint? to,
  }) async {
    final target = _target(to);
    final source = await FileByteSource.open(file);
    final OutgoingTransfer transfer;
    try {
      transfer = await target.engine.sendImages([
        OutgoingItem(name: fileNameOf(file.path), source: source),
      ]);
    } on Object {
      await source.close();
      rethrow;
    }
    _track(transfer, target.peer, localPath: file.path, appOwned: true);
    return transfer;
  }

  /// Sends [items] to a peer as one Transfer.
  Future<OutgoingTransfer> sendFiles(
    List<OutgoingItem> items, {
    Fingerprint? to,
  }) async {
    final target = _target(to);
    final transfer = await target.engine.sendFiles(items);
    _track(transfer, target.peer);
    return transfer;
  }

  /// Keeps a message the peer could not be sent, as a draft owed to them.
  ///
  /// Called by the surface that tried to send and was refused with
  /// [AppRefusal.noSessionOpen] or [AppRefusal.noPeerConnected] — the two
  /// answers "there is no Session to carry this" comes back as. The words
  /// are kept exactly as they would have been offered: the conversation
  /// draws the draft with a resend marker, [_flushUnsent] delivers it when
  /// a Session opens and [resendMessage] when the user taps 重发, and the
  /// conversation file keeps it across a restart.
  ///
  /// [kind] is what the message carries: [PayloadKind.text] or
  /// [PayloadKind.emoji] with [text] as the body, [PayloadKind.file] or
  /// [PayloadKind.image] with [file] as the source. [appOwned] marks the
  /// one file this app may take away again — the temporary image a paste
  /// writes — so that deleting the draft can delete it without ever
  /// guessing which paths are safe. Clipboard content is refused outright:
  /// mirroring has no composer and no send to fail.
  Future<void> queueUnsentMessage({
    required Fingerprint peer,
    required PayloadKind kind,
    String? text,
    File? file,
    bool appOwned = false,
  }) async {
    final carriesFile = kind == PayloadKind.file || kind == PayloadKind.image;
    if (kind == PayloadKind.clipboard ||
        kind == PayloadKind.group ||
        kind == PayloadKind.groupCtl ||
        (carriesFile ? file == null : text == null || text.isEmpty)) {
      throw ArgumentError.value(
        kind,
        'kind',
        'an unsent message needs a body or a file, and never clipboard content',
      );
    }
    final message = UnsentMessage(
      peer: peer,
      id: _newUnsentId(),
      kind: kind,
      at: _clock(),
      names: carriesFile ? [fileNameOf(file!.path)] : [kind.wireName],
      totalBytes: carriesFile
          ? await file!.length()
          : utf8.encode(text!).length,
      text: carriesFile ? null : text,
      localPath: carriesFile ? file!.path : null,
      appOwned: appOwned,
    );
    _insertUnsent(message);
    // Bounded the way the history is: a draft list that grows without limit
    // is a file that eventually costs more to keep than it is worth.
    if (_unsent.length > maxRememberedMessages) {
      _unsent.removeRange(0, _unsent.length - maxRememberedMessages);
    }
    _notify();
    await _persistHistory();
  }

  /// Puts [message] in written order.
  ///
  /// The list is kept in [UnsentMessage.at] order — the order the messages
  /// were sent in — because that is the order [_flushUnsent] delivers them
  /// in. A draft stamped in the same tick as the ones already owed goes
  /// behind them, the way it was queued. A resend that fails does not come
  /// through here: it returns to the slot it left, because a retry is not
  /// a re-write and has an older claim on the order than anything queued
  /// since.
  void _insertUnsent(UnsentMessage message) {
    var index = _unsent.length;
    for (var i = 0; i < _unsent.length; i++) {
      if (_unsent[i].at.isAfter(message.at)) {
        index = i;
        break;
      }
    }
    _unsent.insert(index, message);
  }

  /// Sends a queued draft again, this time as a real Transfer.
  ///
  /// This is the manual road: [_flushUnsent] normally carries a draft out
  /// the moment a Session opens, so a tap here is for what the automatic
  /// pass could not deliver — a file that has since been restored, a send
  /// the Session broke halfway through.
  ///
  /// The draft leaves the unsent list before the send is attempted. A send
  /// that succeeds replaces it with an ordinary outgoing Transfer — a new
  /// message at the newest end of the conversation, not the draft's old
  /// place, because the draft's id named the attempt and the Transfer's
  /// names the delivery. A send that fails for *any* reason — the peer is
  /// still offline, the file has been moved — puts the draft back where it
  /// was written, so nothing the user wrote is silently lost, and the
  /// failure is rethrown for the caller to say out loud.
  ///
  /// A draft that is no longer queued is not an error: the flush or an
  /// earlier resend already carried it, or it was deleted, and in both
  /// cases there is nothing left to send. The view a stale bubble still
  /// holds must not turn that into a failure the user never caused.
  Future<void> resendMessage(TransferView view) async {
    if (!view.unsent) {
      throw StateError('only an unsent message can be resent');
    }
    final handle = view.handle;
    return _inSendTurn(view.peer, () async {
      final index = _unsent.indexWhere((message) => message.handle == handle);
      if (index < 0) return;
      final message = _unsent.removeAt(index);
      _notify();
      try {
        await _deliverUnsent(message);
      } on Object {
        // Back to the slot it left: the list is in written order, and a
        // retry is not a re-write — appending would let it pass the older
        // drafts the flush delivers first. The clamp covers drafts deleted
        // or queued while the send was in flight.
        _unsent.insert(index.clamp(0, _unsent.length), message);
        _notify();
        await _persistHistory();
        rethrow;
      }
      await _persistHistory();
    });
  }

  /// Runs [send] after the sends already queued for [peer] have finished.
  ///
  /// The chain's own link never carries a failure forward — one refused
  /// send must not poison every send queued behind it — so what the next
  /// turn queues behind is a settled copy, while the caller gets [send]'s
  /// own result, errors included.
  Future<void> _inSendTurn(Fingerprint peer, Future<void> Function() send) {
    final key = peer.hex;
    final previous = _sendTurns[key] ?? Future<void>.value();
    final turn = previous.then((_) => send());
    final settled = turn.catchError((Object _) {});
    _sendTurns[key] = settled;
    unawaited(
      settled.whenComplete(() {
        if (identical(_sendTurns[key], settled)) _sendTurns.remove(key);
      }),
    );
    return turn;
  }

  /// Delivers every draft owed to [peer], oldest first, now that a Session
  /// exists to carry them.
  ///
  /// This is [resendMessage] taken without the tap, and it runs on every
  /// road that opens a Session — the sweep's redial, a pairing that just
  /// committed, a connect by hand — because they all end in the same
  /// adoption. A draft that still cannot go — its file has moved, the
  /// Session died mid-pass — stays queued exactly as a failed resend
  /// leaves it: for the next Session, or for the next tap.
  void _flushUnsent(Fingerprint peer) {
    unawaited(
      _inSendTurn(peer, () async {
        var delivered = false;
        for (final message in List.of(_unsent)) {
          if (message.peer != peer) continue;
          // The pass walks a snapshot, but a draft can still leave the list
          // while an earlier one is in flight — deleted by hand, or taken
          // by a resend that won the turn. One no longer queued is not
          // owed a send.
          if (!_unsent.contains(message)) continue;
          try {
            await _deliverUnsent(message);
          } on Object {
            continue;
          }
          _unsent.removeWhere((queued) => queued.handle == message.handle);
          // Each removal is told at once: a Transfer's own updates notify
          // eventually, but a file offer can wait on the peer's answer for
          // as long as the user takes, and the draft must not keep wearing
          // its marker that whole time.
          _notify();
          delivered = true;
        }
        if (delivered) {
          _notify();
          await _persistHistory();
        }
      }).catchError((Object error) {
        // Reaching here means the pass itself broke rather than a draft:
        // whatever was not delivered is still queued for the next Session.
        _notice(
          'the messages queued for ${peer.short()} could not be sent: '
          '$error',
        );
      }),
    );
  }

  /// The send a draft is owed, through the same doors a fresh send takes.
  Future<void> _deliverUnsent(UnsentMessage message) async {
    switch (message.kind) {
      case PayloadKind.text:
        await sendText(message.text!, to: message.peer);
      case PayloadKind.emoji:
        await sendEmoji(message.text!, to: message.peer);
      case PayloadKind.file:
        await sendFile(File(message.localPath!), to: message.peer);
      case PayloadKind.image:
        final file = File(message.localPath!);
        if (message.appOwned) {
          await sendAppOwnedImage(file, to: message.peer);
        } else {
          await sendImage(file, to: message.peer);
        }
      case PayloadKind.clipboard:
        // Refused at the door and at the decoder both; reaching here is a
        // bug, and a loud one.
        throw StateError('clipboard content is never queued');
      case PayloadKind.group || PayloadKind.groupCtl:
        // Same reasoning as clipboard: group messages queue in the group
        // outbox, never in the direct drafts.
        throw StateError('group content is never a draft');
    }
  }

  /// Sends [view]'s content to [to] as a new message of its own kind.
  ///
  /// This is forwarding: the message stays in its own conversation and a copy
  /// of what it carries goes out under a new Transfer — the same doors a
  /// fresh send takes, so a forwarded text is a text, a forwarded picture is
  /// still drawn as a picture on the far side, and a pasted image keeps its
  /// app-owned mark so deleting it can still take the temporary file away.
  ///
  /// What may be forwarded is decided by [TransferView.canForward]; a caller
  /// that skipped the check fails loudly here rather than quietly sending
  /// nothing. A file whose path has gone missing since is refused with
  /// [AppRefusal.localFileMissing] before anything is offered — queueing a
  /// draft for bytes that are not there would only move the failure to the
  /// resend.
  ///
  /// A peer with no Session does not refuse the forward: the content is kept
  /// as an unsent draft owed to [to], exactly as a message typed while they
  /// were away would be (see [queueUnsentMessage]).
  Future<void> forwardMessage(
    TransferView view, {
    required Fingerprint to,
  }) async {
    if (!view.canForward) {
      throw StateError('this message cannot be forwarded');
    }
    final path = view.localPath;
    if (path != null && !File(path).existsSync()) {
      throw AppStateException(
        AppRefusal.localFileMissing,
        view.names.isEmpty ? path : view.names.first,
      );
    }
    try {
      await _deliverForwarded(view, to);
    } on AppStateException catch (error) {
      if (error.refusal != AppRefusal.noSessionOpen &&
          error.refusal != AppRefusal.noPeerConnected) {
        rethrow;
      }
      await _queueForwarded(view, to);
    }
  }

  /// Forwards each message in [views] to [to], one Transfer per message, in
  /// the order given.
  ///
  /// Every message is attempted even when an earlier one fails: a forwarded
  /// batch is a list of independent sends, and one file that has been moved
  /// since must not take the rest of the selection down with it. Returns how
  /// many could not be sent; the rest are already on their way, or queued as
  /// drafts for a peer that is away.
  Future<int> forwardMessages(
    List<TransferView> views, {
    required Fingerprint to,
  }) async {
    var failed = 0;
    for (final view in views) {
      try {
        await forwardMessage(view, to: to);
      } on Object {
        failed += 1;
      }
    }
    return failed;
  }

  /// The send a forward is, through the same doors a fresh send takes.
  Future<void> _deliverForwarded(TransferView view, Fingerprint to) async {
    switch (view.kind) {
      case PayloadKind.text:
        await sendText(view.text!, to: to);
      case PayloadKind.emoji:
        await sendEmoji(view.text!, to: to);
      case PayloadKind.file:
        await sendFile(File(view.localPath!), to: to);
      case PayloadKind.image:
        final file = File(view.localPath!);
        if (view.appOwned) {
          await sendAppOwnedImage(file, to: to);
        } else {
          await sendImage(file, to: to);
        }
      case PayloadKind.clipboard:
        // Mirrored content is never a message and never forwarded; reaching
        // here is a bug, and a loud one.
        throw StateError('clipboard content is never forwarded');
      case PayloadKind.group || PayloadKind.groupCtl:
        // A group message is not forwardable as a whole — see
        // [TransferView.canForward]; reaching here is a bug.
        throw StateError('group content is never forwarded');
    }
  }

  /// The draft a forward is owed when [to] has no Session to carry it.
  Future<void> _queueForwarded(TransferView view, Fingerprint to) {
    final path = view.localPath;
    return queueUnsentMessage(
      peer: to,
      kind: view.kind,
      text: view.text,
      file: path == null ? null : File(path),
      appOwned: view.appOwned,
    );
  }

  /// A draft id, minted the way a Transfer id is.
  String _newUnsentId() {
    final bytes = Uint8List(12);
    for (var index = 0; index < bytes.length; index++) {
      bytes[index] = _unsentIds.nextInt(256);
    }
    return toHex(bytes);
  }

  /// Sends every file under [directory] to a peer as one Transfer.
  ///
  /// The tree travels inside the items' names — `folder/sub/file.txt` — which
  /// is the convention [incomingLandingFor] reads back on the far side, so the
  /// whole folder is one offer, one answer and one landing. Empty folders and
  /// links produce no items: see [listFolderForSend] for what the walk keeps.
  ///
  /// The listing's counts are checked against [TransferLimits.defaults] before
  /// a single byte is hashed — the same limits the receiver will enforce, so a
  /// folder that cannot be sent is refused here rather than after the hashing
  /// pass that reading every file costs.
  Future<OutgoingTransfer> sendFolder(
    Directory directory, {
    Fingerprint? to,
  }) async {
    final target = _target(to);
    final listing = await listFolderForSend(directory);
    if (listing.entries.isEmpty) {
      throw AppStateException(AppRefusal.emptyFolder, listing.rootName);
    }
    const limits = TransferLimits.defaults;
    if (listing.entries.length > limits.maxItems) {
      throw AppStateException(
        AppRefusal.tooManyFiles,
        '${listing.entries.length}',
      );
    }
    if (listing.totalBytes > limits.maxTotalBytes) {
      throw AppStateException(AppRefusal.filesTooLarge);
    }
    final items = <OutgoingItem>[];
    for (final entry in listing.entries) {
      if (entry.size > limits.maxItemBytes) {
        throw AppStateException(AppRefusal.fileTooLarge, entry.relativePath);
      }
      items.add(
        OutgoingItem(
          name: '${listing.rootName}/${entry.relativePath}',
          // A source that opens its handle per read, not per item: a folder
          // can name thousands of them, and a held handle would lock every
          // file for as long as the Offer sat unanswered.
          source: await ChunkedFileByteSource.open(entry.file),
          // The relative path is '/'-separated by construction — see
          // [listFolderForSend] — which is the convention the receiver's
          // [incomingLandingFor] reads back into directories.
        ),
      );
    }
    final transfer = await target.engine.sendFiles(items);
    _track(transfer, target.peer, localPath: directory.path);
    return transfer;
  }

  /// Accepts everything [transfer] offers, writing file bytes under [directory].
  ///
  /// The bytes are written to a staging name this Device makes up and only
  /// renamed to the peer's name once every byte has been verified — see
  /// [stagingPathFor] for what that buys. The final name is decided at that
  /// moment by [incomingPathFor], so a name that would collide with an existing
  /// file is numbered rather than overwritten.
  ///
  /// This is the answer a *file* is given, and it is also how the controller
  /// files an image it accepts on arrival — the same road, reached with the
  /// folder already decided (see [_acceptIntoDefault]). Text never arrives here:
  /// the controller accepts it on arrival and it is never awaiting a decision by
  /// the time a UI could call this, so passing one throws
  /// [AppRefusal.offerAlreadyAnswered].
  Future<void> acceptInto(
    IncomingTransfer transfer,
    Directory directory,
  ) async {
    if (!transfer.isDecidable) {
      throw const AppStateException(AppRefusal.offerAlreadyAnswered);
    }
    final sinks = <String, PayloadSink>{};
    final landings = <_Landing>[];
    var accepted = false;
    try {
      for (final item in transfer.items) {
        // Only an item with a digest carries a byte stream to write; a text or
        // clipboard item arrives inline and takes no sink.
        if (!item.hasDigest) continue;
        // A name with '/' is a path inside the folder being sent — the
        // convention [incomingLandingFor] keeps inside [directory]. Its
        // directories are created now because the staging file has to sit
        // inside them: a rename only works within one volume, and the staged
        // name is the final name's neighbour by definition.
        final landing = incomingLandingFor(directory, item.name);
        await landing.directory.create(recursive: true);
        final staged = stagingPathFor(landing.directory, landing.name);
        final sink = await FilePayloadSink.open(staged);
        sinks[item.id] = sink;
        landings.add(
          _Landing(
            sink: sink,
            staged: staged,
            directory: landing.directory,
            name: landing.name,
          ),
        );
      }
      await transfer.accept(
        itemIds: [for (final item in transfer.items) item.id],
        sinks: sinks,
      );
      accepted = true;
    } finally {
      if (!accepted) await _abandonLandings(landings, directory);
    }
    // `accept` returns once the answer is on the wire, not once the bytes are —
    // those are still to cross, and a path recorded here would name a file that
    // is empty or half written. A UI that drew from it would try to decode a
    // picture that is not there yet, fail, and have nothing to re-trigger the
    // decode when the bytes finally landed. So the path is held back until the
    // digests verify — the same standard [_Tracked]'s own doc sets — and
    // recorded then. It is kept for the first landed item because that is what
    // an image message carries; a multi-file offer leaves this null and keeps
    // its names.
    //
    // A Transfer that never completes reports no path and leaves nothing
    // behind: what it staged is deleted, because a file that never arrived
    // should not be found later under a name that says it did.
    if (landings.isNotEmpty) {
      unawaited(
        transfer.outcome.then((outcome) async {
          if (outcome is TransferCompleted) {
            final landed = await _publishLandings(landings, directory);
            if (landed != null) _recordLocalPath(transfer, landed);
          } else {
            await _abandonLandings(landings, directory);
          }
          _notify();
        }),
      );
    }
    _notify();
  }

  /// Moves [landings] out of their staging names and into the names they keep.
  ///
  /// Answers the first one's path — the one an image message carries — or null
  /// when none of them could be moved. [root] is the folder the offer was
  /// accepted into, which bounds how far the emptied-directory sweep may look.
  Future<String?> _publishLandings(
    List<_Landing> landings,
    Directory root,
  ) async {
    String? first;
    for (final landing in landings) {
      // A rename needs the handle gone, and awaiting the close is what makes
      // sure of it — a Transfer closes its sinks as it settles, but that runs
      // alongside this and may not have finished.
      await landing.sink.close();
      try {
        final finalPath = incomingPathFor(landing.directory, landing.name);
        await landing.staged.rename(finalPath.path);
        first ??= finalPath.path;
      } on Object catch (error) {
        // A file that could not be given its name cannot be kept under a name
        // nobody chose either, and leaving it behind would be the litter this
        // arrangement exists to remove. The Transfer has already ended, so all
        // that is left to do is not litter.
        _notice(
          'could not rename received file from ${landing.staged.path} '
          'to its final name in ${landing.directory.path}: $error',
        );
        await _discardStaged(landing.staged);
      }
    }
    await _pruneEmptiedDirectories(root, landings);
    return first;
  }

  /// Closes and deletes everything [landings] staged.
  ///
  /// [root] bounds the emptied-directory sweep the same way it does for
  /// [_publishLandings]: a failed folder send must not leave the directories
  /// it created behind, but it must never touch anything above where the
  /// user said files may land.
  Future<void> _abandonLandings(List<_Landing> landings, Directory root) async {
    for (final landing in landings) {
      await landing.sink.close();
      await _discardStaged(landing.staged);
    }
    await _pruneEmptiedDirectories(root, landings);
  }

  /// Removes the directories a landing created when nothing ended up inside.
  ///
  /// `create(recursive: true)` at accept time makes the whole chain a folder
  /// send named, and a Transfer that fails — or publishes only some of its
  /// items — would otherwise leave `a/b/c` standing empty, which reads as "a
  /// folder arrived" when nothing did. `Directory.delete` refuses a
  /// non-empty directory, so the sweep is safe to run unconditionally: what
  /// received a file stays, what did not goes, deepest first so a parent is
  /// only reached once its own children are gone.
  Future<void> _pruneEmptiedDirectories(
    Directory root,
    List<_Landing> landings,
  ) async {
    final candidates = <String>{};
    for (final landing in landings) {
      var directory = landing.directory;
      // Walk up to — but never including — the folder the offer was accepted
      // into. The separator check is what keeps a sibling whose name merely
      // shares a prefix (`downloads` vs `downloads-old`) from being touched.
      while (directory.path != root.path &&
          directory.path.startsWith('${root.path}${Platform.pathSeparator}')) {
        candidates.add(directory.path);
        directory = directory.parent;
      }
    }
    final deepestFirst = candidates.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final path in deepestFirst) {
      try {
        await Directory(path).delete();
      } on Object {
        // Non-empty, already gone, or not ours to remove: all fine.
      }
    }
  }

  Future<void> _discardStaged(File staged) async {
    try {
      if (await staged.exists()) await staged.delete();
    } on Object {
      // Best effort: a staging file that will not delete is not worth turning
      // anything else into a failure, and it is named as what it is.
    }
  }

  /// Points the tracked record for [transfer] at [path], if one exists.
  ///
  /// The record is looked up rather than passed in because `acceptInto` takes
  /// the [IncomingTransfer] the UI holds, not the wrapper the controller made.
  void _recordLocalPath(Transfer transfer, String path) {
    for (final tracked in _transfers) {
      if (identical(tracked.transfer, transfer)) {
        tracked.localPath = path;
        return;
      }
    }
    // If we reach here, the transfer was not found in _transfers.
    // This could happen if the transfer was already cleaned up or there's a
    // mismatch in object identity.
    _notice(
      'could not record local path for transfer ${transfer.id}: '
      'transfer not found in tracked list (size: ${_transfers.length})',
    );
  }

  /// Refuses [transfer].
  Future<void> reject(
    IncomingTransfer transfer, [
    RejectionReason reason = RejectionReason.declined,
  ]) async {
    await transfer.reject(reason);
    _notify();
  }

  /// Removes [view]'s message from this Device's record of the conversation.
  ///
  /// One-sided, and deliberately so. "Delete a message" means "take it off my
  /// screen" in every messaging application a user has met: the file this
  /// Device received stays where it landed, and the peer is told nothing.
  /// There is no wire message for this and there should not be one — a
  /// conversation that either end could edit is a conversation nobody can
  /// trust, and the whole product rests on the two Devices reporting the same
  /// bytes.
  ///
  /// A message that is still in flight goes as well, and *without* cancelling
  /// it. Stopping a send is a different thing, and it is offered a line above
  /// in the same menu; deleting is about this Device's record rather than
  /// about the wire. The record is flagged instead, so that the ending — which
  /// arrives a moment later, from a Transfer the engine still owns — does not
  /// put the message back on screen.
  ///
  /// Written out before returning, so a message a user watched disappear does
  /// not come back after a restart. A failure to write is a notice rather than
  /// an exception, for the same reason every other failure to write is: the
  /// message is gone from the screen, which is what was asked for, and the
  /// only part at risk is whether it stays gone across runs.
  Future<void> deleteMessage(TransferView view) async {
    final handle = view.handle;
    for (final tracked in _transfers) {
      if (_handleOf(tracked) == handle) tracked.dismissed = true;
    }
    _transfers.removeWhere((tracked) => _handleOf(tracked) == handle);
    _history.removeWhere((record) => record.handle == handle);
    // A draft's app-owned file — the temporary image a paste wrote — is this
    // app's to take away once the draft is gone; a picked file is not.
    String? appOwnedDraftPath;
    _unsent.removeWhere((message) {
      if (message.handle != handle) return false;
      if (message.appOwned) appOwnedDraftPath = message.localPath;
      return true;
    });
    _groupOutbox.removeWhere(
      (entry) => entry.groupId == view.group && entry.messageId == view.id,
    );
    _pruneReading();
    _notify();
    await _persistHistory();
    if (appOwnedDraftPath != null) {
      await _deleteAppOwnedFile(appOwnedDraftPath!);
    }
  }

  /// Withdraws a message that was sent within the allowed time window.
  ///
  /// Only valid for outgoing transfers that completed within the last 2 minutes.
  /// Sends a withdraw message to the peer and marks the transfer as withdrawn.
  /// The message will be removed from both sides' conversation history.
  Future<void> withdrawMessage(TransferView view) async {
    final handle = view.handle;
    for (final tracked in _transfers) {
      if (_handleOf(tracked) == handle &&
          tracked.transfer.direction == TransferDirection.outgoing &&
          tracked.transfer.state == TransferState.completed) {
        await tracked.transfer.withdraw();
        break;
      }
    }
    _notify();
    await _persistHistory();
  }

  /// Removes every conversation message exchanged with [peer].
  ///
  /// Clipboard entries are not part of the conversation surface and stay put:
  /// clearing a chat is about what was said, not about the separate clipboard
  /// log. A Transfer that is still in flight is flagged rather than cancelled,
  /// exactly as a single-message deletion is, so its eventual ending cannot
  /// put the cleared history back on screen.
  Future<void> clearConversation(Fingerprint peer) async {
    for (final tracked in _transfers) {
      if (tracked.peer == peer &&
          tracked.group == null &&
          tracked.transfer.kind != PayloadKind.clipboard) {
        tracked.dismissed = true;
      }
    }
    _transfers.removeWhere(
      (tracked) =>
          tracked.peer == peer &&
          tracked.group == null &&
          tracked.transfer.kind != PayloadKind.clipboard,
    );
    // Group messages carry the wire peer too — the member they were sent
    // to or arrived from — so `peer` alone cannot tell a direct message
    // from a group copy. `group == null` is what keeps this clearing the
    // direct conversation and not every group the peer belongs to.
    _history.removeWhere(
      (record) =>
          record.peer == peer &&
          record.group == null &&
          record.kind != PayloadKind.clipboard,
    );
    _unsent.removeWhere((message) => message.peer == peer);
    _reading.forget(peer);
    _notify();
    await _persistHistory();
  }

  /// Deletes the conversation with [peer] and forgets the Device entirely.
  ///
  /// The hard delete is a composite action: cancel every Transfer still in
  /// flight, close the Session, drop the messages and reading state, remove
  /// the peer from `known`/favorites/clipboard whitelist/Owner Group, clear
  /// the clipboard Mirror's per-peer memory, and take away only the temporary
  /// files this application itself created. Files the user picked or received
  /// are deliberately kept, and so is the system clipboard's current content.
  ///
  /// No persistent ignore list is written: the peer may be automatically
  /// re-discovered and re-paired at any moment, which starts a brand-new empty
  /// conversation. This is one Device's local decision; the peer is told
  /// nothing, and the Owner Group secret is left alone because other Devices
  /// still hold it.
  Future<void> deleteConversation(Fingerprint peer) async {
    // Cancel first, so an ending that races back cannot resurrect anything.
    for (final tracked in _transfers) {
      if (tracked.peer == peer &&
          tracked.group == null &&
          tracked.transfer.kind != PayloadKind.clipboard) {
        tracked.dismissed = true;
        await tracked.transfer.cancel();
      }
    }
    await _closeWired(peer);
    _autoConnecting.remove(peer.hex);
    _autoDue.remove(peer.hex);
    _autoFailures.remove(peer.hex);
    _autoPairing.remove(peer.hex);
    _autoPairDue.remove(peer.hex);
    _autoPairFailures.remove(peer.hex);

    _transfers.removeWhere(
      (tracked) =>
          tracked.peer == peer &&
          tracked.group == null &&
          tracked.transfer.kind != PayloadKind.clipboard,
    );
    final appOwnedPaths = <String>{
      for (final tracked in _transfers)
        if (tracked.peer == peer &&
            tracked.group == null &&
            tracked.appOwned &&
            tracked.localPath != null)
          tracked.localPath!,
      for (final record in _history)
        if (record.peer == peer &&
            record.group == null &&
            record.appOwned &&
            record.localPath != null)
          record.localPath!,
      for (final message in _unsent)
        if (message.peer == peer &&
            message.appOwned &&
            message.localPath != null)
          message.localPath!,
    };
    _history.removeWhere(
      (record) =>
          record.peer == peer &&
          record.group == null &&
          record.kind != PayloadKind.clipboard,
    );
    _unsent.removeWhere((message) => message.peer == peer);
    _reading.forget(peer);

    final local = _local;
    if (local != null) {
      local.profile.forgetDevice(peer);
      await _persist();
    }
    _mirror.forgetPeer(peer);
    _mirror.setGroup(local?.profile.group ?? _mirror.group);
    _mirror.setAllowedPeers(local?.profile.clipboardPeers ?? const {});

    await _persistHistory();
    for (final path in appOwnedPaths) {
      await _deleteAppOwnedFile(path);
    }
    _notify();
  }

  /// Closes the wired Session to [peer], if there is one.
  Future<void> _closeWired(Fingerprint peer) async {
    final wired = _wired.remove(peer.hex);
    if (wired == null) return;
    await wired.dispose();
    await wired.session.close();
  }

  /// Deletes [path] when it is one of this application's temporary files.
  Future<void> _deleteAppOwnedFile(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } on Object {
      // Best effort: a temp file that will not delete is not worth failing a
      // conversation deletion over, and it is named as the temporary thing it
      // is.
    }
  }

  /// Drops reading state for peers this Device no longer holds anything for.
  ///
  /// Called after a deletion, which is the one thing that can empty a
  /// conversation. Without it the map would keep an entry per peer ever talked
  /// to and never lose one, and a Device that had been forgotten would keep a
  /// watermark that nothing could ever compare against — harmless, but a file
  /// that grows for no reason, and one that would silently resurrect an
  /// old read position if the peer came back.
  void _pruneReading() {
    _reading.retainOnly({
      for (final view in transfers)
        if (view.kind != PayloadKind.clipboard) conversationKeyOf(view),
    });
  }

  /// Changes how the clipboard is treated, starting or stopping the watcher.
  void setClipboardMode(ClipboardMode mode) {
    _mirror.setMode(mode);
    _notify();
  }

  /// Puts a staged entry on the system clipboard.
  Future<void> applyStaged(ClipboardEntry entry) async {
    await _mirror.apply(entry);
    _notify();
  }

  // ---------------------------------------------------------------- internals

  Future<void> _syncLayers() async {
    final local = _local;
    if (local == null || _closed) return;
    final secret = local.groupSecret;
    if (secret == null) {
      // Nothing to authenticate with, so nothing to serve: an unpaired Device
      // announces no port, and a peer that dials it anyway is refused.
      await _teardownSessionLayer();
      await _syncDiscovery(null);
      return;
    }
    final key = _keyOf(local);
    final wanted = PairingSecret.fromBytes(secret);
    final secretChanged =
        _managerSecret == null || !_managerSecret!.matches(wanted);
    if (_manager == null || _managerKey != key || secretChanged) {
      await _teardownSessionLayer();
      final manager = LinkManager(
        local: _descriptorOf(local.profile),
        sessionSecret: wanted,
        keepAliveInterval: keepAliveInterval,
        keepAliveTimeout: keepAliveTimeout,
        wrapSocket: wrapSocket,
        dialSocket: dialSocket,
      );
      await _serveSessionLayer(manager);
      _manager = manager;
      _managerKey = key;
      _managerSecret = wanted;
      _linkWatch = manager.events.listen(
        _onLinkEvent,
        onError: (Object error) => _notice('the link manager failed: $error'),
      );
    }
    await _syncDiscovery(_announcedDescriptor());
  }

  /// Starts the Session listener on the preferred port, or any free port.
  ///
  /// The fixed port is what lets a peer dial without Discovery, but it is not
  /// worth failing startup over. Windows can reserve a range for WinNAT or
  /// Hyper-V and refuse every bind inside it with `WSAEACCES`; another process
  /// can hold the port just as effectively. Discovery advertises the port the
  /// manager actually bound, so falling back keeps automatic reconnects working.
  Future<void> _serveSessionLayer(LinkManager manager) async {
    try {
      await manager.serve(port: _sessionListenPort);
    } on SocketException {
      if (_sessionListenPort == 0) rethrow;
      await manager.serve(port: 0);
      _notice(
        'session port $_sessionListenPort could not be bound; '
        'listening on ${manager.listenPort} instead',
      );
    }
  }

  /// Brings the automatic Pairing listener up.
  ///
  /// Failing to bind is reported rather than raised: the usual cause is a
  /// second copy of the app on one host, and that user can still dial out and
  /// pair, so an unanswerable Device is a degraded one rather than a broken
  /// one. [isAutomaticConnectionsReady] stays honest about which it is.
  Future<void> _syncPairingListener() async {
    final pairing = _pairing;
    final local = _local;
    if (pairing == null || local == null || _closed) return;
    if (pairing.isReceiving) return;
    try {
      await _servePairingLayer(pairing);
    } on Object catch (error) {
      _notice('this Device cannot accept automatic connections: $error');
    }
    await _syncDiscovery(_announcedDescriptor());
  }

  /// Starts the Pairing listener on the preferred port, or any free port.
  ///
  /// The same WinNAT and Hyper-V reservations that can deny the Session port can
  /// deny the Pairing port. A fallback keeps this Device answerable, and the
  /// actual port travels in Discovery so another Device still knows where to
  /// send the request.
  Future<void> _servePairingLayer(PairingService pairing) async {
    try {
      await pairing.receive(port: _pairingPort);
    } on PairingException {
      if (_pairingPort == 0) rethrow;
      final port = await pairing.receive(port: 0);
      _notice(
        'automatic connection port $_pairingPort could not be bound; '
        'listening on $port instead',
      );
    }
  }

  Future<void> _syncDiscovery(DeviceDescriptor? advertised) async {
    final local = _requireLocal();
    final descriptor = _withPairingPort(
      advertised ?? _descriptorOf(local.profile),
    );
    final key =
        '${descriptor.alias}\u0000${descriptor.listenPort}\u0000'
        '${descriptor.pairingPort}\u0000${descriptor.fingerprint.hex}';
    if (_discovery != null && _discoveryKey == key) return;
    // A descriptor that only differs in the ports this Device listens on is
    // the same Device: it is handed to the running service, which re-encodes
    // its beacon and announces the new one. Rebuilding the service instead
    // would mean a second listener over the same transport, and a transport's
    // receive stream is single-subscription — the second one throws.
    //
    // The ports become known one after another: the Session layer binds
    // first, the Pairing listener after it, so on a fresh start this runs
    // more than once with a service already up.
    if (_discovery != null && _sameDevice(descriptor, _discovery!.local)) {
      _discovery!.updateLocal(descriptor);
      _discoveryKey = key;
      return;
    }
    final previous = _discovery;
    _discovery = null;
    _discoveryKey = null;
    await _discoveryWatch?.cancel();
    _discoveryWatch = null;
    // The old service has to be gone before the new one listens: a transport's
    // received stream is single-subscription, so two services over one
    // transport would fight for it.
    if (previous != null) await previous.close();
    final discovery = DiscoveryService(
      transport: _beacon,
      local: descriptor,
      clock: _clock,
      unicastTargets: _unicastTargets,
    );
    _discovery = discovery;
    _discoveryKey = key;
    _discovered = discovery.currentPeers;
    _discoveryWatch = discovery.peers.listen((peers) {
      // A peer that has just appeared, or that is somewhere new, is worth
      // dialling at once, whatever the last few attempts said. The backoff
      // exists for a peer that is not answering at the address we have; a
      // peer that has announced itself has just told us it is there.
      final previous = {
        for (final peer in _discovered)
          peer.fingerprint.hex: peer.address.address,
      };
      for (final peer in peers) {
        final wasKnown = previous[peer.fingerprint.hex];
        if (wasKnown != null && wasKnown == peer.address.address) continue;
        final known = _local?.profile.known(peer.fingerprint)?.lastAddress;
        if (wasKnown == null && known == peer.address.address) continue;
        _autoDue.remove(peer.fingerprint.hex);
        _autoFailures.remove(peer.fingerprint.hex);
      }
      _discovered = peers;
      _autoConnectPeers();
      _notify();
    }, onError: (Object error) => _notice('discovery failed: $error'));
    discovery.start();
  }

  /// The addresses unicast discovery probes go to each round.
  ///
  /// Two sources, unioned: every address a Known Device was last reached at
  /// — which is how a Device met once over a VPN is found again without
  /// being met twice — and every peer tailscaled reports, which is how two
  /// Devices that have never met find each other on a tailnet. Broadcast
  /// cannot cross either boundary, so these probes are the only way across.
  Future<List<InternetAddress>> _unicastTargets() async {
    final targets = <InternetAddress>[];
    final seen = <String>{};
    void add(String? raw) {
      final address = raw == null ? null : InternetAddress.tryParse(raw);
      if (address != null && seen.add(address.address)) targets.add(address);
    }

    final profile = _local?.profile;
    if (profile != null) {
      for (final known in profile.knownDevices) {
        add(known.lastAddress);
      }
    }
    for (final address in await _tailscale.peers()) {
      if (seen.add(address.address)) targets.add(address);
    }
    return targets;
  }

  /// The peers an automatic connect is currently trying, by fingerprint hex.
  ///
  /// This is what keeps a slow attempt from stacking a second one on top of
  /// the first.
  final Set<String> _autoConnecting = {};

  /// When each peer's next automatic attempt becomes due, by fingerprint hex.
  ///
  /// Absent means "as soon as the sweep next runs". A peer that has just been
  /// discovered is dialled at once; a peer whose dial keeps failing is left
  /// alone for longer and longer, so a Device that is switched off does not
  /// cost a dial every two seconds for ever.
  ///
  /// The value is a number of *sweeps* rather than a point in time, so the
  /// pause is measured by the same clock that runs the sweep. A deadline
  /// against a wall clock would be judged by a different clock, and the two
  /// could disagree about when a peer is due.
  final Map<String, int> _autoDue = {};

  /// How many consecutive automatic attempts have failed, by fingerprint hex.
  final Map<String, int> _autoFailures = {};

  /// Peers for which this Device is currently establishing automatic trust.
  final Set<String> _autoPairing = {};

  /// Backoff for discovery handshakes that could not be completed.
  final Map<String, int> _autoPairFailures = {};
  final Map<String, int> _autoPairDue = {};

  /// The timer that keeps the open Sessions in step with the paired peers.
  Timer? _reconnectTimer;

  /// How many sweeps have run since the sweep started.
  ///
  /// The count is what the retry pause is measured in, so it only ever moves
  /// when the sweep actually runs.
  int _sweeps = 0;

  /// How often the sweep looks for a peer that should be connected.
  ///
  /// Short enough that a network coming back feels immediate, long enough
  /// that the sweep costs nothing measurable: it only dials a peer that is
  /// paired and not connected, and a connected peer is left alone.
  static const Duration _reconnectInterval = Duration(seconds: 2);

  /// Establishes trust and opens Sessions for every reachable peer.
  ///
  /// Discovery only emits on a visible change, so this runs immediately when
  /// a peer appears. The periodic sweep covers the cases discovery cannot:
  /// start-up order, a lost Session, and an outage that ends at the same
  /// address without producing an event.
  void _autoConnectPeers() {
    _reconcilePeers();
  }

  /// Brings trust and Sessions in line with the Devices on the local link.
  ///
  /// Called on every discovery change *and* on a timer, because neither
  /// alone is enough to bring a Session back after a network outage:
  ///
  /// * Discovery reports a peer only when something a user could see about
  ///   it changes — it is new, or it is somewhere else. A peer that comes
  ///   back at the same address after a short outage changes nothing, so
  ///   discovery says nothing at all and there is no event to react to.
  /// * A lost Session is not something discovery knows about. The Session
  ///   layer reports it, and the report has to be turned into a dial — for
  ///   the peer to be dialled, something has to notice it is no longer
  ///   connected.
  ///
  /// The sweep is what covers both: it looks at the paired peers and dials
  /// the ones that are not connected, over and over, with a growing pause
  /// between attempts so a peer that is switched off costs less and less
  /// attention the longer it stays off.
  ///
  /// The peers come from the Owner Group rather than from Discovery's list,
  /// because a peer that has dropped off the link is exactly the one that
  /// has to be dialled: the Group is the record of who belongs here, and
  /// Discovery's list is the record of who is reachable *right now*.
  void _reconcilePeers() {
    final local = _local;
    if (local == null || _closed) return;
    final discovered = {
      for (final peer in _discovered) peer.fingerprint.hex: peer,
    };
    // A profile can keep its roster while losing the secret that makes the
    // roster usable. That Device cannot dial itself out of the state; the
    // discovery handshake is what restores the missing half.
    if (!local.hasGroupSecret) {
      for (final peer in _discovered) {
        if (local.profile.self == peer.fingerprint) continue;
        if (_maybePairAutomatically(peer)) break;
      }
      return;
    }
    for (final peer in local.profile.group.members) {
      if (peer == local.profile.self) continue;
      final visible = discovered[peer.hex];
      // A remembered member that advertises no Session port has either lost
      // its group state or has not finished coming up. The discovery handshake
      // is what restores it, and must happen before there is anything to dial.
      if (visible != null &&
          visible.pairingPort != null &&
          visible.sessionPort == null) {
        _maybePairAutomatically(visible);
        continue;
      }
      // The Device that initiated the discovery handshake owns the first
      // Session dial. Letting the sweep dial here at the same time creates a
      // second connection in each direction; each end can then keep a
      // different one and close the other, leaving neither Session usable.
      if (_autoPairing.contains(peer.hex)) continue;
      if (_wired.containsKey(peer.hex)) continue;
      // A peer that is being dialled right now is left alone: a second dial
      // to the same peer would lose the race to the one already running, and
      // losing it is reported as a failure.
      if (_autoConnecting.contains(peer.hex)) continue;
      final due = _autoDue[peer.hex];
      if (due != null && _sweeps < due) continue;
      if (!_autoConnecting.add(peer.hex)) continue;
      unawaited(_autoConnect(peer));
    }
    for (final peer in _discovered) {
      if (local.profile.self == peer.fingerprint) continue;
      if (local.profile.group.contains(peer.fingerprint)) continue;
      _maybePairAutomatically(peer);
    }
    // Owed group messages retry on the sweep: a flush that failed once —
    // a Session adopted a breath before its channel could carry a Transfer —
    // gets another chance every tick rather than waiting for a reconnect
    // that may never come. The per-peer guard inside the flush keeps a slow
    // send from being started twice.
    if (_groupOutbox.isNotEmpty) {
      for (final wired in _wired.values) {
        unawaited(_flushGroupOutbox(wired.session.peer));
      }
    }
  }

  /// Starts the one discovery handshake for a pair, when this side owns it.
  ///
  /// Both Devices see the other and both run this method. The smaller
  /// Fingerprint always dials, so a fresh pair cannot create two random group
  /// secrets at once. A Device that already holds a group secret may also dial
  /// when it is the larger Fingerprint, but only for a peer outside its roster:
  /// open Pairing merges two different secrets deterministically, and the
  /// roster it adopts is how an earlier member learns a later joiner when that
  /// joiner's inbound ports are unreachable. A peer already in the roster is
  /// left to the Session sweep and the smaller-Fingerprint rule, so the
  /// post-Pairing window cannot turn into a second handshake. The other side
  /// accepts the request automatically.
  bool _maybePairAutomatically(DiscoveredPeer peer) {
    final local = _local;
    if (local == null || _closed || _pairing == null) return false;
    final secretHolderMayDial =
        local.hasGroupSecret && !local.profile.group.contains(peer.fingerprint);
    if (local.profile.self.compareTo(peer.fingerprint) >= 0 &&
        !secretHolderMayDial) {
      return false;
    }
    if (peer.pairingPort == null) return false;
    if (!_autoPairing.add(peer.fingerprint.hex)) return false;
    final due = _autoPairDue[peer.fingerprint.hex];
    if (due != null && _sweeps < due) {
      _autoPairing.remove(peer.fingerprint.hex);
      return false;
    }
    _notify();
    unawaited(_autoPair(peer));
    return true;
  }

  /// One automatic trust exchange followed by an automatic Session.
  Future<void> _autoPair(DiscoveredPeer peer) async {
    var paired = false;
    try {
      final attempt = await pairWith(
        host: peer.address.address,
        port: peer.pairingPort,
      );
      if (attempt.peer.fingerprint != peer.fingerprint) {
        await attempt.cancel();
        throw const PairingException(
          'the Device that answered did not match the one discovery found',
        );
      }
      await _confirmPairing(attempt);
      paired = true;
      _autoPairFailures.remove(peer.fingerprint.hex);
      _autoPairDue.remove(peer.fingerprint.hex);
    } on Object {
      // Automatic trust is best effort on this sweep. It is retried with the
      // same bounded backoff as a Session dial, rather than shown as a modal
      // interruption the user did not ask for.
      _schedulePairRetry(peer.fingerprint);
    }
    if (!paired) {
      _autoPairing.remove(peer.fingerprint.hex);
      _notify();
      return;
    }
    try {
      await connectAfterPairing(peer.fingerprint);
    } on Object {
      _scheduleRetry(peer.fingerprint);
    } finally {
      _autoPairing.remove(peer.fingerprint.hex);
      _notify();
    }
  }

  /// Accepts a discovery handshake from the peer that dialled this Device.
  Future<void> _acceptPairingAutomatically(PairingRequest request) async {
    PairingAttempt? attempt;
    final peer = request.caller.fingerprint;
    _autoPairing.add(peer.hex);
    _notify();
    try {
      attempt = await request.admit();
      if (attempt.peer.fingerprint != peer) {
        throw const PairingException(
          'the Device that answered did not match the one it announced',
        );
      }
      await _confirmPairing(attempt);
      // The peer that initiated the handshake also dials the first Session.
      // If that direction is blocked, the reconnect sweep will try this
      // direction once this Device leaves _autoPairing.
    } on Object {
      if (attempt != null) {
        await attempt.cancel();
      } else {
        await request.refuse();
      }
    } finally {
      _autoPairing.remove(peer.hex);
      _notify();
    }
  }

  /// Serializes commits so two discovery handshakes cannot overwrite rosters.
  Future<PairingOutcome> _confirmPairing(PairingAttempt attempt) {
    final run = _pairingChain
        .catchError((Object _) {})
        .then((_) => attempt.confirm());
    _pairingChain = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _pairingChain = Future<void>.value();

  void _schedulePairRetry(Fingerprint peer) {
    final failures = (_autoPairFailures[peer.hex] ?? 0) + 1;
    _autoPairFailures[peer.hex] = failures;
    final sweeps = 1 << (failures - 1);
    _autoPairDue[peer.hex] =
        _sweeps + (sweeps > _maxRetrySweeps ? _maxRetrySweeps : sweeps);
  }

  /// One automatic connect: one dial, and a note of when to try again.
  ///
  /// Unlike [connectAfterPairing] this is not racing a peer that is
  /// certainly coming up, so a failure here is not retried immediately: the
  /// sweep comes back, and the pause between attempts grows with every
  /// failure. That is what makes a peer that is simply switched off cheap to
  /// wait for, and what lets a peer whose network has come back be reached
  /// without anybody asking.
  Future<void> _autoConnect(Fingerprint peer) async {
    try {
      await connect(peer);
      _autoFailures.remove(peer.hex);
      _autoDue.remove(peer.hex);
    } on HandshakeException {
      // Both ends of a pair auto-connect, and one dial of the two loses:
      // the Session layer closes a second Session to a peer it already
      // holds. A Session by now is the race resolving the good way.
      if (_wired.containsKey(peer.hex)) {
        _autoFailures.remove(peer.hex);
        _autoDue.remove(peer.hex);
        return;
      }
      _scheduleRetry(peer);
      final visible = _discoveredPeerFor(peer);
      if (visible != null && visible.pairingPort != null) {
        _maybePairAutomatically(visible);
      }
    } on SocketException {
      // Nothing listening where the beacon said, or the peer is
      // unreachable from here; the next sweep, or the peer's own dial,
      // is the way through.
      _scheduleRetry(peer);
    } on AppStateException catch (error) {
      if (error.refusal == AppRefusal.sessionAlreadyOpen) {
        // The peer dialled us first. The Session is up, which is what this
        // dial was for.
        _autoFailures.remove(peer.hex);
        _autoDue.remove(peer.hex);
        return;
      }
      // No address for the peer yet; the next beacon brings one.
      _scheduleRetry(peer);
      final visible = _discoveredPeerFor(peer);
      if (visible != null) _maybePairAutomatically(visible);
    } finally {
      _autoConnecting.remove(peer.hex);
    }
  }

  DiscoveredPeer? _discoveredPeerFor(Fingerprint peer) {
    for (final discovered in _discovered) {
      if (discovered.fingerprint == peer) return discovered;
    }
    return null;
  }

  /// Notes that a peer's dial failed, and when to try again.
  ///
  /// The pause grows with every failure and stops growing at half a minute,
  /// so a peer that is switched off is still retried — and is picked up
  /// within half a minute of coming back — without costing a dial every
  /// couple of seconds for ever.
  void _scheduleRetry(Fingerprint peer) {
    final failures = (_autoFailures[peer.hex] ?? 0) + 1;
    _autoFailures[peer.hex] = failures;
    // The pause is counted in sweeps, and the sweeps are the interval the
    // pause is measured against: one sweep is the shortest pause, and the
    // longest is a quarter of a minute.
    final sweeps = 1 << (failures - 1);
    _autoDue[peer.hex] =
        _sweeps + (sweeps > _maxRetrySweeps ? _maxRetrySweeps : sweeps);
  }

  /// The longest a peer that keeps failing is left alone before another try.
  static const int _maxRetrySweeps = 15;

  /// Starts the sweep that keeps the Sessions in step with the paired peers.
  void _startReconnectSweep() {
    _reconnectTimer?.cancel();
    _sweeps = 0;
    _reconnectTimer = Timer.periodic(_reconnectInterval, (_) {
      _sweeps += 1;
      _reconcilePeers();
    });
  }

  /// Stops the sweep.
  void _stopReconnectSweep() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  Future<void> _teardownSessionLayer() async {
    final manager = _manager;
    _manager = null;
    _managerKey = null;
    await _linkWatch?.cancel();
    _linkWatch = null;
    for (final wired in _wired.values.toList()) {
      await wired.dispose();
    }
    _wired.clear();
    if (manager != null) await manager.close();
  }

  void _onProfileChanged(LocalProfile next) {
    _local = next;
    _clipboard?.setGroup(next.profile.group);
    _clipboard?.setAllowedPeers(next.profile.clipboardPeers);
    unawaited(_syncLayersSafely());
    _notify();
  }

  Future<void> _syncLayersSafely() async {
    try {
      await _syncLayersInTurn();
    } on Object catch (error) {
      _notice('the session layer could not be brought up: $error');
    }
  }

  Future<void> _syncChain = Future<void>.value();

  /// Runs [_syncLayers] after the run before it has finished.
  ///
  /// Two triggers can arrive together — a Pairing committing, which rebuilds
  /// the session layer on its own, and the caller that then wants a Session
  /// over that layer. Serialized like this, the second run sees the layer the
  /// first built instead of tearing it down mid-build.
  Future<void> _syncLayersInTurn() {
    final run = _syncChain.catchError((Object _) {}).then((_) => _syncLayers());
    _syncChain = run;
    return run;
  }

  void _onLinkEvent(LinkEvent event) {
    switch (event) {
      case SessionEstablished(:final session):
        _adopt(session);
      case SessionLost(:final peer):
        _drop(peer);
      case SessionRefused():
        // A refused connection is not this Device's business to report: it is
        // usually a stranger, or a peer whose Pairing Secret differs, and the
        // peer that tried is shown a failure of its own.
        break;
    }
  }

  void _adopt(ManagedSession session) {
    final previous = _wired[session.peer.hex];
    if (previous != null && identical(previous.session, session)) return;
    if (previous != null) {
      // A crossed dial can replace the Session after the controller adopted
      // the losing direction. Move the transfer wiring to the survivor.
      _wired.remove(session.peer.hex);
      unawaited(previous.dispose());
    }
    final engine = TransferEngine(
      channel: session.hub.transfers,
      onNotice: _notice,
    );
    final wired = _WiredSession(session: session, engine: engine);
    wired.watch(
      engine.incoming.listen(
        (offer) => _onOffer(session.peer, offer),
        onError: (Object error) =>
            _notice('a Transfer from ${session.peer.short()} failed: $error'),
      ),
    );
    _wired[session.peer.hex] = wired;
    _clipboard?.attachPeer(
      fingerprint: session.peer,
      channel: session.hub.clipboard,
    );
    _notePeer(session);
    // A Session that just came up may be the one group messages were owed
    // to. Flushed after the wiring is complete, so a send that fails here
    // reports against a Session that exists.
    unawaited(_flushGroupOutbox(session.peer));
    _notify();
    _flushUnsent(session.peer);
  }

  void _drop(Fingerprint peer) {
    final wired = _wired.remove(peer.hex);
    if (wired != null) unawaited(wired.dispose());
    _clipboard?.detachPeer(peer);
    // A Session that ended is a peer that should be connected again. The
    // sweep would get there on its own within a couple of seconds, but the
    // common case — a peer that restarted, or a network that blinked — is
    // one that is back almost immediately, and waiting for the sweep is a
    // visible delay in a conversation that should never have ended.
    _autoDue.remove(peer.hex);
    _autoFailures.remove(peer.hex);
    _reconcilePeers();
    _notify();
  }

  void _onOffer(Fingerprint peer, IncomingTransfer offer) {
    // Group payloads are decoded before they are tracked: what the bubble
    // shows is the *inner* kind, not the envelope kind, and an envelope that
    // does not decode is refused rather than tracked as nonsense.
    if (offer.kind == PayloadKind.group) {
      _onGroupOffer(peer, offer);
      return;
    }
    if (offer.kind == PayloadKind.groupCtl) {
      _onGroupCtlOffer(peer, offer);
      return;
    }
    _track(offer, peer);
    // Some offers are not the user's to answer, and the two that are not are
    // answered here rather than by whatever draws them — the class doc says why
    // each one is not a question. Text settles without touching the disk; an
    // image is written into the folder this Device already saves to, which is
    // the answer the dialog would have been given. A file is the opposite in
    // every one of those respects: the user goes looking for it afterwards, so
    // it waits here like everything else.
    final landing = _landingFor(offer);
    if (landing == null) {
      if (!_incoming.isClosed) _incoming.add(offer);
    } else if (landing.isEmpty) {
      unawaited(_acceptInline(offer, peer));
    } else {
      unawaited(_acceptIntoDefault(offer, peer, landing));
    }
    _notify();
  }

  /// An offer carrying one chat message inside a group.
  ///
  /// The envelope in `text` says which group, which message and what the
  /// message is; the items are whatever the inner kind would have carried
  /// in a direct conversation. Everything after the decode is the ordinary
  /// offer path with the inner kind standing in for the wire kind — the
  /// same accept-inline, accept-into-folder or ask-the-user answers a
  /// direct message gets.
  void _onGroupOffer(Fingerprint peer, IncomingTransfer offer) {
    final envelope = GroupChatEnvelope.tryDecode(offer.text ?? '');
    if (envelope == null) {
      _notice(
        'a group message from ${peer.short()} could not be read and was '
        'refused',
      );
      unawaited(offer.reject(RejectionReason.refused));
      _notify();
      return;
    }
    // A message for a group this Device does not hold — never told about it,
    // removed from it, or it has been dissolved — is refused rather than
    // tracked: a record under a `g:` key with no group behind it would count
    // toward the unread badge with no conversation to open. The same is true
    // of a message from a Device that is not in the group: membership is the
    // boundary on both ends, and a removed member's Session still works —
    // what stops it writing is this check, not the wire.
    final group = _groups[envelope.groupId];
    final self = _local?.profile.self;
    if (group == null ||
        self == null ||
        group.dissolved ||
        !group.members.contains(self) ||
        !group.members.contains(peer)) {
      _notice(
        'a group message from ${peer.short()} for unknown group '
        '${envelope.groupId} was refused',
      );
      unawaited(offer.reject(RejectionReason.refused));
      _notify();
      return;
    }
    // Mentions are claims the sender made, and a claim is only honoured
    // when the message actually makes it. Two kinds of evidence count: the
    // `att` pairs, where the sender names the token each mention was
    // written as and the body either contains it or it was never written —
    // which is also what lets a remark only the sender knows still verify —
    // and, for envelopes that carry no tokens, the body re-resolved against
    // this Device's own names. Anything outside the roster is dropped
    // rather than trusted.
    final mentions = _verifiedEnvelopeMentions(envelope);
    _track(
      offer,
      peer,
      group: envelope.groupId,
      messageId: envelope.messageId,
      author: peer,
      mentions: mentions.toList(),
      body: _inlineBodyOf(envelope.innerKind, envelope.body),
      shownKind: envelope.innerKind,
    );
    final landing = _landingForKind(envelope.innerKind);
    if (landing == null) {
      if (!_incoming.isClosed) _incoming.add(offer);
    } else if (landing.isEmpty) {
      unawaited(_acceptInline(offer, peer));
    } else {
      unawaited(_acceptIntoDefault(offer, peer, landing));
    }
    _notify();
  }

  /// The mentions [envelope] actually earns, verified against its body.
  ///
  /// A declared fingerprint counts when either kind of evidence holds: an
  /// `att` pair whose token appears in the body as a whole `@`-token — the
  /// sender vouches for the spelling, so names only the sender knows still
  /// verify — or a name this Device itself resolves in the body, which is
  /// what envelopes from builds that predate `att` fall back to. Both are
  /// intersected with the declared set and the roster, so a sender can
  /// neither light a badge it did not write nor name somebody outside the
  /// group.
  Set<Fingerprint> _verifiedEnvelopeMentions(GroupChatEnvelope envelope) {
    final group = _groups[envelope.groupId];
    if (group == null) return const {};
    final verified = <Fingerprint>{};
    for (final entry in envelope.mentionTokens.entries) {
      final member = entry.key;
      if (!envelope.mentions.contains(member) ||
          !group.members.contains(member)) {
        continue;
      }
      if (mentionTokenRanges(envelope.body, [entry.value]).isNotEmpty) {
        verified.add(member);
      }
    }
    verified.addAll(
      envelope.mentions.intersection(
        _verifiedMentionsInGroupText(envelope.groupId, envelope.body),
      ),
    );
    return verified;
  }

  /// An offer carrying a group management operation.
  ///
  /// The operation is applied the moment it decodes — it is authenticated,
  /// seq-gated and idempotent, and the next offer on this Session may be a
  /// chat for the group it creates — then the Transfer is accepted like any
  /// other inline payload.
  void _onGroupCtlOffer(Fingerprint peer, IncomingTransfer offer) {
    final op = GroupOp.tryDecode(offer.text ?? '');
    if (op == null) {
      _notice(
        'a group update from ${peer.short()} could not be read and was '
        'refused',
      );
      unawaited(offer.reject(RejectionReason.refused));
      _notify();
      return;
    }
    // Applied on receipt rather than after the accept goes out: the
    // operation is authenticated, seq-gated and idempotent, so acting on it
    // the moment it decodes is the convergence rule itself — and it has to
    // happen here, synchronously, because the next offer on this Session may
    // be a chat message for the very group this operation creates. Waiting
    // for the accept's round-trip would let that message arrive first and be
    // refused for a group that does not exist yet.
    if (!_groupOpApplies(op, peer)) {
      _notice(
        'a group update from ${peer.short()} for ${op.groupId} does not '
        'apply here and was refused',
      );
      unawaited(offer.reject(RejectionReason.refused));
      _notify();
      return;
    }
    _applyGroupOp(op, peer);
    _track(
      offer,
      peer,
      group: op.groupId,
      messageId: op.eventId,
      author: peer,
      shownKind: PayloadKind.groupCtl,
    );
    unawaited(_acceptGroupCtl(offer));
    _notify();
  }

  /// Whether [op] would change what this Device holds for its group.
  ///
  /// The same gates [_applyGroupOp] enforces, asked *before* the offer is
  /// tracked: an operation that cannot apply — a stale snapshot, a non-creator
  /// actor, a group this Device was never in — must not leave a system line
  /// in a conversation that does not exist. The actor check is against the
  /// Session's peer, not the operation's own claim.
  bool _groupOpApplies(GroupOp op, Fingerprint peer) {
    if (op.actor != peer) return false;
    final existing = _groups[op.groupId];
    if (existing != null) {
      // The same order [_applyGroupOp] checks in: a leave is judged by its
      // own rule — which tolerates the seq a concurrent leave shares —
      // while every other operation must be strictly newer and inside the
      // sequence bound, from the creator, and roster-sane.
      if (op.event.kind == GroupEventKind.leave) {
        return _isMemberLeaveOp(op, existing);
      }
      return op.seq > existing.seq &&
          op.seq <= kMaxGroupSeq &&
          op.actor == existing.creator &&
          _groupOpInvariantsHold(op);
    }
    final self = _local?.profile.self;
    if (self == null) return false;
    // A leave is never adopted onto an unknown group: its actor is not the
    // creator, so [GroupOp.record] would crown the leaver with a seat that
    // is not its, and every honest operation that followed would be
    // refused as a non-creator's. The leaver itself needs no record — it
    // is out — and everyone else either already holds the group or will
    // be told by a later operation that names it properly. Any other
    // operation is adoptable when it names this Device — as a member, or
    // as the subject of the change that took it out — because the first
    // operation a Device sees may be an add or a remove just as easily as
    // the create.
    return op.event.kind != GroupEventKind.leave &&
        op.seq <= kMaxGroupSeq &&
        _groupOpInvariantsHold(op) &&
        (op.members.contains(self) || op.event.subjects.contains(self));
  }

  /// Whether [op]'s claimed roster is one a creator could honestly produce.
  ///
  /// Two invariants the wire format cannot express: the actor that would
  /// become the record's creator must sit in the roster it announces —
  /// [_changeGroup] refuses to remove the creator, so an operation without
  /// it is forged — and every member must belong to the Owner Group, of
  /// which a chat group is a named subset. Without these a peer could mint
  /// a group containing Devices it has no trust relationship with, or one
  /// whose creator seat belongs to nobody.
  bool _groupOpInvariantsHold(GroupOp op) {
    final local = _local;
    if (local == null) return false;
    return op.members.length <= kMaxGroupMembers &&
        op.members.contains(op.actor) &&
        op.members.every(local.profile.group.contains);
  }

  /// Whether [op] is "[op.actor] left [existing]" — the one roster change
  /// a non-creator may announce.
  ///
  /// Verified field by field rather than trusted from the event label: the
  /// actor must be a current member, everything a leave is *not* allowed to
  /// touch — the name, the dissolved flag — must match what is already
  /// held, and the sequence must be the next one or the one a concurrent
  /// leave just took. The claimed roster is deliberately not compared: two
  /// members leaving in the same tick each computed their roster from the
  /// same stale snapshot, so the second leave's `members` still names the
  /// first leaver — what matters is only that the actor is leaving, and
  /// the receiver subtracts it from what it actually holds. A sequence far
  /// ahead is refused because it would skip numbers honest operations
  /// still need.
  static bool _isMemberLeaveOp(GroupOp op, GroupRecord existing) {
    return op.event.kind == GroupEventKind.leave &&
        !existing.dissolved &&
        op.actor != existing.creator &&
        existing.members.contains(op.actor) &&
        op.seq >= existing.seq &&
        op.seq <= existing.seq + 1 &&
        op.name == existing.name &&
        !op.dissolved;
  }

  /// Accepts a management offer. The operation was already applied when it
  /// was decoded — see [_onGroupCtlOffer] — so this is only the transport
  /// acknowledgement.
  Future<void> _acceptGroupCtl(IncomingTransfer offer) async {
    try {
      await offer.accept(itemIds: [for (final item in offer.items) item.id]);
    } on Object catch (error) {
      _notice('a group update could not be accepted: $error');
    }
  }

  /// Where [offer] lands without the user being asked, or null when it is the
  /// user's to answer.
  ///
  /// The empty string is the third answer, and it is not a folder: a text item
  /// carries its body in the offer, takes no sink and writes nothing, so it
  /// lands *nowhere* — which is a fact worth telling apart from null, the
  /// answer that means "ask the user".
  String? _landingFor(IncomingTransfer offer) => _landingForKind(offer.kind);

  /// Where a payload of [kind] lands without the user being asked.
  ///
  /// The kind rather than the offer, because a group message asks the
  /// question about its *inner* kind: an image inside a group envelope lands
  /// exactly where an image in a direct conversation does.
  String? _landingForKind(PayloadKind kind) {
    switch (kind) {
      case PayloadKind.text:
      case PayloadKind.emoji:
      case PayloadKind.groupCtl:
        return '';
      case PayloadKind.image:
        // The folder is the one received files already go to: what the user
        // chose, or the platform's own default. When there is no such folder
        // — a platform with neither — there is nothing to write into, and the
        // offer falls back to being the user's, which is the honest answer
        // rather than a picture filed into a directory nobody named.
        return _local?.profile.incomingDirectory ?? _defaultIncomingDirectory;
      case PayloadKind.file:
      case PayloadKind.clipboard:
      case PayloadKind.group:
        return null;
    }
  }

  /// Accepts an image offer into [directory], with no question asked.
  ///
  /// The same road [acceptInto] takes, reached without a dialog: the folder is
  /// created first, because "the images go to Downloads/LocalTransfer" has to
  /// be true the first time it is used.
  Future<void> _acceptIntoDefault(
    IncomingTransfer offer,
    Fingerprint peer,
    String directory,
  ) async {
    try {
      final folder = Directory(directory);
      folder.createSync(recursive: true);
      await acceptInto(offer, folder);
    } on Object catch (error) {
      // Same reasoning as a text that would not accept: the sender learns
      // through its own outcome, and there is nothing here for the user to
      // answer. A failure is visible as a failed Transfer in the conversation.
      _notice('an image from ${peer.short()} could not be accepted: $error');
    }
  }

  /// Accepts an offer that carries its whole body inside itself.
  ///
  /// No sinks: every item of such an offer has no digest by construction, and
  /// `accept` rejects a sink for an item that streams nothing.
  Future<void> _acceptInline(IncomingTransfer offer, Fingerprint peer) async {
    try {
      await offer.accept(itemIds: [for (final item in offer.items) item.id]);
    } on Object catch (error) {
      // A text that could not be accepted is not worth a dialog: the offer is
      // already settled by `accept`'s failure path or by the Session dying, and
      // the sender is told through its own outcome. A notice keeps it visible
      // without pretending the user has something to answer.
      _notice(
        'a text Transfer from ${peer.short()} could not be accepted: '
        '$error',
      );
    }
    _notify();
  }

  void _notePeer(ManagedSession session) {
    final device = session.handshake.device;
    _local?.profile.noteDevice(
      KnownDevice(
        fingerprint: session.peer,
        alias: device.alias,
        platform: device.platform,
        lastSeen: _clock().toUtc(),
        lastAddress: session.address?.address,
      ),
    );
    unawaited(_persist());
  }

  void _track(
    Transfer transfer,
    Fingerprint peer, {
    String? localPath,
    bool appOwned = false,
    String? group,
    String? messageId,
    Fingerprint? author,
    List<Fingerprint> mentions = const [],
    String? body,
    PayloadKind? shownKind,
  }) {
    final tracked = _Tracked(
      transfer,
      peer,
      at: _clock(),
      localPath: localPath,
      appOwned: appOwned,
      group: group,
      messageId: messageId,
      author: author,
      mentions: mentions,
      body: body,
      shownKind: shownKind,
    );
    _transfers.add(tracked);
    final progress = transfer.updates.listen((_) => _notify());
    // Settling happens once and is what a UI cares about most, so it is worth a
    // notification even if no progress tick preceded it. The progress
    // subscription goes with it: a finished Transfer emits nothing more, and
    // holding one per Transfer for the life of the app would be a leak with a
    // list to match.
    unawaited(
      transfer.outcome.then<void>((_) {}, onError: (Object _) {}).whenComplete(
        () async {
          // The Transfer has settled, so stamp the clock here — before anything
          // else that this callback does — so the duration a screen prints is
          // the interval the Transfer actually took, not the interval up to
          // whenever the list next happened to rebuild.
          tracked.settledAt = _clock();
          await progress.cancel();
          // An ending is what turns a message into history, and it is archived
          // here rather than when the Transfer was tracked because a Transfer
          // that never ended has nothing to remember: a question nobody
          // answered is a connection's state, not something that happened.
          //
          // Unless the user deleted it while it was still going. Deleting is
          // the whole of what they asked for, and writing the message back the
          // moment it ended would undo the delete a breath after it was made.
          if (!tracked.dismissed) await _remember(tracked);
          _notify();
        },
      ),
    );
    _pruneTransfers();
  }

  /// Keeps the finished-transfer list from growing without bound.
  ///
  /// Only ever drops Transfers that are **already settled**, which is what
  /// makes dropping them safe for the two things besides the list that hold on
  /// to one. The record was also the only strong reference keeping the object
  /// alive for consumers, and `_incoming` is a *broadcast* controller — a
  /// broadcast controller does not keep an undelivered event alive, so an offer
  /// whose listeners have not run yet would be collected rather than
  /// delivered, and the peer's question would vanish. A Transfer that has not
  /// settled is a question still in flight, so it is not a candidate.
  ///
  /// Above [keep] the oldest are dropped regardless, which is the bound
  /// talking: a hundred live Transfers is far past anything a person is
  /// watching, and the alternative is a list that grows for the life of the
  /// process.
  void _pruneTransfers() {
    const keep = 100;
    if (_transfers.length <= keep) return;
    _transfers.removeWhere((tracked) => tracked.transfer.isSettled);
    while (_transfers.length > keep) {
      _transfers.removeAt(0);
    }
  }

  TransferView _viewOf(_Tracked tracked, Map<String, int> owed) {
    final transfer = tracked.transfer;
    final self = _local?.profile.self;
    final messageId = tracked.messageId ?? transfer.id;
    return TransferView(
      id: tracked.messageId ?? transfer.id,
      direction: transfer.direction,
      kind: tracked.shownKind ?? transfer.kind,
      peer: tracked.author ?? tracked.peer,
      at: tracked.at,
      settledAt: tracked.settledAt,
      state: transfer.state,
      transferredBytes: transfer.transferredBytes,
      totalBytes: transfer.totalBytes,
      names: _namesOf(tracked),
      text: _textOf(tracked),
      localPath: tracked.localPath,
      appOwned: tracked.appOwned,
      group: tracked.group,
      mentions: tracked.mentions,
      mentionsMe: self != null && tracked.mentions.contains(self),
      groupOwed: _owedOf(owed, tracked.group, messageId),
      // Text and an image the controller can file are never handed out as a
      // decision: it answers both on arrival, so an offer of one that still
      // reads as decidable is an answer in flight rather than a question on
      // screen, and a UI that drew Accept/Refuse for that frame would be
      // drawing a question already being answered. Belt beside the braces of
      // `_onOffer` — this is the single place that decides what a UI is
      // allowed to answer, so the rule lives here too.
      offer: _answerableOffer(transfer),
      send: transfer is OutgoingTransfer && !transfer.isSettled
          ? transfer
          : null,
    );
  }

  /// The item names [tracked]'s message shows.
  ///
  /// A direct message names its items as the wire listed them. A group
  /// message's wire items are named after the envelope — every inline copy
  /// is called `group` — so the name a bubble or a record shows is the
  /// *inner* kind's, the way a direct text is named after `text`. A file or
  /// image inside a group keeps its real item names: those are the bytes'
  /// own names, not the envelope's.
  List<String> _namesOf(_Tracked tracked) {
    final kind = tracked.shownKind;
    if (tracked.group == null ||
        kind == null ||
        kind == PayloadKind.file ||
        kind == PayloadKind.image) {
      return [for (final item in tracked.transfer.items) item.name];
    }
    return [kind.wireName];
  }

  /// The body [tracked]'s message shows.
  ///
  /// A direct message's text is the Transfer's. A group chat message's is
  /// the inner body the sender put in the envelope — the envelope itself is
  /// metadata and never words on screen — while a group management
  /// operation's is the operation JSON, which is what its system line is
  /// rendered from.
  String? _textOf(_Tracked tracked) {
    if (tracked.group == null) return tracked.transfer.text;
    final kind = tracked.shownKind;
    if (kind == PayloadKind.groupCtl) return tracked.transfer.text;
    if (kind == PayloadKind.text || kind == PayloadKind.emoji) {
      return tracked.body;
    }
    return null;
  }

  /// [transfer] as an offer only the user can settle, or null for everything
  /// else.
  ///
  /// Answerable means a *file* offer, which is what the two buttons in a bubble
  /// and on a Transfers card exist for. Everything the controller settles on its
  /// own answers null here: text, and an image it has a folder to put in. See
  /// [_landingFor] — the rule the two share is consulted rather than restated, so
  /// that a platform with no folder to offer keeps its image prompt.
  IncomingTransfer? _answerableOffer(Transfer transfer) {
    if (transfer is! IncomingTransfer || !transfer.isDecidable) return null;
    return _landingFor(transfer) == null ? transfer : null;
  }

  /// The Session to send on, resolved from an optional peer.
  ({Fingerprint peer, TransferEngine engine}) _target(Fingerprint? to) {
    if (_wired.isEmpty) {
      throw const AppStateException(AppRefusal.noPeerConnected);
    }
    final _WiredSession wired;
    final Fingerprint peer;
    if (to != null) {
      final found = _wired[to.hex];
      if (found == null) {
        throw AppStateException(AppRefusal.noSessionOpen, to.short());
      }
      wired = found;
      peer = to;
    } else if (_wired.length == 1) {
      final entry = _wired.entries.first;
      wired = entry.value;
      peer = wired.session.peer;
    } else {
      throw const AppStateException(AppRefusal.severalPeersConnected);
    }
    return (peer: peer, engine: wired.engine);
  }

  ({String address, int port})? _dialTargetFor(Fingerprint peer) {
    for (final discovered in _discovered) {
      if (discovered.fingerprint != peer) continue;
      // A port the peer advertised is the one to dial. When it has none — a
      // beacon seen before the peer came up serving — the well-known Session
      // port is the honest guess: the dial pins the peer's Fingerprint, so a
      // wrong Device on that port fails the handshake rather than receiving
      // somebody else's file.
      return (
        address: discovered.address.address,
        port: discovered.sessionPort ?? defaultSessionPort,
      );
    }
    // A Known Device remembers the address it was reached at but not the port
    // it listens on, so a redial falls back to the well-known session port.
    // Safe to guess for the same reason as above.
    final address = _local?.profile.known(peer)?.lastAddress;
    if (address == null) return null;
    return (address: address, port: defaultSessionPort);
  }

  int? _pairingPortAt(String host) {
    for (final discovered in _discovered) {
      if (_heardAt(discovered, host)) return discovered.pairingPort;
    }
    return null;
  }

  DiscoveredPeer? _peerAtAddress(String host) {
    for (final discovered in _discovered) {
      if (_heardAt(discovered, host)) return discovered;
    }
    return null;
  }

  /// Whether [peer] was heard at [host], on any of its addresses.
  static bool _heardAt(DiscoveredPeer peer, String host) =>
      peer.addresses.any((sighting) => sighting.address.address == host);

  Future<DiscoveredPeer?> _probeAddress(String host) {
    final probe = addressProbe;
    if (probe != null) return probe(host);
    final discovery = _discovery;
    final ip = InternetAddress.tryParse(host);
    if (discovery == null || ip == null) return Future.value(null);
    return discovery.probeHost(ip);
  }

  /// Records a peer a unicast probe found, so the row and the post-Pairing
  /// dial see the same address Discovery would have reported.
  void _rememberDiscovered(DiscoveredPeer peer) {
    final known = _discovered.any(
      (candidate) => candidate.fingerprint == peer.fingerprint,
    );
    if (known) return;
    _discovered = [..._discovered, peer];
    _notify();
  }

  String _keyOf(LocalProfile local) =>
      '${local.profile.alias}\u0000${local.profile.self.hex}';

  DeviceDescriptor _announcedDescriptor() {
    final local = _requireLocal();
    return _withPairingPort(
      _manager?.advertised ?? _descriptorOf(local.profile),
    );
  }

  DeviceDescriptor _withPairingPort(DeviceDescriptor descriptor) {
    final pairingPort = _pairing?.receivingPort;
    if (descriptor.pairingPort == pairingPort) return descriptor;
    return DeviceDescriptor(
      fingerprint: descriptor.fingerprint,
      alias: descriptor.alias,
      platform: descriptor.platform,
      capability: descriptor.capability,
      listenPort: descriptor.listenPort,
      pairingPort: pairingPort,
    );
  }

  /// Whether two descriptors describe the same Device.
  ///
  /// The Fingerprint is the identity; everything else — the name, the
  /// capabilities, the ports this Device listens on — is a fact about it that
  /// changes as the layers come up and as the user renames it. It is the same
  /// Device either way, and Discovery keeps one service per Device: a second
  /// one over the same transport would fight for the transport's single
  /// receive stream.
  bool _sameDevice(DeviceDescriptor a, DeviceDescriptor b) =>
      a.fingerprint == b.fingerprint;

  DeviceDescriptor _descriptorOf(DeviceProfile profile) => DeviceDescriptor(
    fingerprint: profile.self,
    alias: profile.alias,
    platform: profile.platform,
    capability: ClipboardCapability.forPlatform(profile.platform),
  );

  Future<void> _persist() async {
    await _profileSaveLock.run(() async {
      final local = _local;
      if (local == null) return;
      try {
        await saveLocalProfile(local, _store);
      } on Object catch (error) {
        _notice('the profile could not be saved: $error');
      }
    });
  }

  /// Reads the remembered conversation back, if there is one to read.
  ///
  /// A history that cannot be decoded is reported and then left empty rather
  /// than raised: the file is a record of things that already happened, and a
  /// Device that refused to start over one would be trading the ability to talk
  /// for the ability to scroll back. Nothing is lost by it either — the store
  /// moves the damaged bytes aside before this returns — and the sentence in
  /// [notices] is what tells the user that something happened at all.
  Future<void> _loadHistory() async {
    final store = _messages;
    if (store == null) return;
    try {
      final remembered = await loadConversation(store);
      final fixed = await _fixImagePaths(remembered.messages);
      _history
        ..clear()
        ..addAll(fixed);
      _unsent.clear();
      // Re-inserted rather than added so a file written by a build that
      // appended failed resends to the tail still reads back in written
      // order — the order the flush delivers in.
      for (final message in remembered.unsent) {
        _insertUnsent(message);
      }
      _groups
        ..clear()
        ..addAll({for (final g in remembered.groups) g.id: g});
      _groupOutbox
        ..clear()
        ..addAll(remembered.groupOutbox);
      _pruneGroupOutbox();
      _reading = remembered.reading;
      if (fixed.length != remembered.messages.length) {
        await _persistHistory();
      }
    } on Object catch (error) {
      _history.clear();
      _unsent.clear();
      _groups.clear();
      _groupOutbox.clear();
      _reading = ConversationReading();
      _notice('the conversation could not be read back: $error');
    }
  }

  /// Fixes image messages that have no localPath but the file still exists.
  ///
  /// This repairs historical messages from versions where the path was not
  /// correctly saved, by checking if a file with the recorded name exists in
  /// the incoming directory.
  Future<List<MessageRecord>> _fixImagePaths(
    List<MessageRecord> messages,
  ) async {
    final incoming =
        _local?.profile.incomingDirectory ?? _defaultIncomingDirectory;
    if (incoming == null) return messages;

    final directory = Directory(incoming);
    if (!directory.existsSync()) return messages;

    final fixed = <MessageRecord>[];
    var fixCount = 0;

    for (final record in messages) {
      if (record.kind == PayloadKind.image &&
          record.localPath == null &&
          record.names.isNotEmpty) {
        // Try to find the file by name in the incoming directory
        final name = record.names.first;
        final file = File('${directory.path}${Platform.pathSeparator}$name');
        if (await file.exists()) {
          fixed.add(
            MessageRecord(
              peer: record.peer,
              id: record.id,
              direction: record.direction,
              kind: record.kind,
              at: record.at,
              state: record.state,
              names: record.names,
              totalBytes: record.totalBytes,
              text: record.text,
              localPath: file.path,
              appOwned: record.appOwned,
              settledAt: record.settledAt,
              group: record.group,
              mentions: record.mentions,
            ),
          );
          fixCount++;
          continue;
        }
      }
      fixed.add(record);
    }

    if (fixCount > 0) {
      _notice('fixed $fixCount image messages with missing paths');
    }

    return fixed;
  }

  /// Remembers a settled Transfer, and writes the conversation out.
  ///
  /// Called once per Transfer, when it ends. Bounded by [maxRememberedMessages]
  /// from the oldest end, which is the end a person scrolls away from first.
  Future<void> _remember(_Tracked tracked) async {
    final store = _messages;
    if (store == null) return;
    final record = _recordOf(tracked);
    // Replaced rather than appended when the handle is already known. The two
    // lists are joined on that handle, so a second copy would be a message that
    // draws once and whose deletion removes one of two entries.
    _history.removeWhere((existing) => existing.handle == record.handle);
    _history.add(record);
    if (_history.length > maxRememberedMessages) {
      _history.removeRange(0, _history.length - maxRememberedMessages);
    }
    // The one caller that coalesces: settles arrive in bursts (one per group
    // member), and each used to rewrite the whole conversation file.
    await _persistHistory(coalesce: true);
  }

  /// Writes the conversation out through the store, coalesced.
  ///
  /// A group message settles one Transfer per member, and every settle used
  /// to rewrite the whole file — one five-member message was six full
  /// writes, and a management operation added more. Calls inside the
  /// debounce window now share one write. Each caller's future still
  /// completes only after a write that covers its change has happened, so
  /// an awaited call sees exactly what it saw before; only the *timing*
  /// moved. [close] flushes whatever is still pending.
  ///
  /// A failure is a notice rather than an exception, for the same reason a
  /// failed profile save is one: the messages are still in memory and still on
  /// screen, and what the user has lost is the part that would have outlived
  /// the process. Saying so is the honest answer; failing the Transfer that
  /// just completed over it would blame the wrong thing.
  static const Duration _persistDebounce = Duration(milliseconds: 250);
  Timer? _persistTimer;
  final List<Completer<void>> _persistWaiters = [];

  /// Writes the conversation out, coalescing only when asked to.
  ///
  /// The default writes now, the way every caller expected before the
  /// debounce existed: a user action that awaits this gets its durability
  /// back before it returns. [coalesce] is for the one hot path — a group
  /// message settling one Transfer per member — where N back-to-back calls
  /// share a single write instead of rewriting the file N times.
  Future<void> _persistHistory({bool coalesce = false}) {
    if (_messages == null) return Future<void>.value();
    final waiter = Completer<void>();
    _persistWaiters.add(waiter);
    _persistTimer?.cancel();
    _persistTimer = null;
    // Once [close] has run its flush there is no timer left to fire, so a
    // settle landing during teardown writes immediately rather than
    // scheduling a debounce nobody will ever run.
    if (coalesce && !_closed) {
      _persistTimer = Timer(_persistDebounce, () {
        _persistTimer = null;
        unawaited(_flushPersist());
      });
    } else {
      unawaited(_flushPersist());
    }
    return waiter.future;
  }

  /// Performs the write [_persistHistory] callers are waiting on.
  Future<void> _flushPersist() async {
    final waiters = List<Completer<void>>.of(_persistWaiters);
    _persistWaiters.clear();
    try {
      final store = _messages;
      if (store == null) return;
      if (_history.isEmpty &&
          _reading.isEmpty &&
          _unsent.isEmpty &&
          _groups.isEmpty &&
          _groupOutbox.isEmpty) {
        await store.remove();
      } else {
        await saveConversation(
          StoredConversation(
            messages: _history,
            reading: _reading,
            unsent: _unsent,
            groups: _groups.values.toList(),
            groupOutbox: _groupOutbox,
          ),
          store,
        );
      }
    } on Object catch (error) {
      _notice('the conversation could not be saved: $error');
    } finally {
      for (final waiter in waiters) {
        if (!waiter.isCompleted) waiter.complete();
      }
    }
  }

  /// Whether the conversation is kept between runs at all.
  bool get remembersConversation => _messages != null;

  /// [tracked] as the message that will be remembered.
  MessageRecord _recordOf(_Tracked tracked) {
    final transfer = tracked.transfer;
    return MessageRecord(
      peer: tracked.author ?? tracked.peer,
      id: tracked.messageId ?? transfer.id,
      direction: transfer.direction,
      kind: tracked.shownKind ?? transfer.kind,
      at: tracked.at,
      settledAt: tracked.settledAt,
      state: transfer.state,
      names: _namesOf(tracked),
      totalBytes: transfer.totalBytes,
      text: _textOf(tracked),
      localPath: tracked.localPath,
      appOwned: tracked.appOwned,
      group: tracked.group,
      mentions: tracked.mentions,
    );
  }

  /// A queued draft, as a UI renders it.
  ///
  /// Drawn as an outgoing message that ended in [TransferState.failed] —
  /// the settled state that keeps a progress bar and a cancel button from
  /// appearing for something that never moved — with [TransferView.unsent]
  /// set so a conversation knows the marker it wears is a resend offer
  /// rather than a report of a broken send. Everything else is the draft
  /// itself: what was written, when it was tried, and where its bytes are.
  TransferView _viewOfUnsent(UnsentMessage message) => TransferView(
    id: message.id,
    direction: TransferDirection.outgoing,
    kind: message.kind,
    peer: message.peer,
    at: message.at,
    settledAt: null,
    state: TransferState.failed,
    transferredBytes: 0,
    totalBytes: message.totalBytes,
    names: message.names,
    text: message.text,
    localPath: message.localPath,
    appOwned: message.appOwned,
    offer: null,
    send: null,
    unsent: true,
  );

  /// A remembered message, as a UI renders it.
  ///
  /// The live parts are absent because they no longer exist: this message
  /// belonged to a Session that ended with an earlier run of the program, and
  /// there is nothing left to answer or to stop. Everything else is either
  /// stored or implied by the ending — a settled Transfer has every accepted
  /// byte, which is why the fraction below is one rather than derived.
  TransferView _viewOfRecord(MessageRecord record, Map<String, int> owed) {
    final self = _local?.profile.self;
    return TransferView(
      id: record.id,
      direction: record.direction,
      kind: record.kind,
      peer: record.peer,
      at: record.at,
      settledAt: record.settledAt,
      state: record.state,
      transferredBytes: record.totalBytes,
      totalBytes: record.totalBytes,
      names: record.names,
      text: record.text,
      localPath: record.localPath,
      appOwned: record.appOwned,
      offer: null,
      send: null,
      group: record.group,
      mentions: record.mentions,
      mentionsMe: self != null && record.mentions.contains(self),
      groupOwed: _owedOf(owed, record.group, record.id),
    );
  }

  /// What names [tracked]'s message for as long as it is remembered.
  String _handleOf(_Tracked tracked) {
    final group = tracked.group;
    if (group != null) {
      return groupMessageHandle(
        group,
        tracked.author ?? tracked.peer,
        tracked.messageId ?? tracked.transfer.id,
      );
    }
    return messageHandle(tracked.peer, tracked.transfer.id);
  }

  void _notice(String message) {
    _notices.add(message);
    _notify();
  }

  void _notify() {
    if (_changes.isClosed) return;
    _changes.add(null);
  }

  ClipboardMirror get _mirror {
    final mirror = _clipboard;
    if (mirror == null) {
      throw StateError('start() has not completed yet');
    }
    return mirror;
  }

  LocalProfile _requireLocal() {
    final local = _local;
    if (local == null) throw StateError('start() has not completed yet');
    return local;
  }

  PairingService _requirePairing() {
    final pairing = _pairing;
    if (pairing == null) throw StateError('start() has not completed yet');
    return pairing;
  }

  LinkManager _requireManager() {
    final manager = _manager;
    if (manager == null) {
      throw const AppStateException(AppRefusal.notPaired);
    }
    return manager;
  }
}

/// A Session with the layers wired on top of it.
final class _WiredSession {
  _WiredSession({required this.session, required this.engine});

  final ManagedSession session;
  final TransferEngine engine;
  final List<StreamSubscription<Object?>> _subscriptions = [];

  void watch(StreamSubscription<Object?> subscription) =>
      _subscriptions.add(subscription);

  Future<void> dispose() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    await engine.close();
  }
}

/// One item's bytes on their way to the name they will keep.
///
/// A received file has two names: the one it wears while its bytes are crossing
/// — [staged], which this Device made up and which says it is unfinished — and
/// the one it ends up under, decided when the bytes have been verified. Keeping
/// both here, rather than recomputing the second, is what makes the rename a
/// single step with nothing to re-derive in between.
final class _Landing {
  _Landing({
    required this.sink,
    required this.staged,
    required this.directory,
    required this.name,
  });

  /// Where the bytes are being written.
  final PayloadSink sink;

  /// The file they are being written into.
  final File staged;

  /// The folder that will hold the finished file — a subdirectory of the one
  /// the offer was accepted into when the item's name carried a path, that
  /// folder itself when it did not.
  final Directory directory;

  /// The item's name inside [directory], already sanitised; numbering for a
  /// clash is still decided by [incomingPathFor] when the bytes land.
  final String name;
}

/// A Transfer and the Device it is with.
final class _Tracked {
  _Tracked(
    this.transfer,
    this.peer, {
    required this.at,
    this.localPath,
    this.appOwned = false,
    this.group,
    this.messageId,
    this.author,
    this.mentions = const [],
    this.body,
    this.shownKind,
  });

  final Transfer transfer;
  final Fingerprint peer;

  /// The group this Transfer's message belongs to, or null for a direct one.
  ///
  /// Set only for `group` and `groupCtl` payloads. [peer] stays the wire
  /// peer — the member this copy was sent to or arrived from — while
  /// [author] is the member the message is *from*, which is what the
  /// conversation and the record show.
  final String? group;

  /// The sender-minted message id, for a group message.
  final String? messageId;

  /// Who the group message is from: the wire peer for an incoming copy, this
  /// Device for an outgoing one. Null for a direct message, where [peer]
  /// already answers the question.
  final Fingerprint? author;

  /// The members a group message @-mentions.
  final List<Fingerprint> mentions;

  /// The inner body of a group chat message — its text or emoji payload —
  /// or null for a kind that carries none and for a management operation,
  /// whose body is the operation itself.
  final String? body;

  /// The kind the message is shown as: the envelope's inner kind for a chat
  /// message, `groupCtl` for an operation, null for a direct message where
  /// the wire kind already is the shown kind.
  final PayloadKind? shownKind;

  /// When this Transfer was first tracked.
  ///
  /// Read once, at the moment the Transfer enters the conversation, from the
  /// controller's own clock. The engine's `Transfer` carries no time of its
  /// own — it is a protocol object and a protocol object has no business
  /// knowing what a wall clock says — so this is where "when was this said"
  /// is decided, and a conversation list that wants to print a time reads it
  /// from here rather than inventing one at render time.
  final DateTime at;

  /// When this Transfer ended, or null while it is still going.
  ///
  /// Written once, from the controller's clock, at the moment the Transfer
  /// settles. A duration is the one thing a finished Transfer has to say that
  /// nothing else does, and it cannot be recovered after the fact: the engine
  /// keeps no time of its own, so the interval needs both of its ends stored.
  DateTime? settledAt;

  /// Where this Transfer's bytes live on *this* machine, once they do.
  ///
  /// It answers two questions, and they have different rules about when it can
  /// be believed. A conversation draws an image from it, so a *received* image
  /// is given a path only when every byte is present — a path still being
  /// written to would draw half a picture or fail outright. A "show me where
  /// this went" action resolves it to a folder, so a received file names the
  /// first item that landed and a file the user sent names the file they chose.
  /// Null for a text or clipboard Transfer, which has no file, and for a
  /// multi-item send, whose sources do not have to name a path.
  String? localPath;

  /// Whether [localPath] names a temporary file this application created.
  bool appOwned;

  /// Whether the user removed this message from the conversation.
  ///
  /// Set by [deleteMessage], which drops the message from the live list and
  /// the history at once. A Transfer that is still in flight outlives that —
  /// the engine owns it until it ends, and this wrapper is one of the places
  /// that reaches it from — so the flag is what keeps the ending of a deleted
  /// message from putting it back on screen. Nothing else reads it: a message
  /// deleted after it settled is simply gone, and the callback that would have
  /// archived it has already run.
  bool dismissed = false;
}

/// What is known about one peer, gathered from every source before being
/// reduced to a [PeerView].
final class _PeerFacts {
  _PeerFacts(this.fingerprint);

  final Fingerprint fingerprint;
  String? alias;
  DevicePlatform? platform;
  String? address;
  int? sessionPort;
  int? pairingPort;
  DateTime? lastSeen;
  bool connected = false;

  /// Whether Discovery placed this Device, i.e. whether [alias] and [platform]
  /// were read from a beacon this Device announced rather than from a memory.
  ///
  /// The distinction exists because a beacon is re-sent every few seconds and a
  /// handshake never is. Anything a Session pinned at connect time is older
  /// than the freshest beacon by construction, so the two cannot be ranked by
  /// "which loop ran last" — this records which one actually knows more.
  bool fromDiscovery = false;
}
