import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:local_transfer/app/app.dart';
import 'package:local_transfer/core/core.dart';
import 'package:test/test.dart';

import '../support/harness.dart';

/// One Device under test: the controller and the seams it was handed.
///
/// The seams are the in-memory ones — a profile store, a system clipboard, and
/// a shared beacon hub — so two of these run in one process. Everything below
/// the seams is the real thing: a real `ServerSocket`, a real handshake, real
/// sealed records. That is the point of the app layer being plain Dart.
final class TestDevice {
  TestDevice(this.controller, this.clipboard);

  final LocalTransferController controller;
  final MemorySystemClipboard clipboard;

  /// Offers this Device has been asked to answer, in arrival order.
  final List<IncomingTransfer> offers = [];

  Fingerprint get fingerprint => controller.self.fingerprint;

  /// Starts recording offers, the way a UI would by rendering them.
  void recordOffers() => controller.incoming.listen(offers.add);
}

/// A [MessageStore] that remembers every save it was asked for.
///
/// The conversation is written out on a schedule nobody looks at, so "how
/// many times was it written" is a question a test can only answer by
/// counting. The store underneath is the in-memory one: what is being
/// measured is the controller's restraint, not the file format.
final class CountingMessageStore implements MessageStore {
  /// Wraps [inner], forwarding everything and counting the saves.
  CountingMessageStore(this.inner);

  /// Where the saves go.
  final MessageStore inner;

  /// Every map handed to [save], in order.
  final List<Map<String, Object?>> saves = [];

  @override
  Future<Map<String, Object?>?> load() => inner.load();

  @override
  Future<void> save(Map<String, Object?> json) async {
    saves.add(json);
    await inner.save(json);
  }

  @override
  Future<void> remove() => inner.remove();
}

/// Sockets that can be made to swallow everything written to them.
///
/// This is what a lost route looks like to a TCP connection: the socket is
/// open, the bytes reach the operating system and go nowhere, and nothing is
/// ever closed. A closed socket reports itself, so the black hole cannot be
/// produced by closing one.
final class _BlackHoleSockets {
  final List<_BlackHoleSocket> _sockets = [];

  /// Wraps a socket so that it can be black-holed later.
  ByteTransport wrap(Socket socket) {
    final wrapped = _BlackHoleSocket(socket);
    _sockets.add(wrapped);
    return wrapped;
  }

  /// Makes every wrapped socket dark.
  ///
  /// Both ends of the pair go dark, because a dialed connection is wrapped
  /// like any other: the test has to mean what it says on both sides.
  void blackHole() {
    for (final socket in _sockets) {
      socket.dropped = true;
    }
  }
}

final class _BlackHoleSocket implements ByteTransport {
  _BlackHoleSocket(this._socket) {
    _socket.listen(
      (bytes) {
        if (dropped) return;
        _incoming.add(bytes);
      },
      onDone: () {
        if (!_incoming.isClosed) _incoming.close();
        _complete();
      },
    );
  }

  final Socket _socket;
  final StreamController<List<int>> _incoming = StreamController<List<int>>();
  final Completer<void> _closed = Completer<void>();

  /// Whether the socket is dark: what is written goes nowhere, and nothing
  /// that arrives is delivered either.
  bool dropped = false;

  @override
  Stream<List<int>> get incoming => _incoming.stream;

  @override
  void add(List<int> bytes) {
    if (dropped) return;
    _socket.add(bytes);
  }

  @override
  Future<void> get done => _closed.future;

  @override
  Future<void> close() async {
    _socket.destroy();
    if (!_incoming.isClosed) await _incoming.close();
    _complete();
    await done;
  }

  void _complete() {
    if (!_closed.isCompleted) _closed.complete();
  }
}

/// A network that can be taken down and brought back.
///
/// While it is down every dial fails, the way a dial fails when there is no
/// route to the peer. Nothing announces that the network is back: the only
/// thing that can notice is whatever keeps trying.
final class _DownNetwork {
  bool _up = true;

  /// Whether the network is up.
  bool get isUp => _up;

  /// Takes the network down.
  void goDown() => _up = false;

  /// Brings the network back.
  void goUp() => _up = true;

  /// Dials a peer, failing while the network is down.
  Future<Socket> dial(String host, int port) async {
    if (!_up) {
      throw const SocketException('the network is down');
    }
    return Socket.connect(host, port);
  }
}

/// Brings a Device up on [transport], with an ephemeral port for everything.
Future<TestDevice> startDevice(
  BeaconTransport transport,
  String alias, {
  int sessionListenPort = 0,
  int pairingPort = 0,
  ClipboardMode clipboardMode = ClipboardMode.off,
  String? defaultIncomingDirectory,
  MessageStore? messageStore,
  ProfileStore? store,
  Duration keepAliveInterval = defaultKeepAliveInterval,
  Duration keepAliveTimeout = defaultKeepAliveTimeout,
  ByteTransport Function(Socket socket)? wrapSocket,
  Future<Socket> Function(String host, int port)? dialSocket,
  Future<ByteTransport> Function(String host, int port)? pairDialTransport,
  Future<DiscoveredPeer?> Function(String host)? addressProbe,
  DateTime Function()? clock,
}) async {
  final clipboard = MemorySystemClipboard();
  final controller = LocalTransferController(
    store: store ?? MemoryProfileStore(),
    beaconTransport: transport,
    clipboard: clipboard,
    alias: alias,
    // Port 0 for both, so several Devices run on one host and a test never
    // fights another test over a fixed port.
    sessionListenPort: sessionListenPort,
    pairingPort: pairingPort,
    clipboardMode: clipboardMode,
    // Null unless a test says otherwise, and null is a real answer here: a
    // platform that offers no folder is the one case where an image is still
    // asked about rather than filed on arrival.
    defaultIncomingDirectory: defaultIncomingDirectory,
    // Null as well by default, which is what every other test in this file
    // wants: with no store there is no conversation to keep, and the live
    // list is the whole of it. A test about history hands in a store it keeps,
    // and then stands a second Device up over the same one — which is a
    // restart, as far as the conversation is concerned.
    messageStore: messageStore,
    keepAliveInterval: keepAliveInterval,
    keepAliveTimeout: keepAliveTimeout,
    wrapSocket: wrapSocket,
    dialSocket: dialSocket,
    pairingDialTransport: pairDialTransport,
    addressProbe: addressProbe,
    clock: clock,
  );
  await controller.start();
  addTearDown(controller.close);
  final device = TestDevice(controller, clipboard);
  device.recordOffers();
  return device;
}

/// Waits for two Devices on one beacon hub to establish trust and connect.
///
/// Discovery and the controller do the whole exchange. There is no request to
/// answer or confirmation to issue at this layer; that is the behaviour this
/// helper is meant to exercise.
Future<void> pairUp(TestDevice host, TestDevice guest) async {
  await until(
    () => host.controller.isPaired && guest.controller.isPaired,
    description: 'both Devices to connect automatically',
    timeout: const Duration(seconds: 25),
  );
  await until(
    () =>
        host.controller.isServing &&
        guest.controller.isServing &&
        host.controller.sessions.isNotEmpty &&
        guest.controller.sessions.isNotEmpty,
    description: 'both Devices to serve Sessions and connect',
  );
  // A Pairing rebuilds the Session layer. Waiting only for the first Session
  // that appears can catch the one belonging to the old layer just before it
  // is replaced.
  await Future<void>.delayed(const Duration(milliseconds: 300));
  expect(
    host.controller.sessions,
    isNotEmpty,
    reason: 'the automatically opened Session must stay open',
  );
  expect(guest.controller.sessions, isNotEmpty);
}

/// Establishes trust without Discovery, for a test that deliberately keeps the
/// two Devices on separate beacon networks.
///
/// The receiving controller admits and confirms on its own. The initiating
/// attempt is confirmed here so the helper has returned only when the group is
/// written on both sides.
Future<void> pairDirectly(TestDevice from, TestDevice to) async {
  final port = to.controller.pairingPort;
  expect(port, isNotNull, reason: 'the receiving Device answers Pairing');
  final attempt = await from.controller.pairWith(
    host: InternetAddress.loopbackIPv4.address,
    port: port,
  );
  final outcome = await attempt.confirm();
  expect(outcome.peer.fingerprint, to.fingerprint);
  await until(
    () =>
        from.controller.isPaired &&
        to.controller.isPaired &&
        from.controller.isServing &&
        to.controller.isServing,
    description: 'both Devices to finish the direct Pairing and serve',
  );
}

/// A port nothing is listening on right now, for a Device that must serve a
/// known Session port after Pairing rather than an ephemeral one.
Future<int> freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

/// The beacon answer a unicast probe would have heard from [device].
DiscoveredPeer discoveredFor(
  TestDevice device, {
  int? sessionPort,
  int? pairingPort,
}) => DiscoveredPeer(
  device: DeviceDescriptor(
    fingerprint: device.fingerprint,
    alias: device.controller.self.alias,
    platform: device.controller.self.platform,
    capability: ClipboardCapability.forPlatform(
      device.controller.self.platform,
    ),
    listenPort: sessionPort,
    pairingPort: pairingPort,
  ),
  addresses: [
    PeerAddress(
      address: InternetAddress.loopbackIPv4,
      lastSeen: DateTime.now(),
    ),
  ],
  lastSeen: DateTime.now(),
);

/// A profile already inside a group, for a test that needs a specific roster.
LocalProfile presetProfile({
  required OwnerIdentity identity,
  required String alias,
  required OwnerGroup group,
  required Uint8List secret,
  DevicePlatform platform = DevicePlatform.windows,
}) => LocalProfile(
  identity: identity,
  profile: DeviceProfile(
    self: identity.fingerprint,
    alias: alias,
    platform: platform,
    group: group,
  ),
  groupSecret: secret,
);

/// Persists [local] where [startDevice] will find it.
Future<ProfileStore> storeFor(LocalProfile local) async {
  final store = MemoryProfileStore();
  await saveLocalProfile(local, store);
  return store;
}

/// A Session dial that fails the way an unreachable inbound port fails.
Future<Socket> _blockedSessionDial(String host, int port) =>
    Future<Socket>.error(SocketException('blocked'));

/// A Pairing dial that fails the way an unreachable inbound port fails.
Future<ByteTransport> _blockedPairDial(String host, int port) =>
    Future<ByteTransport>.error(SocketException('blocked'));

/// Opens a Session from [from] to [to], once Discovery has placed [to].
///
/// Tolerates the Session already being up, and tolerates losing the race to get
/// there: since a discovered peer in the Owner Group is connected to
/// automatically, this dial may be a duplicate of one that has just happened,
/// and which of the two ends reaches the LinkManager first is not something a
/// test can or should pin down. Two shapes of "already connected" come back —
/// `AppStateException` when this Device had already wired the peer up, and
/// `HandshakeException` when the peer's dial beat ours to the same Session —
/// and a test that only wants to say "these two are talking" should not have to
/// care which one it got.
Future<void> connect(TestDevice from, TestDevice to) async {
  final target = to.fingerprint;
  await until(
    () =>
        from.controller.sessions.isNotEmpty ||
        from.controller.peers.any(
          (peer) => peer.fingerprint == target && peer.isDiallable,
        ),
    description: '${to.controller.self.alias} to be discovered with a port',
  );
  if (from.controller.sessions.isEmpty) {
    try {
      await from.controller.connect(target);
    } on AppStateException {
      // Already open, as this Device saw it.
    } on HandshakeException {
      // Already open, as the LinkManager saw it: the peer dialled us at the
      // same moment and its Session was established first.
    }
  }
  await until(
    () =>
        from.controller.sessions.isNotEmpty &&
        to.controller.sessions.isNotEmpty,
    description: 'the Session to come up on both Devices',
  );
}

Directory tempDirectory(String prefix) {
  final directory = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });
  return directory;
}

Fingerprint fingerprintOf(String label) =>
    Fingerprint.ofPublicKey(Uint8List.fromList(label.codeUnits));

/// Adds each Device to the other's clipboard-sharing whitelist.
///
/// Pairing alone shares no clipboard: being in the Owner Group says a Device
/// may hold a Session, and the whitelist is the separate, explicit decision to
/// let it read what is copied here. A test about sharing has to make that
/// decision, in both directions, the way two users would.
void shareClipboard(TestDevice a, TestDevice b) {
  a.controller.setClipboardPeer(b.fingerprint, value: true);
  b.controller.setClipboardPeer(a.fingerprint, value: true);
}

void main() {
  group('a Device on its own', () {
    test('starts unpaired, and serves nothing', () async {
      final hub = MemoryBeaconHub();
      final solo = await startDevice(hub.a, 'Solo');

      expect(solo.controller.isPaired, isFalse);
      expect(solo.controller.isServing, isFalse);
      expect(solo.controller.listenPort, isNull);
      expect(solo.controller.sessions, isEmpty);
      expect(solo.controller.self.alias, 'Solo');
      expect(solo.controller.self.groupLength, 1);
      expect(solo.controller.self.capability.canMirrorAtAll, isTrue);
      expect(solo.controller.self.shortFingerprint, isNotEmpty);
    });

    test(
      'has nothing to authenticate a Session with, so dialling is refused',
      () async {
        final hub = MemoryBeaconHub();
        final solo = await startDevice(hub.a, 'Solo');
        await expectLater(
          solo.controller.connect(fingerprintOf('somebody')),
          throwsA(isA<AppStateException>()),
        );
      },
    );

    test('has nothing to send to', () async {
      final hub = MemoryBeaconHub();
      final solo = await startDevice(hub.a, 'Solo');
      await expectLater(
        solo.controller.sendText('anybody there?'),
        throwsA(isA<AppStateException>()),
      );
    });

    test('closing twice is harmless and stops serving', () async {
      final hub = MemoryBeaconHub();
      final solo = await startDevice(hub.a, 'Solo');
      await solo.controller.close();
      await solo.controller.close();
      expect(solo.controller.isServing, isFalse);
      expect(solo.controller.sessions, isEmpty);
    });
  });

  group('the bubble skins', () {
    final gradient = GradientBubbleSkin(
      colors: [0xFFA9DDBB, 0xFF4E9A6E],
      direction: BubbleGradientDirection.vertical,
      ink: BubbleSkinInk.dark,
    );

    test('start unset, and each side keeps its own choice', () async {
      final hub = MemoryBeaconHub();
      final solo = await startDevice(hub.a, 'Solo');

      expect(solo.controller.outgoingBubbleSkin, isNull);
      expect(solo.controller.incomingBubbleSkin, isNull);

      await solo.controller.setBubbleSkin(outgoing: true, skin: gradient);
      expect(solo.controller.outgoingBubbleSkin, gradient);
      expect(solo.controller.incomingBubbleSkin, isNull);

      await solo.controller.setBubbleSkin(outgoing: false, skin: gradient);
      expect(solo.controller.incomingBubbleSkin, gradient);

      await solo.controller.setBubbleSkin(outgoing: true, skin: null);
      expect(solo.controller.outgoingBubbleSkin, isNull);
      expect(solo.controller.incomingBubbleSkin, gradient);
    });

    test('a choice survives a restart over the same profile store', () async {
      final hub = MemoryBeaconHub();
      final store = MemoryProfileStore();
      final first = await startDevice(hub.a, 'Solo', store: store);
      await first.controller.setBubbleSkin(outgoing: true, skin: gradient);
      await first.controller.close();

      // A second Device over the same store is a restart, as far as the
      // profile is concerned: what was chosen has to still be there.
      final second = await startDevice(hub.a, 'Solo', store: store);
      expect(second.controller.outgoingBubbleSkin, gradient);
      expect(second.controller.incomingBubbleSkin, isNull);
    });

    test(
      'importBubbleSkinImage copies the pick into the skin directory',
      () async {
        final hub = MemoryBeaconHub();
        final directory = await Directory.systemTemp.createTemp(
          'bubble-skins-test-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final clipboard = MemorySystemClipboard();
        final controller = LocalTransferController(
          store: MemoryProfileStore(),
          beaconTransport: hub.a,
          clipboard: clipboard,
          alias: 'Solo',
          bubbleSkinDirectory: directory.path,
        );
        await controller.start();
        addTearDown(controller.close);

        final picked = File('${directory.path}/picked.png')
          ..writeAsBytesSync(const [1, 2, 3, 4]);
        // The pick lives outside the skin directory, the way a real picker's
        // answer does: what is stored must be the copy, not this path.
        final stored = await controller.importBubbleSkinImage(picked.path);

        expect(stored, isNotNull);
        expect(stored, isNot(picked.path));
        expect(stored, startsWith(directory.path));
        expect(stored, endsWith('.png'));
        expect(File(stored!).readAsBytesSync(), [1, 2, 3, 4]);
      },
    );

    test('importBubbleSkinImage keeps the picked extension', () async {
      final hub = MemoryBeaconHub();
      final directory = await Directory.systemTemp.createTemp(
        'bubble-skins-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final controller = LocalTransferController(
        store: MemoryProfileStore(),
        beaconTransport: hub.a,
        clipboard: MemorySystemClipboard(),
        alias: 'Solo',
        bubbleSkinDirectory: directory.path,
      );
      await controller.start();
      addTearDown(controller.close);

      final picked = File('${directory.path}/photo.WEBP')
        ..writeAsBytesSync(const [9, 9]);
      final stored = await controller.importBubbleSkinImage(picked.path);
      expect(stored, endsWith('.webp'));
    });

    test(
      'importBubbleSkinImage answers null with nowhere to put the copy',
      () async {
        final hub = MemoryBeaconHub();
        final solo = await startDevice(hub.a, 'Solo');
        // No bubbleSkinDirectory was handed in: the honest answer is "cannot",
        // not a path in a directory that does not exist.
        final picked = File('${Directory.systemTemp.path}/pick.png')
          ..writeAsBytesSync(const [1]);
        addTearDown(() => picked.delete());
        expect(
          await solo.controller.importBubbleSkinImage(picked.path),
          isNull,
        );
      },
    );

    test(
      'importBubbleSkinImage answers null for a pick that is gone',
      () async {
        final hub = MemoryBeaconHub();
        final directory = await Directory.systemTemp.createTemp(
          'bubble-skins-test-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final controller = LocalTransferController(
          store: MemoryProfileStore(),
          beaconTransport: hub.a,
          clipboard: MemorySystemClipboard(),
          alias: 'Solo',
          bubbleSkinDirectory: directory.path,
        );
        await controller.start();
        addTearDown(controller.close);

        expect(
          await controller.importBubbleSkinImage(
            '${directory.path}/never-existed.png',
          ),
          isNull,
        );
      },
    );
  });

  group('automatically connecting two Devices', () {
    test('discovery puts them in one group and starts them serving', () async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');

      await pairUp(alice, bob);

      expect(alice.controller.isPaired, isTrue);
      expect(bob.controller.isPaired, isTrue);
      expect(alice.controller.self.groupLength, 2);
      expect(bob.controller.self.groupLength, 2);
      expect(alice.controller.listenPort, isNotNull);
      expect(
        alice.controller.listenPort,
        isNot(bob.controller.listenPort),
        reason: 'two Devices on one host must not fight over a port',
      );

      // Each Device now knows the other by name, and knows it is in the group.
      await until(
        () => alice.controller.peers.any(
          (peer) => peer.alias == 'Bob' && peer.isInGroup,
        ),
        description: 'Alice to know Bob',
      );
      await until(
        () => bob.controller.peers.any(
          (peer) => peer.alias == 'Alice' && peer.isInGroup,
        ),
        description: 'Bob to know Alice',
      );
    });

    test('both sides discovering together establish one group', () async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');

      await pairUp(alice, bob);

      expect(alice.controller.self.groupLength, 2);
      expect(bob.controller.self.groupLength, 2);
      expect(
        alice.controller.self.groupLength,
        bob.controller.self.groupLength,
        reason: 'simultaneous discovery must not split the pair in two groups',
      );
      await until(
        () =>
            alice.controller.sessions.isNotEmpty &&
            bob.controller.sessions.isNotEmpty,
        description: 'the automatically opened Session to come up',
      );
    });

    test('renaming keeps the group and changes what is announced', () async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);

      await alice.controller.rename('Alice (laptop)');

      expect(alice.controller.self.alias, 'Alice (laptop)');
      expect(
        alice.controller.isPaired,
        isTrue,
        reason: 'a new name must not cost the group',
      );
      expect(alice.controller.self.groupLength, 2);
      await until(
        () => alice.controller.isServing,
        description: 'Alice to serve again under her new name',
      );
      // 这条断言盯的不只是「Bob 收到广播了」，而是**谁赢**：Bob 与 Alice 之间
      // 那条 Session 的握手是在改名之前做的，握手里的名字**在 Session 活着期间
      // 不会变**。所以只要那条 Session 还挂着，一个「后写的来源覆盖先写的」的
      // 合并顺序就会把 Alice 的新名字盖回旧名字，而 Bob 会一直显示旧名。
      // 这条用例因此在 Session 恰好先掉线时绿、恰好后掉线时红 —— 红才是真相，
      // 别把它当环境抖动放过去。
      await until(
        () =>
            bob.controller.peers.any((peer) => peer.alias == 'Alice (laptop)'),
        description: 'Bob to hear the new name',
      );
    });

    test('a Remark renames the peer on this Device only', () async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);

      alice.controller.setPeerRemark(bob.fingerprint, 'Bob (work)');

      final view = alice.controller.peers.firstWhere(
        (peer) => peer.fingerprint == bob.fingerprint,
      );
      expect(view.remark, 'Bob (work)');
      expect(view.displayName, 'Bob (work)');
      // And nothing about it reaches the wire: Bob's own view of Alice is
      // untouched, because a Remark is this Device's label, not an announced
      // name.
      final bobView = bob.controller.peers.firstWhere(
        (peer) => peer.fingerprint == alice.fingerprint,
      );
      expect(bobView.remark, isNull);
      expect(bobView.displayName, isNot('Bob (work)'));
    });
  });

  group('binding the Session listener', () {
    test(
      'falls back to a free port when the preferred one cannot be bound',
      () async {
        final hub = MemoryBeaconHub();
        final blocker = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
        addTearDown(blocker.close);
        final blockedPort = blocker.port;

        // Pair first, so the Device that hits the blocked port is one that
        // has a group secret — the case that used to be fatal, because a
        // paired Device binds the Session port while starting.
        final alice = await startDevice(hub.a, 'Alice');
        final bobStore = MemoryProfileStore();
        final bob = await startDevice(hub.b, 'Bob', store: bobStore);
        await pairUp(alice, bob);

        // Bob restarts with the blocked port as its preference. The old
        // Bob is gone; the new one answers on a port of its own.
        await bob.controller.close();
        final bobAgain = await startDevice(
          hub.b,
          'Bob',
          store: bobStore,
          sessionListenPort: blockedPort,
        );
        final fallbackPort = bobAgain.controller.listenPort;

        expect(fallbackPort, isNotNull);
        expect(fallbackPort, isNot(blockedPort));
        expect(
          bobAgain.controller.notices,
          contains(
            'session port $blockedPort could not be bound; '
            'listening on $fallbackPort instead',
          ),
        );

        // And the pair still reaches each other on the port that was
        // actually bound: a fallback that only avoided the crash would
        // leave two Devices that can see each other and never talk.
        await until(
          () =>
              alice.controller.sessions.isNotEmpty &&
              bobAgain.controller.sessions.isNotEmpty,
          description: 'Discovery to reconnect the pair on the fallback port',
        );
      },
    );
  });

  group('binding the Pairing listener', () {
    test(
      'falls back to a free port and advertises where it is answering',
      () async {
        final hub = MemoryBeaconHub();
        final blocker = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
        addTearDown(blocker.close);
        final blockedPort = blocker.port;

        final alice = await startDevice(
          hub.a,
          'Alice',
          pairingPort: blockedPort,
        );
        final fallbackPort = alice.controller.pairingPort;

        expect(fallbackPort, isNotNull);
        expect(fallbackPort, isNot(blockedPort));
        expect(
          alice.controller.notices,
          contains(
            'automatic connection port $blockedPort could not be bound; '
            'listening on $fallbackPort instead',
          ),
        );

        final bob = await startDevice(hub.b, 'Bob');
        await until(
          () => bob.controller.peers.any(
            (peer) =>
                peer.fingerprint == alice.fingerprint &&
                peer.pairingPort == fallbackPort,
          ),
          description: 'Bob to learn the Pairing fallback port from Discovery',
        );

        await pairUp(alice, bob);

        expect(alice.controller.isPaired, isTrue);
        expect(bob.controller.isPaired, isTrue);
      },
    );
  });

  group('transfers between two paired Devices', () {
    late MemoryBeaconHub hub;
    late TestDevice alice;
    late TestDevice bob;

    setUp(() async {
      hub = MemoryBeaconHub();
      alice = await startDevice(hub.a, 'Alice');
      bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);
      await connect(alice, bob);
    });

    test('text travels, and both sides settle', () async {
      final sent = await alice.controller.sendText('hello from Alice');
      expect(sent.text, 'hello from Alice');

      // Nothing is offered for a decision: text is answered on arrival, so it
      // never reaches the stream a UI draws its prompts from.
      await until(
        () => sent.state.isSettled,
        description: 'the text to settle on both sides',
      );
      expect(
        bob.offers,
        isEmpty,
        reason: 'text is not a question, so nothing is offered',
      );

      await until(
        () => bob.controller.transfers.isNotEmpty,
        description: 'Bob to record the text',
      );
      final received = bob.controller.transfers.single;
      expect(received.kind, PayloadKind.text);
      expect(received.text, 'hello from Alice');
      expect(received.direction, TransferDirection.incoming);
      expect(received.state, TransferState.completed);
      expect(
        received.needsDecision,
        isFalse,
        reason: 'nothing about a text needs deciding',
      );
      expect(received.offer, isNull);
      expect(received.peer, alice.fingerprint);
      expect(alice.controller.transfers.single.peer, bob.fingerprint);
      expect(sent.state, TransferState.completed);
    });

    test('an emoji travels as its own message kind', () async {
      final sent = await alice.controller.sendEmoji('🙂');

      await until(
        () => sent.state.isSettled && bob.controller.transfers.isNotEmpty,
        description: 'the emoji to settle on both Devices',
      );
      final received = bob.controller.transfers.single;
      expect(received.kind, PayloadKind.emoji);
      expect(received.text, '🙂');
      expect(received.state, TransferState.completed);
      expect(received.needsDecision, isFalse);
    });

    test('text arrives with nothing written to disk', () async {
      // The whole reason text needs no prompt: there is no answer to give.
      // Accepting one opens no sink and names no directory, so an offer of text
      // is settled by the controller alone.
      final sent = await alice.controller.sendText('no files here');
      await until(
        () => sent.state.isSettled,
        description: 'the text to settle',
      );

      final received = bob.controller.transfers.single;
      expect(received.kind, PayloadKind.text);
      // A text offer's item carries its body inline, so it has no digest and
      // therefore no byte stream to write anywhere.
      for (final name in received.names) {
        expect(name, isNotEmpty);
      }
      expect(received.totalBytes, greaterThan(0));
      expect(received.transferredBytes, received.totalBytes);
    });

    test('a file arrives byte for byte, across several chunks', () async {
      final home = tempDirectory('local-transfer-out-');
      final source = File('${home.path}${Platform.pathSeparator}payload.bin');
      // Larger than one chunk, so this exercises framing and reassembly and
      // not just a single message.
      final bytes = Uint8List.fromList(
        List.generate(200 * 1024, (index) => (index * 31) % 256),
      );
      source.writeAsBytesSync(bytes);

      final sent = await alice.controller.sendFile(source);

      await until(
        () => bob.offers.isNotEmpty,
        description: 'Bob to be offered the file',
      );
      final offer = bob.offers.single;
      expect(offer.kind, PayloadKind.file);
      final item = offer.items.single;
      expect(item.name, 'payload.bin');
      expect(item.size, bytes.length);
      expect(item.hasDigest, isTrue);
      expect(bob.controller.transfers.single.names, ['payload.bin']);

      final incoming = tempDirectory('local-transfer-in-');
      await bob.controller.acceptInto(offer, incoming);
      final written = File(
        '${incoming.path}${Platform.pathSeparator}payload.bin',
      );
      // The file appears once its bytes have been verified and moved out of the
      // staging name the receive wrote them under.
      await until(
        () =>
            offer.state == TransferState.completed &&
            sent.state == TransferState.completed &&
            written.existsSync(),
        description: 'both sides to settle as completed and the file to land',
      );

      expect(written.readAsBytesSync(), bytes);
      expect(
        incoming.listSync().map((entry) => fileNameOf(entry.path)),
        ['payload.bin'],
        reason:
            'the staging name the bytes were written under is gone once '
            'they have a name of their own',
      );
    });

    test('a folder arrives as its tree, in one Transfer', () async {
      // The whole of what a folder send promises: one offer, the directories
      // rebuilt under the name the sender gave the root, and every byte
      // verified exactly as a single file's would be.
      final home = tempDirectory('local-transfer-folder-out-');
      final folder = Directory('${home.path}${Platform.pathSeparator}trip');
      File('${folder.path}${Platform.pathSeparator}notes.txt')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('flat');
      final nested = File(
        '${folder.path}${Platform.pathSeparator}photos${Platform.pathSeparator}beach.jpg',
      )..parent.createSync(recursive: true);
      nested.writeAsStringSync('pixels');
      // An empty directory travels as nothing: the wire has no way to say
      // "this is a directory", so it is the files' names that carry the tree.
      Directory('${folder.path}${Platform.pathSeparator}empty')
          .createSync(recursive: true);

      final sent = await alice.controller.sendFolder(folder);

      await until(
        () => bob.offers.isNotEmpty,
        description: 'Bob to be offered the folder',
      );
      final offer = bob.offers.single;
      expect(offer.kind, PayloadKind.file);
      expect(
        offer.items.map((item) => item.name),
        containsAll(['trip/notes.txt', 'trip/photos/beach.jpg']),
      );
      expect(offer.items, hasLength(2));

      final incoming = tempDirectory('local-transfer-folder-in-');
      await bob.controller.acceptInto(offer, incoming);
      await until(
        () =>
            offer.state == TransferState.completed &&
            sent.state == TransferState.completed &&
            File(
              '${incoming.path}${Platform.pathSeparator}trip${Platform.pathSeparator}photos${Platform.pathSeparator}beach.jpg',
            ).existsSync(),
        description: 'both sides to settle and the tree to land',
      );

      final landed = File(
        '${incoming.path}${Platform.pathSeparator}trip${Platform.pathSeparator}notes.txt',
      );
      expect(landed.readAsStringSync(), 'flat');
      // Nothing staged is left behind, and the empty source directory never
      // became an empty directory on the far side.
      expect(
        Directory(
          '${incoming.path}${Platform.pathSeparator}trip${Platform.pathSeparator}empty',
        ).existsSync(),
        isFalse,
      );
      expect(
        incoming
            .listSync(recursive: true)
            .whereType<File>()
            .map((file) => fileNameOf(file.path)),
        isNot(contains(endsWith('.part'))),
      );
    });

    test('a receive that dies leaves no file, and frees its name', () async {
      // Writing straight to the final name made a dead Transfer look like a
      // received file: an empty "report.pdf" nobody could open, and — worse —
      // an occupied name, so the next attempt at the same file came out as
      // "report (2).pdf" beside it. The bytes are staged under a name of this
      // Device's own making now, and a Transfer that dies takes that name with
      // it.
      final home = tempDirectory('local-transfer-abandon-out-');
      final source = File('${home.path}${Platform.pathSeparator}report.pdf');
      // Several chunks, so the receive is genuinely still in flight when it is
      // given up on rather than a race this test might lose.
      final bytes = Uint8List.fromList(
        List<int>.generate(2 * 1024 * 1024, (index) => (index * 13) % 256),
      );
      source.writeAsBytesSync(bytes);

      final sent = await alice.controller.sendFile(source);
      await until(
        () => bob.offers.isNotEmpty,
        description: 'Bob to be offered the file',
      );
      final offer = bob.offers.single;

      final incoming = tempDirectory('local-transfer-abandon-in-');
      await bob.controller.acceptInto(offer, incoming);
      // Give up at once, which is what a cancel from either end looks like from
      // this side of the wire.
      await offer.cancel();
      // The outcomes, not the states: the sender finishing with the Transfer is
      // what releases the handle on the file it was sending, and a state that
      // has settled does not promise that yet.
      await Future.wait([offer.outcome, sent.outcome]);
      expect(offer.state, TransferState.cancelled);
      await until(
        () => incoming.listSync().isEmpty,
        description: 'the half-written file to be cleared away',
      );

      // Retry the same file. The name it asks for is still free, which is what
      // the staging name bought.
      final retry = await alice.controller.sendFile(source);
      await until(
        () => bob.offers.length == 2,
        description: 'Bob to be offered it again',
      );
      await bob.controller.acceptInto(bob.offers.last, incoming);
      final published = File(
        '${incoming.path}${Platform.pathSeparator}report.pdf',
      );
      await until(
        () => published.existsSync(),
        description: 'the retry to land',
      );
      await retry.outcome;
      expect(retry.state, TransferState.completed);

      expect(incoming.listSync().map((entry) => fileNameOf(entry.path)), [
        'report.pdf',
      ], reason: 'the attempt that never arrived must not occupy the name');
      expect(published.readAsBytesSync(), bytes);
    });

    test('a received picture keeps a path worth drawing', () async {
      // The conversation draws an image message from `localPath`, and an image
      // arrives in two halves: the offer first (no bytes, nothing to draw) and
      // the bytes only once the user has answered. This is the join between
      // them — a landed picture that no longer had a path would be a bubble
      // showing a file name for the rest of the conversation's life.
      final home = tempDirectory('local-transfer-picture-out-');
      final source = File('${home.path}${Platform.pathSeparator}photo.png');
      final bytes = Uint8List.fromList(
        List<int>.generate(64, (index) => (index * 5) % 256),
      );
      source.writeAsBytesSync(bytes);

      await alice.controller.sendImage(source);

      await until(
        () => bob.offers.isNotEmpty,
        description: 'Bob to be offered the picture',
      );
      final offer = bob.offers.single;
      expect(offer.kind, PayloadKind.image);
      expect(
        bob.controller.transfers.single.localPath,
        isNull,
        reason: 'the bytes have not arrived, so there is nothing to draw yet',
      );

      final incoming = tempDirectory('local-transfer-picture-in-');
      await bob.controller.acceptInto(offer, incoming);
      expect(
        bob.controller.transfers.single.localPath,
        isNull,
        reason:
            'the answer is on the wire but the bytes are not here yet, so '
            'a path now would name a file that is empty or half written',
      );
      await until(
        () =>
            offer.state == TransferState.completed &&
            bob.controller.transfers.single.localPath != null,
        description: 'the picture to land under its own name',
      );

      final landed = bob.controller.transfers.single.localPath;
      expect(landed, isNotNull, reason: 'the receiver now has a picture');
      expect(File(landed!).readAsBytesSync(), bytes);
      // And the sender's own bubble points at the file it was asked to send,
      // which is what makes both sides of the conversation draw the same thing.
      expect(alice.controller.transfers.single.localPath, source.path);
    });

    test('a refused offer is reported to the sender', () async {
      // A file, because it is the kind that still waits: text is accepted on
      // arrival and so can never be refused.
      final home = tempDirectory('local-transfer-out-');
      final source = File('${home.path}${Platform.pathSeparator}unwanted.bin');
      source.writeAsBytesSync([for (var i = 0; i < 64; i++) i]);
      final sent = await alice.controller.sendFile(source);

      await until(
        () => bob.offers.isNotEmpty,
        description: 'Bob to be offered the file',
      );

      await bob.controller.reject(bob.offers.single, RejectionReason.declined);

      await until(
        () => sent.state.isSettled,
        description: 'Alice to hear the refusal',
      );
      expect(await sent.outcome, isA<TransferRejected>());
      expect(bob.controller.transfers.single.state, TransferState.rejected);
    });

    test(
      'a peer this Device never learned an address for cannot be dialled',
      () async {
        await expectLater(
          alice.controller.connect(fingerprintOf('a stranger')),
          throwsA(isA<AppStateException>()),
        );
      },
    );

    test('a file is not accepted on the user behalf', () async {
      final home = tempDirectory('local-transfer-out-');
      final source = File('${home.path}${Platform.pathSeparator}waiting.bin');
      source.writeAsBytesSync([for (var i = 0; i < 64; i++) i]);
      final sent = await alice.controller.sendFile(source);

      await until(
        () => bob.offers.isNotEmpty,
        description: 'Bob to be offered a Transfer',
      );
      // Nothing has moved on Bob's side: the bytes are the sender's problem
      // until the user says yes, and where they land is the user's to say.
      expect(bob.offers.single.state, TransferState.awaitingDecision);
      expect(bob.offers.single.transferredBytes, 0);
      expect(bob.controller.transfers.single.needsDecision, isTrue);

      // Refused before this test ends, so the sender lets go of the file it is
      // holding open: an undecided Transfer keeps the source handle, and the
      // teardown that deletes the directory would then fail on Windows.
      // `outcome` is awaited rather than a state, because it is the sender
      // finishing with the Transfer — which is what releases the handle — and
      // not merely the state it lands in.
      final offered = bob.offers.single;
      await bob.controller.reject(offered);
      await sent.outcome;
      expect(offered.state.isSettled, isTrue);
    });

    test('text is accepted on the arrival, and never offered', () async {
      // The other half of the same rule, stated from the other side: what the
      // user would have been asked about text is a question with no answer, so
      // the controller answers it and no prompt is ever drawn.
      final sent = await alice.controller.sendText('goes straight through');
      await until(
        () =>
            sent.state.isSettled &&
            bob.controller.transfers.isNotEmpty &&
            bob.controller.transfers.single.state.isSettled,
        description: 'the text to settle on both Devices',
      );

      expect(bob.offers, isEmpty, reason: 'there was nothing to ask');
      expect(bob.controller.transfers.single.state, TransferState.completed);
      expect(bob.controller.transfers.single.offer, isNull);
    });

    test('an image with nowhere to go is asked about after all', () async {
      // An image is the case that looks like a file and behaves like a text: it
      // does stream bytes and does land on disk, but the folder is not a
      // question the arrival raises — it is a setting this Device already has.
      // Both Devices here were started with no default folder, which is the one
      // configuration where that stops being true, so this test is the fallback:
      // with nowhere to write, the picture is asked about like a file.
      final home = tempDirectory('local-transfer-image-out-');
      final source = File('${home.path}${Platform.pathSeparator}photo.png');
      source.writeAsBytesSync(
        List<int>.generate(24, (index) => (index * 3) % 256),
      );

      final sent = await alice.controller.sendImage(source);

      await until(
        () => bob.offers.isNotEmpty,
        description: 'Bob to be asked about the picture',
      );
      expect(bob.offers.single.kind, PayloadKind.image);
      expect(bob.controller.transfers.single.needsDecision, isTrue);

      final inbox = tempDirectory('local-transfer-image-in-');
      await bob.controller.acceptInto(bob.offers.single, inbox);
      await until(
        () => sent.state == TransferState.completed,
        description: 'the transfer to finish once it is answered',
      );
    });
  });

  group('an image with somewhere to go', () {
    late MemoryBeaconHub hub;
    late TestDevice alice;
    late TestDevice bob;
    late Directory inbox;

    setUp(() async {
      hub = MemoryBeaconHub();
      inbox = tempDirectory('local-transfer-image-inbox-');
      alice = await startDevice(hub.a, 'Alice');
      // Bob is told where things go, the way the Windows build is told
      // Downloads. That is the whole difference between an image and a file: an
      // image has an answer already and a file does not.
      bob = await startDevice(
        hub.b,
        'Bob',
        defaultIncomingDirectory: inbox.path,
      );
      await pairUp(alice, bob);
      await connect(alice, bob);
    });

    test('an image lands without the user being asked', () async {
      final home = tempDirectory('local-transfer-image-out-');
      final source = File('${home.path}${Platform.pathSeparator}photo.png');
      final bytes = Uint8List.fromList(
        List<int>.generate(96, (index) => (index * 7) % 256),
      );
      source.writeAsBytesSync(bytes);

      final sent = await alice.controller.sendImage(source);

      await until(
        () => sent.state == TransferState.completed,
        description: 'the picture to arrive with nobody answering anything',
      );
      expect(
        bob.offers,
        isEmpty,
        reason: 'an image is not a question, so nothing is offered',
      );

      final received = bob.controller.transfers.single;
      expect(received.kind, PayloadKind.image);
      expect(received.state, TransferState.completed);
      expect(received.needsDecision, isFalse);
      expect(received.offer, isNull);

      // Both halves of what the conversation needs: a path to draw from, and
      // bytes on disk that hash to what was sent. The path does not appear the
      // instant the Transfer completes — the bytes are moved out of their
      // staging name first, and the conversation waits the moment out.
      await until(
        () => bob.controller.transfers.single.localPath != null,
        description: 'the picture to be published under its own name',
      );
      final landed = bob.controller.transfers.single.localPath;
      expect(landed, isNotNull, reason: 'the receiver can draw it');
      expect(File(landed!).readAsBytesSync(), bytes);
      expect(
        File(landed).parent.path,
        inbox.path,
        reason: 'it goes where this Device already puts received things',
      );
      // The sender named the file; where it lands is this side's setting.
      expect(fileNameOf(landed), 'photo.png');
    });

    test('a folder the user chose wins over the platform default', () async {
      final chosen = tempDirectory('local-transfer-image-chosen-');
      await bob.controller.setIncomingDirectory(chosen.path);

      final home = tempDirectory('local-transfer-image-out-');
      final source = File('${home.path}${Platform.pathSeparator}holiday.png');
      source.writeAsBytesSync(List<int>.generate(32, (index) => index));

      final sent = await alice.controller.sendImage(source);
      await until(
        () => sent.state.isSettled,
        description: 'the picture to arrive',
      );
      await until(
        () => bob.controller.transfers.single.localPath != null,
        description: 'the picture to be published under its own name',
      );

      final landed = bob.controller.transfers.single.localPath;
      expect(landed, isNotNull);
      expect(
        File(landed!).parent.path,
        chosen.path,
        reason: 'the setting the user made beats the one the platform offered',
      );
    });
  });

  group('clipboard mirroring inside the group', () {
    test('a copy travels to a peer that mirrors', () async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);
      await connect(alice, bob);
      shareClipboard(alice, bob);

      alice.controller.setClipboardMode(ClipboardMode.mirror);
      bob.controller.setClipboardMode(ClipboardMode.mirror);

      alice.clipboard.copy('copied on Alice');

      await until(
        () => bob.clipboard.applied.contains('copied on Alice'),
        description: 'Bob to apply the mirrored entry',
      );
      expect(await bob.clipboard.read(), 'copied on Alice');
    });

    test('a staged entry waits for the user', () async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);
      await connect(alice, bob);
      shareClipboard(alice, bob);

      alice.controller.setClipboardMode(ClipboardMode.mirror);
      bob.controller.setClipboardMode(ClipboardMode.stage);

      alice.clipboard.copy('review me');

      await until(
        () => bob.controller.stagedEntries.isNotEmpty,
        description: 'Bob to have a staged entry',
      );
      expect(
        bob.clipboard.applied,
        isEmpty,
        reason: 'a staged entry must not touch the clipboard on its own',
      );

      await bob.controller.applyStaged(bob.controller.stagedEntries.single);
      expect(bob.clipboard.applied, contains('review me'));
    });

    test('a staged entry announces itself, so a screen can redraw', () async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);
      await connect(alice, bob);
      shareClipboard(alice, bob);

      alice.controller.setClipboardMode(ClipboardMode.mirror);
      bob.controller.setClipboardMode(ClipboardMode.stage);

      // `changes` is this controller's whole contract with a screen: it fires
      // whenever something a screen renders has changed. A staged entry *is*
      // something a screen renders — it is the list the user answers — so it
      // has to fire one. A surface that only redrew when something unrelated
      // happened would leave the entry invisible until the user navigated away
      // and came back, which is indistinguishable from it never arriving.
      var ticks = 0;
      final watch = bob.controller.changes.listen((_) => ticks++);
      addTearDown(watch.cancel);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final before = ticks;

      alice.clipboard.copy('announce me');
      await until(
        () => bob.controller.stagedEntries.isNotEmpty,
        description: 'Bob to have a staged entry',
      );
      // The list can land a tick before the announcement does, so this waits
      // for the announcement rather than asserting on one instant.
      await until(
        () => ticks > before,
        description: 'Bob to announce the staged entry',
      );
      expect(bob.controller.stagedEntries.single.text, 'announce me');
    });

    test('nothing travels while the clipboard is off', () async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);
      await connect(alice, bob);

      expect(alice.controller.clipboardMode, ClipboardMode.off);
      expect(bob.controller.clipboardMode, ClipboardMode.off);
      alice.clipboard.copy('private');

      // Nothing to wait *for*, so this settles the queue and then asserts.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(bob.clipboard.applied, isEmpty);
      expect(bob.controller.stagedEntries, isEmpty);
    });
  });

  group('connecting to a peer as soon as it is discovered', () {
    test('a discovered peer in the group gets a Session with no tap', () async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);

      // Nothing below this line asks for a connection. Both Devices discover
      // each other and dial on their own; the two dials race, and the loser is
      // refused by the LinkManager for a Session that already exists.
      await until(
        () =>
            alice.controller.sessions.isNotEmpty &&
            bob.controller.sessions.isNotEmpty,
        description: 'both Devices to connect without being asked',
      );
      expect(alice.controller.sessions, hasLength(1));
      expect(bob.controller.sessions, hasLength(1));
    });

    test('a member that missed a late joiner dials it anyway', () async {
      final hub = MemoryBeaconHub();
      var earlyId = await OwnerIdentity.generate();
      var lateId = await OwnerIdentity.generate();
      if (earlyId.fingerprint.compareTo(lateId.fingerprint) < 0) {
        final swap = earlyId;
        earlyId = lateId;
        lateId = swap;
      }
      final secret = randomBytes(PairingSecret.keyBytes);

      // Early joined the group before Late existed, so its roster does not
      // name Late. Late joined through somebody else and does name Early.
      final early = await startDevice(
        hub.a,
        'Early',
        store: await storeFor(
          presetProfile(
            identity: earlyId,
            alias: 'Early',
            group: OwnerGroup(self: earlyId.fingerprint),
            secret: secret,
          ),
        ),
      );
      final late = await startDevice(
        hub.b,
        'Late',
        store: await storeFor(
          presetProfile(
            identity: lateId,
            alias: 'Late',
            platform: DevicePlatform.android,
            group: OwnerGroup(
              self: lateId.fingerprint,
              members: [earlyId.fingerprint],
            ),
            secret: secret,
          ),
        ),
        // Late cannot reach Early's inbound ports, the way a firewalled peer
        // cannot; Early can still reach Late.
        dialSocket: _blockedSessionDial,
        pairDialTransport: _blockedPairDial,
      );

      await until(
        () =>
            early.controller.sessions.isNotEmpty &&
            late.controller.sessions.isNotEmpty,
        description: 'the secret-holding Device to dial the late joiner',
        timeout: const Duration(seconds: 25),
      );
      expect(
        early.controller.peers.any(
          (peer) => peer.fingerprint == late.fingerprint && peer.isInGroup,
        ),
        isTrue,
        reason: 'the Pairing Early opens is what teaches it Late exists',
      );
    });
  });

  group('a Session that ends', () {
    test('is opened again with no tap', () async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);
      await until(
        () =>
            alice.controller.sessions.isNotEmpty &&
            bob.controller.sessions.isNotEmpty,
        description: 'the Session to come up',
      );

      // Let everything settle. Pairing leaves discovery events in flight —
      // a Device that was unpaired announced no port and one that is paired
      // announces one — and each of those is a *change*, which is a thing
      // discovery reports and the re-dial can hang off. The outage below has
      // to happen on a quiet link, or the test would pass for the wrong
      // reason.
      await Future<void>.delayed(const Duration(milliseconds: 500));

      // The link dies. This is what a network outage looks like from the
      // Session layer: the connection ends and both Devices are told.
      await bob.controller.sessions.first.close();

      // Nothing below this line asks for a connection. The peer has not
      // changed in any way a user could see — same name, same address, same
      // port — so discovery has nothing to report, and the re-dial has to
      // come from the Session that ended.
      await until(
        () =>
            alice.controller.sessions.isNotEmpty &&
            bob.controller.sessions.isNotEmpty,
        description: 'the Session to come back on both Devices',
      );
    });

    test('is opened again even when discovery says nothing changed', () async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);
      await until(
        () =>
            alice.controller.sessions.isNotEmpty &&
            bob.controller.sessions.isNotEmpty,
        description: 'the Session to come up',
      );

      // The peer is still exactly where it was — same address, same port,
      // same name — so the discovery list does not change, and a peer that
      // was never dropped from it can never be re-reported by it. The
      // re-dial has to come from somewhere else.
      final before = alice.controller.peers
          .firstWhere((peer) => peer.alias == 'Bob')
          .address;
      await bob.controller.sessions.first.close();
      await until(
        () => alice.controller.sessions.isNotEmpty,
        description: 'the Session to come back on Alice',
      );
      final after = alice.controller.peers
          .firstWhere((peer) => peer.alias == 'Bob')
          .address;
      expect(
        after,
        before,
        reason: 'the peer never moved, so this is the same peer again',
      );
    });

    test('is opened again after the peer went silent', () async {
      // The shape of a lost route rather than a closed socket: the
      // connection stays open, everything written to it goes nowhere, and
      // nothing is ever closed. Nothing reports the loss, so the only thing
      // that can notice it is the liveness probe — and the only thing that
      // can fix it is the re-dial.
      final hub = MemoryBeaconHub();
      final swallowed = _BlackHoleSockets();
      final alice = await startDevice(
        hub.a,
        'Alice',
        keepAliveInterval: const Duration(milliseconds: 50),
        keepAliveTimeout: const Duration(milliseconds: 300),
        wrapSocket: swallowed.wrap,
      );
      final bob = await startDevice(
        hub.b,
        'Bob',
        keepAliveInterval: const Duration(milliseconds: 50),
        keepAliveTimeout: const Duration(milliseconds: 300),
        wrapSocket: swallowed.wrap,
      );
      await pairUp(alice, bob);
      await until(
        () =>
            alice.controller.sessions.isNotEmpty &&
            bob.controller.sessions.isNotEmpty,
        description: 'the Session to come up',
      );

      // The network loses its route: every byte Alice writes goes nowhere
      // and Bob never answers.
      // The Session that was up is the one that has to go. A black-holed
      // connection does not report itself, so this is the only evidence that
      // anything noticed.
      final stale = alice.controller.sessions.first;
      swallowed.blackHole();
      await until(
        () => !alice.controller.sessions.any(
          (session) => identical(session, stale),
        ),
        description: 'the stale Session to be given up on',
      );

      // Nothing below this line asks for a connection. The peer has not
      // changed in any way a user could see, and the socket has not reported
      // anything — so both the notice and the re-dial have to come from the
      // probe finding no answer.
      await until(
        () =>
            alice.controller.sessions.isNotEmpty &&
            bob.controller.sessions.isNotEmpty,
        description: 'the Session to come back on both Devices',
      );
    });

    test(
      'is opened for a peer that was not up when the pairing finished',
      () async {
        // A Device that was paired while its peer was down: the group says the
        // peer belongs here, and the peer is serving again a moment later.
        // Nothing reports that the peer is up — discovery may well have seen
        // it at the same address all along — so the Session has to be opened by
        // something that keeps looking.
        final hub = MemoryBeaconHub();
        final alice = await startDevice(hub.a, 'Alice');
        final bobStore = MemoryProfileStore();
        final bob = await startDevice(hub.b, 'Bob', store: bobStore);
        await pairUp(alice, bob);
        await until(
          () =>
              alice.controller.sessions.isNotEmpty &&
              bob.controller.sessions.isNotEmpty,
          description: 'the Session to come up',
        );

        // Bob goes away entirely, and Alice lets go of the Session he was on.
        await bob.controller.close();
        await until(
          () => alice.controller.sessions.isEmpty,
          description: 'the Session to Alice to end',
        );

        // Bob comes back as the same Device — the same profile, so the same
        // identity and the same group. The two of them are expected to find
        // each other without anybody tapping anything.
        final bobAgain = await startDevice(hub.b, 'Bob', store: bobStore);
        await until(
          () =>
              alice.controller.sessions.isNotEmpty &&
              bobAgain.controller.sessions.isNotEmpty,
          description: 'the Session to come back on both Devices',
        );
      },
    );

    test('is opened once the network comes back', () async {
      // The shape of a real outage: the Session ends *because* the network
      // went down, so the first attempt to dial it back fails too. Nothing
      // else changes — the peer is still at the same address, and discovery
      // has nothing new to say — so the pair comes back only because
      // something keeps trying.
      final hub = MemoryBeaconHub();
      final down = _DownNetwork();
      final alice = await startDevice(hub.a, 'Alice', dialSocket: down.dial);
      final bob = await startDevice(hub.b, 'Bob', dialSocket: down.dial);
      await pairUp(alice, bob);
      await until(
        () =>
            alice.controller.sessions.isNotEmpty &&
            bob.controller.sessions.isNotEmpty,
        description: 'the Session to come up',
      );

      // The network goes down: the Session ends, and every dial from now on
      // fails the way a dial fails when there is no route.
      down.goDown();
      await bob.controller.sessions.first.close();
      await until(
        () => alice.controller.sessions.isEmpty,
        description: 'the Session to Alice to end',
      );

      // The network comes back. Nothing announces it, and no user does
      // anything: the sweep has to notice on its own.
      down.goUp();
      await until(
        () =>
            alice.controller.sessions.isNotEmpty &&
            bob.controller.sessions.isNotEmpty,
        description: 'the Session to come back on both Devices',
      );
    });
  });

  group('the clipboard-sharing whitelist', () {
    late MemoryBeaconHub hub;
    late TestDevice alice;
    late TestDevice bob;

    setUp(() async {
      hub = MemoryBeaconHub();
      alice = await startDevice(hub.a, 'Alice');
      bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);
      await connect(alice, bob);
      alice.controller.setClipboardMode(ClipboardMode.mirror);
      bob.controller.setClipboardMode(ClipboardMode.mirror);
    });

    test('a paired peer shares nothing until it is added', () async {
      // The whole point of the gate, stated from the controller: pairing is a
      // Session, not a grant to read the clipboard.
      expect(alice.controller.isClipboardPeer(bob.fingerprint), isFalse);
      expect(bob.controller.isClipboardPeer(alice.fingerprint), isFalse);

      alice.clipboard.copy('not for Bob');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(bob.clipboard.applied, isEmpty);
      expect(bob.controller.stagedEntries, isEmpty);
    });

    test('adding a peer one way is still not enough', () async {
      // Consent is per Device. Bob has added Alice, Alice has not added Bob:
      // Bob's clipboard would go out, Alice's must not.
      shareClipboard(alice, bob);
      alice.controller.setClipboardPeer(bob.fingerprint, value: false);

      alice.clipboard.copy('still not for Bob');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(bob.clipboard.applied, isEmpty, reason: 'Alice never said yes');
    });

    test('a copy travels once both sides have added each other', () async {
      shareClipboard(alice, bob);

      alice.clipboard.copy('for Bob after all');
      await until(
        () => bob.clipboard.applied.contains('for Bob after all'),
        description: 'Bob to apply the mirrored entry',
      );
      expect(await bob.clipboard.read(), 'for Bob after all');
    });

    test(
      'adding a peer again is not a change, so nothing is punished',
      () async {
        shareClipboard(alice, bob);
        // Idempotent: a second tick must not disturb the Session or the
        // clipboard, and must not be mistaken for a fresh grant.
        shareClipboard(alice, bob);
        expect(alice.controller.isClipboardPeer(bob.fingerprint), isTrue);
        expect(alice.controller.sessions, isNotEmpty);

        alice.clipboard.copy('after a double tick');
        await until(
          () => bob.clipboard.applied.contains('after a double tick'),
          description: 'Bob to apply the entry',
        );
      },
    );
  });

  group('reaching a Device by Manual Address', () {
    test(
      'dials a Device Discovery never placed, and a Transfer lands',
      () async {
        // Two separate beacon networks: neither Device can discover the other,
        // which is the case a Manual Address exists for.
        final alice = await startDevice(MemoryBeaconHub().a, 'Alice');
        final bob = await startDevice(MemoryBeaconHub().a, 'Bob');
        await pairDirectly(alice, bob);

        expect(
          alice.controller.peers.any((peer) => peer.isDiallable),
          isFalse,
          reason: 'nothing has been discovered to dial',
        );
        await expectLater(
          alice.controller.connect(bob.fingerprint),
          throwsA(isA<AppStateException>()),
        );

        final port = bob.controller.listenPort;
        expect(port, isNotNull);
        await alice.controller.connectTo(
          address: InternetAddress.loopbackIPv4.address,
          port: port,
        );
        await until(
          () =>
              alice.controller.sessions.isNotEmpty &&
              bob.controller.sessions.isNotEmpty,
          description: 'the Session to come up on both Devices',
        );
        expect(
          alice.controller.peers
              .firstWhere((peer) => peer.isConnected)
              .fingerprint,
          bob.fingerprint,
          reason: 'the Device on the other end is the one that was dialled',
        );

        await alice.controller.sendText('over a typed address');
        await until(
          () =>
              bob.controller.transfers.isNotEmpty &&
              bob.controller.transfers.single.state.isSettled,
          description: 'Bob to receive the text',
        );
        expect(bob.controller.transfers.single.text, 'over a typed address');
      },
    );

    test(
      'simultaneous dials leave a Session that can still transfer',
      () async {
        final alice = await startDevice(MemoryBeaconHub().a, 'Alice');
        final bob = await startDevice(MemoryBeaconHub().a, 'Bob');
        await pairDirectly(alice, bob);

        await Future.wait([
          alice.controller
              .connectTo(
                address: InternetAddress.loopbackIPv4.address,
                port: bob.controller.listenPort,
              )
              .then<void>((_) {}, onError: (Object _) {}),
          bob.controller
              .connectTo(
                address: InternetAddress.loopbackIPv4.address,
                port: alice.controller.listenPort,
              )
              .then<void>((_) {}, onError: (Object _) {}),
        ]);

        await until(
          () =>
              alice.controller.sessions.isNotEmpty &&
              bob.controller.sessions.isNotEmpty,
          description:
              'both Devices to keep a Session after simultaneous dials',
        );
        await alice.controller.sendText('after the dial race');
        await until(
          () =>
              bob.controller.transfers.isNotEmpty &&
              bob.controller.transfers.single.state.isSettled,
          description: 'Bob to receive a text over the surviving Session',
        );
        expect(bob.controller.transfers.single.text, 'after the dial race');
      },
    );

    test('refuses an address to dial when there is none', () async {
      final solo = await startDevice(MemoryBeaconHub().a, 'Solo');
      await expectLater(
        solo.controller.connectTo(
          address: InternetAddress.loopbackIPv4.address,
        ),
        throwsA(isA<AppStateException>()),
        reason: 'an unpaired Device has no secret, so it dials on none',
      );

      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);

      await expectLater(
        alice.controller.connectTo(address: '   '),
        throwsA(isA<AppStateException>()),
      );
      await expectLater(
        alice.controller.connectTo(
          address: InternetAddress.loopbackIPv4.address,
          port: 0,
        ),
        throwsA(isA<AppStateException>()),
      );
      await expectLater(
        alice.controller.connectTo(
          address: InternetAddress.loopbackIPv4.address,
          port: 70000,
        ),
        throwsA(isA<AppStateException>()),
      );
    });

    test('still refuses a Device that holds no other group secret', () async {
      // Two Owner Groups on one host. Carol typed Bob's address — which is the
      // only thing a Manual Address gives up, since nothing is pinned — so the
      // handshake is what has to refuse her.
      final alice = await startDevice(MemoryBeaconHub().a, 'Alice');
      final bob = await startDevice(MemoryBeaconHub().a, 'Bob');
      await pairDirectly(alice, bob);
      final carol = await startDevice(MemoryBeaconHub().a, 'Carol');
      final dave = await startDevice(MemoryBeaconHub().a, 'Dave');
      await pairDirectly(carol, dave);

      await expectLater(
        carol.controller.connectTo(
          address: InternetAddress.loopbackIPv4.address,
          port: bob.controller.listenPort,
        ),
        throwsA(isA<HandshakeException>()),
      );
      expect(carol.controller.sessions, isEmpty);
      expect(bob.controller.sessions, isEmpty);
    });

    test(
      'connectByAddress refuses a non-IP and an unanswered address',
      () async {
        final solo = await startDevice(MemoryBeaconHub().a, 'Solo');
        await expectLater(
          solo.controller.connectByAddress(address: 'not-an-ip'),
          throwsA(isA<AppStateException>()),
        );

        final alice = await startDevice(
          MemoryBeaconHub().a,
          'Alice',
          addressProbe: (_) async => null,
        );
        await expectLater(
          alice.controller.connectByAddress(
            address: InternetAddress.loopbackIPv4.address,
          ),
          throwsA(isA<AppStateException>()),
        );
      },
    );

    test('connectByAddress dials a group member the probe found', () async {
      late TestDevice bob;
      final alice = await startDevice(
        MemoryBeaconHub().a,
        'Alice',
        addressProbe: (_) async => discoveredFor(
          bob,
          sessionPort: bob.controller.listenPort,
          pairingPort: bob.controller.pairingPort,
        ),
      );
      bob = await startDevice(MemoryBeaconHub().a, 'Bob');
      await pairDirectly(alice, bob);

      await alice.controller.connectByAddress(
        address: InternetAddress.loopbackIPv4.address,
      );
      await until(
        () =>
            alice.controller.sessions.isNotEmpty &&
            bob.controller.sessions.isNotEmpty,
        description: 'the Session to come up on both Devices',
      );
      expect(
        alice.controller.peers
            .firstWhere((peer) => peer.isConnected)
            .fingerprint,
        bob.fingerprint,
      );
    });

    test(
      'connectByAddress pairs a Device the probe found outside the group',
      () async {
        late TestDevice bob;
        final sessionPort = await freePort();
        final alice = await startDevice(
          MemoryBeaconHub().a,
          'Alice',
          addressProbe: (_) async => discoveredFor(
            bob,
            sessionPort: sessionPort,
            pairingPort: bob.controller.pairingPort,
          ),
        );
        bob = await startDevice(
          MemoryBeaconHub().a,
          'Bob',
          sessionListenPort: sessionPort,
        );

        await alice.controller.connectByAddress(
          address: InternetAddress.loopbackIPv4.address,
        );
        await until(
          () =>
              alice.controller.isPaired &&
              bob.controller.isPaired &&
              alice.controller.sessions.isNotEmpty &&
              bob.controller.sessions.isNotEmpty,
          description: 'Pairing and the Session to finish over the typed IP',
        );

        await alice.controller.sendText('over a typed IP');
        await until(
          () =>
              bob.controller.transfers.isNotEmpty &&
              bob.controller.transfers.single.state.isSettled,
          description: 'Bob to receive the text',
        );
        expect(bob.controller.transfers.single.text, 'over a typed IP');
      },
    );
  });

  group('the conversation outlives the process', () {
    late MemoryBeaconHub hub;
    late MemoryMessageStore kept;

    setUp(() {
      hub = MemoryBeaconHub();
      kept = MemoryMessageStore();
    });

    /// Two paired Devices, the second of which keeps its conversation in
    /// [kept], and a Session already up between them.
    ///
    /// The store is the only part of a Device that survives a restart, so
    /// handing the same one to a second Device is what a restart *is* on one
    /// host, and it is how the tests below assert that a message comes back.
    ///
    /// The Session is dialled rather than left to the automatic connect a
    /// discovered group member gets: pairing says a Device *may* hold a
    /// Session, and every test here sends the moment it is paired, so one that
    /// arrived before the dial won would fail on `noPeerConnected` — about the
    /// weather rather than about the conversation.
    Future<(TestDevice, TestDevice)> paired() async {
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob', messageStore: kept);
      await pairUp(alice, bob);
      await connect(alice, bob);
      return (alice, bob);
    }

    /// The conversation as a restart would read it, once [done] holds.
    ///
    /// Polled rather than awaited, because archiving happens inside the
    /// callback that ends a Transfer and nothing hands out a future for it:
    /// what a test can wait for is the file, and this waits for the file.
    Future<List<MessageRecord>> remembered(
      bool Function(List<MessageRecord> messages) done, {
      String description = 'the conversation to be written out',
    }) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      var messages = await loadMessages(kept);
      while (!done(messages) && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        messages = await loadMessages(kept);
      }
      expect(done(messages), isTrue, reason: '$description: $messages');
      return messages;
    }

    test('a message that settled is still there after a restart', () async {
      final (alice, bob) = await paired();

      final sent = await alice.controller.sendText('see you at six');
      await until(
        () => sent.state.isSettled && bob.controller.transfers.length == 1,
        description: 'the text to settle on both sides',
      );
      expect(
        (await remembered((messages) => messages.isNotEmpty)).single.text,
        'see you at six',
      );

      // The restart. The old Device is stopped first so that two Devices are
      // not announcing themselves on one transport at the same time.
      await bob.controller.close();
      final restarted = await startDevice(hub.b, 'Bob', messageStore: kept);

      final restored = restarted.controller.transfers.single;
      expect(restored.text, 'see you at six');
      expect(restored.kind, PayloadKind.text);
      expect(restored.direction, TransferDirection.incoming);
      expect(restored.state, TransferState.completed);
      expect(restored.peer, alice.fingerprint);
      expect(restored.at, isNotNull);
      expect(
        restored.settledAt,
        isNotNull,
        reason: 'a message that ended says when, or a duration is unprintable',
      );
      expect(
        restored.offer,
        isNull,
        reason: 'nothing about a remembered message is still a question',
      );
      expect(restored.send, isNull);
      expect(restored.localPath, isNull, reason: 'a text has no file');
    });

    test(
      'deleting a message takes it off the screen and off the disk',
      () async {
        final (alice, bob) = await paired();
        final sent = await alice.controller.sendText('forget me');
        await until(
          () => sent.state.isSettled && bob.controller.transfers.length == 1,
          description: 'the text to settle',
        );
        await remembered((messages) => messages.isNotEmpty);

        await bob.controller.deleteMessage(bob.controller.transfers.single);

        expect(bob.controller.transfers, isEmpty);
        expect(
          await loadMessages(kept),
          isEmpty,
          reason: 'a message that came back after a restart was not deleted',
        );
        // And the peer is told nothing: deleting is about this Device's record.
        expect(
          alice.controller.transfers.single.state,
          TransferState.completed,
        );
      },
    );

    test('deleting one message leaves the rest of the conversation', () async {
      final (alice, bob) = await paired();
      final first = await alice.controller.sendText('the first one');
      await until(
        () => first.state.isSettled,
        description: 'the first text to settle',
      );
      final second = await alice.controller.sendText('the second one');
      await until(
        () => second.state.isSettled && bob.controller.transfers.length == 2,
        description: 'the second text to settle',
      );
      await remembered((messages) => messages.length == 2);

      // Newest first, which is how a conversation is drawn.
      expect(bob.controller.transfers.first.text, 'the second one');
      await bob.controller.deleteMessage(bob.controller.transfers.first);

      final left = bob.controller.transfers.single;
      expect(left.text, 'the first one');
      expect(
        [for (final message in await loadMessages(kept)) message.text],
        ['the first one'],
      );
    });

    test('a question nobody answered is not remembered', () async {
      // An ending is what makes a message history. An offer still waiting is a
      // connection's state, and the connection does not outlive the process —
      // so restoring one would put a question on screen that nobody, on either
      // end, is waiting for an answer to.
      final (alice, bob) = await paired();
      final home = tempDirectory('local-transfer-history-out-');
      final source = File('${home.path}${Platform.pathSeparator}payload.bin')
        ..writeAsBytesSync(List<int>.filled(1024, 7));

      final sending = alice.controller.sendFile(source);
      await until(
        () => bob.offers.isNotEmpty,
        description: 'Bob to be offered the file',
      );

      expect(bob.controller.transfers.single.needsDecision, isTrue);
      expect(await loadMessages(kept), isEmpty);

      // Answered, and the sender waited out to its own ending: an unanswered
      // Transfer holds its source file open, and the teardown that deletes the
      // directory it lives in cannot run while it does.
      await bob.controller.reject(bob.offers.single);
      await (await sending).outcome;

      // A refusal is an ending too, so this one *is* remembered — which is the
      // other half of the rule: what is not remembered is a question still
      // waiting for an answer, not every Transfer that went wrong. The write
      // is coalesced behind a short debounce, so the file is polled.
      expect(await remembered((messages) => messages.isNotEmpty), isNotEmpty);
    });

    test('a message deleted while it was still moving stays deleted', () async {
      final (alice, bob) = await paired();
      final home = tempDirectory('local-transfer-history-out-');
      final source = File('${home.path}${Platform.pathSeparator}payload.bin')
        ..writeAsBytesSync(List<int>.filled(1024, 9));

      final sending = alice.controller.sendFile(source);
      await until(
        () => bob.offers.isNotEmpty,
        description: 'Bob to be offered the file',
      );

      // Deleted before it was answered. The Transfer keeps running — stopping
      // it is the cancel action, not this one — so its ending arrives after
      // the delete, and the ending must not put the message back.
      await bob.controller.deleteMessage(bob.controller.transfers.single);
      expect(bob.controller.transfers, isEmpty);

      await bob.controller.reject(bob.offers.single);
      // Waited out to the sender's own ending, so the source file it holds
      // open is released before the test tears its directory down.
      await (await sending).outcome;
      await until(
        () => bob.offers.single.isSettled,
        description: 'the rejected Transfer to have ended',
      );
      // The ending is handled in a callback of its own, so give it the moment
      // it needs before asking what it did.
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(
        bob.controller.transfers,
        isEmpty,
        reason: 'the ending of a deleted message must not restore it',
      );
      expect(await loadMessages(kept), isEmpty);
    });

    test('the record is bounded, and drops the oldest first', () async {
      // Pre-loaded, because filling it honestly would mean sending a thousand
      // messages, and what is under test is the ceiling rather than the send.
      final base = DateTime.utc(2026, 10, 10);
      await saveMessages([
        for (var index = 0; index < maxRememberedMessages + 5; index++)
          MessageRecord(
            peer: fingerprintOf('Peer $index'),
            id: 'm$index',
            direction: TransferDirection.incoming,
            kind: PayloadKind.text,
            at: base.add(Duration(seconds: index)),
            settledAt: base.add(Duration(seconds: index + 1)),
            state: TransferState.completed,
            names: const ['text'],
            totalBytes: 1,
            text: 'message $index',
          ),
      ], kept);
      expect((await loadMessages(kept)).length, maxRememberedMessages + 5);

      final (alice, bob) = await paired();
      final sent = await alice.controller.sendText('the newest one');
      await until(
        () => sent.state.isSettled,
        description: 'the text to settle',
      );
      // Archiving happens in the callback that ends the Transfer and trims to
      // the ceiling on the way through, so "the file holds exactly the ceiling
      // and its newest message is the one just sent" is what says it has run.
      final messages = await remembered(
        (messages) =>
            messages.length == maxRememberedMessages &&
            messages.last.text == 'the newest one',
        description: 'the record to be trimmed to its ceiling',
      );

      expect(messages.length, maxRememberedMessages);
      expect(messages.last.text, 'the newest one');
      // Six, not five: the pre-loaded list is already five over the ceiling, and
      // the message just sent is the sixth thing that has to go somewhere. The
      // ones that go are the ones that were already oldest, which is the end a
      // person has scrolled away from.
      expect(
        messages.first.text,
        'message 6',
        reason: 'the six that go are the six that were already oldest',
      );
      expect(bob.controller.transfers, isNotEmpty);
    });

    test(
      'marking a conversation read writes once, not once per call',
      () async {
        // The surface calls `markConversationOpened` from `build` through a
        // post-frame callback, and `build` runs a great many times per second.
        // The guard therefore has to *hold*, not merely be intended: comparing
        // the new mark's time against the old one never does, because the clock
        // has always moved by the next call — so every call used to advance the
        // watermark, notify and write, and the notification rebuilt the surface
        // that scheduled the next call. One conversation left open on screen
        // rewrote the file once a frame, for as long as it stayed open.
        final saved = CountingMessageStore(MemoryMessageStore());
        final alice = await startDevice(hub.a, 'Alice');
        final bob = await startDevice(hub.b, 'Bob', messageStore: saved);
        await pairUp(alice, bob);
        await connect(alice, bob);

        final sent = await alice.controller.sendText('are you there');
        await until(
          () => sent.state.isSettled && bob.controller.transfers.length == 1,
          description: 'the text to settle on Bob',
        );
        // The watermark is a time, so a mark taken in the same millisecond as
        // the message does not cover it. A real user is never that quick.
        await Future<void>.delayed(const Duration(milliseconds: 5));

        // Bob has not looked at the conversation, so the message is unread.
        expect(bob.controller.unreadCount(alice.fingerprint), 1);

        // Looking at it. One write: the watermark moves and the badge clears.
        await bob.controller.markConversationOpened(alice.fingerprint);
        expect(bob.controller.unreadCount(alice.fingerprint), 0);
        final afterOpening = saved.saves.length;

        // And now nothing more is written, however often the surface asks —
        // which is what a `build`-driven call site does, a great many times a
        // second, for as long as the conversation is on screen. Spaced rather
        // than back to back, because the real cadence is one per frame and a
        // watermark compared against the clock moves on every one of them.
        for (var call = 0; call < 25; call++) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
          await bob.controller.markConversationOpened(alice.fingerprint);
        }
        expect(saved.saves.length, afterOpening);
      },
    );

    test(
      'clearing a chat removes messages and reading state, not clipboard',
      () async {
        final hub = MemoryBeaconHub();
        final alice = await startDevice(hub.a, 'Alice');
        final bob = await startDevice(hub.b, 'Bob');
        await pairUp(alice, bob);
        await connect(alice, bob);
        shareClipboard(alice, bob);
        alice.controller.setClipboardMode(ClipboardMode.mirror);
        bob.controller.setClipboardMode(ClipboardMode.mirror);

        final sent = await alice.controller.sendText('clear this');
        await until(
          () => sent.state.isSettled && bob.controller.transfers.isNotEmpty,
          description: 'the text to land on Bob',
        );
        alice.clipboard.copy('keep this clipboard entry');
        await until(
          () => bob.clipboard.applied.contains('keep this clipboard entry'),
          description: 'Bob to apply the clipboard entry',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));

        expect(bob.controller.totalUnread, 1);
        await bob.controller.markConversationOpened(alice.fingerprint);
        expect(bob.controller.lastConversation, alice.fingerprint);

        await bob.controller.clearConversation(alice.fingerprint);

        expect(
          bob.controller.transfers.where(
            (view) => view.kind != PayloadKind.clipboard,
          ),
          isEmpty,
        );
        expect(
          bob.clipboard.applied,
          contains('keep this clipboard entry'),
          reason: 'the clipboard log is a separate surface',
        );
        expect(bob.controller.totalUnread, 0);
        expect(
          bob.controller.hasOpenedConversation(alice.fingerprint),
          isFalse,
        );
        expect(bob.controller.lastConversation, isNull);
      },
    );

    test(
      'deleteConversation forgets the Device and its whole history',
      () async {
        final (alice, bob) = await paired();
        final sent = await alice.controller.sendText('goodbye');
        await until(
          () => sent.state.isSettled && bob.controller.transfers.isNotEmpty,
          description: 'the text to land on Bob',
        );
        await remembered((messages) => messages.isNotEmpty);
        await bob.controller.markConversationOpened(alice.fingerprint);
        expect(bob.controller.lastConversation, alice.fingerprint);

        await bob.controller.deleteConversation(alice.fingerprint);

        expect(bob.controller.transfers, isEmpty);
        expect(bob.controller.totalUnread, 0);
        expect(bob.controller.lastConversation, isNull);
        expect(
          await loadMessages(kept),
          isEmpty,
          reason: 'the last conversation deletes the history file',
        );
        expect(
          bob.controller.peers.any(
            (peer) => peer.fingerprint == alice.fingerprint && peer.isInGroup,
          ),
          isFalse,
          reason: 'the Device is no longer a group member',
        );
        expect(bob.controller.self.groupLength, 1);
        expect(bob.controller.sessions, isEmpty);
      },
    );
  });

  group('unsent messages', () {
    /// Two paired Devices on separate beacon networks, so neither can ever
    /// discover the other: paired, known to each other, and with no Session —
    /// which is exactly the state a send is refused in.
    Future<(TestDevice, TestDevice)> pairedButOffline() async {
      final alice = await startDevice(MemoryBeaconHub().a, 'Alice');
      final bob = await startDevice(MemoryBeaconHub().a, 'Bob');
      await pairDirectly(alice, bob);
      return (alice, bob);
    }

    TransferView theDraft(TestDevice device) =>
        device.controller.transfers.singleWhere((view) => view.unsent);

    TransferView draftNamed(TestDevice device, String name) => device
        .controller
        .transfers
        .singleWhere((view) => view.unsent && view.names.contains(name));

    test(
      'a message queued with no Session is a marked draft, not lost',
      () async {
        final (alice, bob) = await pairedButOffline();

        await alice.controller.queueUnsentMessage(
          peer: bob.fingerprint,
          kind: PayloadKind.text,
          text: 'are you there?',
        );

        final draft = theDraft(alice);
        expect(draft.text, 'are you there?');
        expect(draft.direction, TransferDirection.outgoing);
        expect(draft.peer, bob.fingerprint);
        expect(draft.kind, PayloadKind.text);
        expect(
          draft.state.isSettled,
          isTrue,
          reason: 'a draft is not in flight; nothing may draw a progress bar',
        );
        expect(draft.send, isNull);
        expect(draft.offer, isNull);
        // And nothing reached Bob: a draft is owed, not delivered.
        expect(bob.controller.transfers, isEmpty);
      },
    );

    test('a resend while the peer is still offline keeps the draft', () async {
      final (alice, bob) = await pairedButOffline();
      await alice.controller.queueUnsentMessage(
        peer: bob.fingerprint,
        kind: PayloadKind.text,
        text: 'still here?',
      );
      final draft = theDraft(alice);

      await expectLater(
        alice.controller.resendMessage(draft),
        throwsA(isA<AppStateException>()),
      );

      expect(theDraft(alice).text, 'still here?');
      expect(bob.controller.transfers, isEmpty);
    });

    test('a draft is delivered on its own once the Session is up', () async {
      final (alice, bob) = await pairedButOffline();
      await alice.controller.queueUnsentMessage(
        peer: bob.fingerprint,
        kind: PayloadKind.text,
        text: 'now you can hear me',
      );

      await alice.controller.connectTo(
        address: InternetAddress.loopbackIPv4.address,
        port: bob.controller.listenPort,
      );

      await until(
        () => bob.controller.transfers.any(
          (view) => view.text == 'now you can hear me' && view.state.isSettled,
        ),
        description: 'Bob to receive the draft without a resend',
      );
      expect(
        alice.controller.transfers.where((view) => view.unsent),
        isEmpty,
        reason: 'the draft was delivered; only the Transfer remains',
      );
      expect(
        alice.controller.transfers.any(
          (view) => view.text == 'now you can hear me',
        ),
        isTrue,
      );
    });

    test(
      'drafts owed to one peer flush in the order they were written',
      () async {
        final (alice, bob) = await pairedButOffline();
        final home = tempDirectory('local-transfer-unsent-');
        // Files rather than texts: an offer is the one arrival a test can
        // read in order — text settles on arrival and the view list sorts
        // by timestamp, which two sends in the same millisecond cannot pin.
        final first = File('${home.path}${Platform.pathSeparator}first.bin')
          ..writeAsBytesSync([1]);
        final second = File('${home.path}${Platform.pathSeparator}second.bin')
          ..writeAsBytesSync([2]);
        await alice.controller.queueUnsentMessage(
          peer: bob.fingerprint,
          kind: PayloadKind.file,
          file: first,
        );
        await alice.controller.queueUnsentMessage(
          peer: bob.fingerprint,
          kind: PayloadKind.file,
          file: second,
        );

        await alice.controller.connectTo(
          address: InternetAddress.loopbackIPv4.address,
          port: bob.controller.listenPort,
        );
        await until(
          () => bob.offers.length == 2,
          description: 'Bob to be offered both files',
        );

        expect(
          [for (final offer in bob.offers) offer.items.single.name],
          ['first.bin', 'second.bin'],
          reason: 'the older draft is not overtaken by the newer one',
        );
        for (final offer in List.of(bob.offers)) {
          await bob.controller.reject(offer);
        }
        await until(
          () =>
              alice.controller.transfers.every((view) => view.state.isSettled),
          description: "Alice's outgoing file Transfers to settle",
        );
      },
    );

    test('a resend racing the flush carries the draft exactly once', () async {
      final (alice, bob) = await pairedButOffline();
      await alice.controller.queueUnsentMessage(
        peer: bob.fingerprint,
        kind: PayloadKind.text,
        text: 'once only',
      );
      final draft = theDraft(alice);

      await alice.controller.connectTo(
        address: InternetAddress.loopbackIPv4.address,
        port: bob.controller.listenPort,
      );
      // Whoever wins the send turn delivers it; the loser finds the draft
      // already gone and has nothing to do. What must never happen is two
      // deliveries — and resendMessage no longer reports that nothing-left
      // as a failure, so this call succeeding either way is the contract.
      await alice.controller.resendMessage(draft);

      await until(
        () => bob.controller.transfers.any((view) => view.text == 'once only'),
        description: 'Bob to receive the draft once',
      );
      expect(
        bob.controller.transfers.where((view) => view.text == 'once only'),
        hasLength(1),
      );
      expect(alice.controller.transfers.where((view) => view.unsent), isEmpty);
    });

    test('a failed resend does not reorder what the flush delivers', () async {
      final (alice, bob) = await pairedButOffline();
      final home = tempDirectory('local-transfer-unsent-');
      final first = File('${home.path}${Platform.pathSeparator}a.bin')
        ..writeAsBytesSync([1]);
      final second = File('${home.path}${Platform.pathSeparator}b.bin')
        ..writeAsBytesSync([2]);
      await alice.controller.queueUnsentMessage(
        peer: bob.fingerprint,
        kind: PayloadKind.file,
        file: first,
      );
      await alice.controller.queueUnsentMessage(
        peer: bob.fingerprint,
        kind: PayloadKind.file,
        file: second,
      );

      // The tap fails the same way the first send did — the peer is
      // still away — and must not jump the draft behind its elder: a
      // retry is not a re-write.
      await expectLater(
        alice.controller.resendMessage(draftNamed(alice, 'a.bin')),
        throwsA(isA<AppStateException>()),
      );

      await alice.controller.connectTo(
        address: InternetAddress.loopbackIPv4.address,
        port: bob.controller.listenPort,
      );
      await until(
        () => bob.offers.length == 2,
        description: 'Bob to be offered both files',
      );

      expect(
        [for (final offer in bob.offers) offer.items.single.name],
        ['a.bin', 'b.bin'],
        reason: 'the failed resend kept its place in the written order',
      );
      for (final offer in List.of(bob.offers)) {
        await bob.controller.reject(offer);
      }
      await until(
        () => alice.controller.transfers.every((view) => view.state.isSettled),
        description: "Alice's outgoing file Transfers to settle",
      );
    });

    test(
      'a draft whose file is gone stays queued for a manual resend',
      () async {
        final (alice, bob) = await pairedButOffline();
        final home = tempDirectory('local-transfer-unsent-');
        final source = File('${home.path}${Platform.pathSeparator}payload.bin')
          ..writeAsBytesSync(List<int>.filled(64, 3));
        await alice.controller.queueUnsentMessage(
          peer: bob.fingerprint,
          kind: PayloadKind.file,
          file: source,
        );
        final draft = theDraft(alice);
        await source.delete();

        await alice.controller.connectTo(
          address: InternetAddress.loopbackIPv4.address,
          port: bob.controller.listenPort,
        );
        await until(
          () =>
              alice.controller.sessions.isNotEmpty &&
              bob.controller.sessions.isNotEmpty,
          description: 'the Session to come up on both Devices',
        );
        // The resend queues behind the automatic flush, so by the time it
        // fails the flush has already had its chance — and failed the same
        // way, leaving the draft owed.
        await expectLater(
          alice.controller.resendMessage(draft),
          throwsA(anything),
        );
        expect(theDraft(alice).names, ['payload.bin']);
        expect(bob.offers, isEmpty);

        await source.writeAsBytes(List<int>.filled(64, 3));
        await alice.controller.resendMessage(draft);

        await until(
          () => bob.offers.isNotEmpty,
          description: 'Bob to be offered the restored file',
        );
        expect(bob.offers.single.kind, PayloadKind.file);
        await bob.controller.reject(bob.offers.single);
        await until(
          () =>
              alice.controller.transfers.every((view) => view.state.isSettled),
          description: "Alice's outgoing file Transfer to settle",
        );
      },
    );

    test(
      'a queued file is delivered on its own once the Session is up',
      () async {
        final (alice, bob) = await pairedButOffline();
        final home = tempDirectory('local-transfer-unsent-');
        final source = File('${home.path}${Platform.pathSeparator}payload.bin')
          ..writeAsBytesSync(List<int>.filled(64, 3));

        await alice.controller.queueUnsentMessage(
          peer: bob.fingerprint,
          kind: PayloadKind.file,
          file: source,
        );
        final draft = theDraft(alice);
        expect(draft.names, ['payload.bin']);
        expect(draft.localPath, source.path);

        await alice.controller.connectTo(
          address: InternetAddress.loopbackIPv4.address,
          port: bob.controller.listenPort,
        );
        await until(
          () =>
              alice.controller.sessions.isNotEmpty &&
              bob.controller.sessions.isNotEmpty,
          description: 'the Session to come up on both Devices',
        );

        await until(
          () => bob.offers.isNotEmpty,
          description: 'Bob to be offered the file without a resend',
        );
        expect(bob.offers.single.kind, PayloadKind.file);
        await bob.controller.reject(bob.offers.single);
        // Bob's refusal has to reach Alice before this test lets go: the
        // outgoing Transfer keeps the source file open until it settles, and
        // the temp-directory teardown cannot delete a file that is still held.
        await until(
          () =>
              alice.controller.transfers.every((view) => view.state.isSettled),
          description: "Alice's outgoing file Transfer to settle",
        );
      },
    );

    test('a draft survives a restart through the message store', () async {
      final kept = MemoryMessageStore();
      final alice = await startDevice(
        MemoryBeaconHub().a,
        'Alice',
        messageStore: kept,
      );
      final bob = await startDevice(MemoryBeaconHub().a, 'Bob');
      await pairDirectly(alice, bob);
      await alice.controller.queueUnsentMessage(
        peer: bob.fingerprint,
        kind: PayloadKind.text,
        text: 'remember me',
      );

      // The restart: same store, same Device, new process as far as the
      // conversation is concerned.
      await alice.controller.close();
      final restarted = await startDevice(
        MemoryBeaconHub().a,
        'Alice',
        messageStore: kept,
      );

      final draft = restarted.controller.transfers.singleWhere(
        (view) => view.unsent,
      );
      expect(draft.text, 'remember me');
      expect(draft.peer, bob.fingerprint);
    });

    test(
      'a restored draft flushes on the Session that follows a restart',
      () async {
        final kept = MemoryMessageStore();
        final profile = MemoryProfileStore();
        final alice = await startDevice(
          MemoryBeaconHub().a,
          'Alice',
          messageStore: kept,
          store: profile,
        );
        final bob = await startDevice(MemoryBeaconHub().a, 'Bob');
        await pairDirectly(alice, bob);
        await alice.controller.queueUnsentMessage(
          peer: bob.fingerprint,
          kind: PayloadKind.text,
          text: 'after the restart',
        );

        await alice.controller.close();
        final restarted = await startDevice(
          MemoryBeaconHub().a,
          'Alice',
          messageStore: kept,
          store: profile,
        );

        await restarted.controller.connectTo(
          address: InternetAddress.loopbackIPv4.address,
          port: bob.controller.listenPort,
        );
        await until(
          () => bob.controller.transfers.any(
            (view) => view.text == 'after the restart' && view.state.isSettled,
          ),
          description: 'Bob to receive the restored draft without a resend',
        );
        expect(
          restarted.controller.transfers.where((view) => view.unsent),
          isEmpty,
        );
      },
    );

    test('deleting a draft takes it off the screen and the disk', () async {
      final kept = MemoryMessageStore();
      final alice = await startDevice(
        MemoryBeaconHub().a,
        'Alice',
        messageStore: kept,
      );
      final bob = await startDevice(MemoryBeaconHub().a, 'Bob');
      await pairDirectly(alice, bob);
      await alice.controller.queueUnsentMessage(
        peer: bob.fingerprint,
        kind: PayloadKind.text,
        text: 'never mind',
      );
      final draft = theDraft(alice);

      await alice.controller.deleteMessage(draft);

      expect(alice.controller.transfers, isEmpty);
      expect((await loadConversation(kept)).unsent, isEmpty);
    });

    test('a draft is refused where a send is not a draft', () async {
      final (alice, bob) = await pairedButOffline();
      await expectLater(
        alice.controller.queueUnsentMessage(
          peer: bob.fingerprint,
          kind: PayloadKind.clipboard,
          text: 'not a thing that can be queued',
        ),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        alice.controller.queueUnsentMessage(
          peer: bob.fingerprint,
          kind: PayloadKind.file,
        ),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        alice.controller.queueUnsentMessage(
          peer: bob.fingerprint,
          kind: PayloadKind.text,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('forwarding', () {
    /// Waits for a Session held between [a] and [b] specifically.
    Future<void> sessionBetween(TestDevice a, TestDevice b) => until(
      () =>
          a.controller.sessions.any((s) => s.peer == b.fingerprint) &&
          b.controller.sessions.any((s) => s.peer == a.fingerprint),
      description:
          'a Session between ${a.controller.self.alias} and '
          '${b.controller.self.alias}',
      timeout: const Duration(seconds: 25),
    );

    /// Three Devices on one beacon hub: Alice and Bob paired first, then
    /// Carol paired to Alice — which puts all three in the one Owner Group,
    /// so Discovery opens Sessions across the hub without a dial.
    Future<(TestDevice, TestDevice, TestDevice)> trio({
      DateTime Function()? clock,
    }) async {
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice', clock: clock);
      final bob = await startDevice(hub.b, 'Bob');
      await pairUp(alice, bob);
      // Carol joins only once the pair is up: a third Device beaconing as a
      // stranger while the pair is still pairing is churn the flow does not
      // need.
      final carol = await startDevice(hub.join(), 'Carol');
      await pairDirectly(carol, alice);
      // Carol joining rotates the group secret, which rebuilds every Session
      // layer and drops what pairUp opened; the mesh redials on its own.
      // `connect` waits on "any Session is up", which three Devices make
      // ambiguous — this waits for the Session *between these two*.
      await sessionBetween(alice, carol);
      await sessionBetween(alice, bob);
      return (alice, bob, carol);
    }

    /// The settled outgoing Transfer carrying [text] on [device], optionally
    /// narrowed to the peer it went to — a forwarded copy carries the same
    /// words, so text alone stops naming one message once a forward has run.
    TransferView sentText(
      TestDevice device,
      String text, {
      Fingerprint? peer,
    }) => device.controller.transfers.singleWhere(
      (view) =>
          view.text == text &&
          view.direction == TransferDirection.outgoing &&
          (peer == null || view.peer == peer),
    );

    test('a forwarded text arrives as a new message in the target '
        'conversation', () async {
      final (alice, bob, carol) = await trio();
      await alice.controller.sendText('for bob', to: bob.fingerprint);
      await until(
        () =>
            bob.controller.transfers.any(
              (view) => view.text == 'for bob' && view.state.isSettled,
            ) &&
            alice.controller.transfers.any(
              (view) =>
                  view.text == 'for bob' &&
                  view.direction == TransferDirection.outgoing &&
                  view.state.isSettled,
            ),
        description: 'both ends to settle the original',
      );

      await alice.controller.forwardMessage(
        sentText(alice, 'for bob'),
        to: carol.fingerprint,
      );

      await until(
        () => carol.controller.transfers.any(
          (view) =>
              view.text == 'for bob' &&
              view.direction == TransferDirection.incoming &&
              view.state.isSettled,
        ),
        description: 'Carol to receive the forwarded copy',
      );
      expect(
        bob.controller.transfers.where((view) => view.text == 'for bob'),
        hasLength(1),
        reason: 'a forward adds a message to the target, not to the source',
      );
      // And the original is still in Alice's own conversation, untouched.
      expect(
        sentText(alice, 'for bob', peer: bob.fingerprint).canForward,
        isTrue,
      );
    });

    test(
      'a batch forwards in the order given and counts what failed',
      () async {
        // A clock that steps a second per reading: `transfers` breaks an
        // `at` tie by id, and ids are random, so two sends inside the same
        // millisecond would otherwise order themselves by chance.
        var tick = 0;
        final (alice, bob, carol) = await trio(
          clock: () => DateTime.fromMillisecondsSinceEpoch(
            1700000000000 + tick++ * 1000,
          ),
        );
        await alice.controller.sendText('first', to: bob.fingerprint);
        await alice.controller.sendText('second', to: bob.fingerprint);
        await until(
          () =>
              bob.controller.transfers
                      .where((view) => view.state.isSettled)
                      .length >=
                  2 &&
              alice.controller.transfers
                      .where(
                        (view) =>
                            (view.text == 'first' || view.text == 'second') &&
                            view.direction == TransferDirection.outgoing &&
                            view.state.isSettled,
                      )
                      .length >=
                  2,
          description: 'both ends to settle the originals',
        );
        // The order is the caller's: the controller sends what it is handed,
        // so the test hands the views over newest-first on purpose.
        final views = alice.controller.transfers
            .where(
              (view) =>
                  (view.text == 'first' || view.text == 'second') &&
                  view.direction == TransferDirection.outgoing,
            )
            .toList();
        expect(views, hasLength(2));

        final failed = await alice.controller.forwardMessages(
          views,
          to: carol.fingerprint,
        );

        expect(failed, 0);
        await until(
          () =>
              carol.controller.transfers
                  .where((view) => view.state.isSettled)
                  .length >=
              2,
          description: 'Carol to receive both forwarded messages',
        );
        // `transfers` reads newest-first and an outgoing Transfer is stamped
        // when it is sent, so on Alice's side the last one sent sits first.
        // (Carol's copies keep the originals' timestamps — arrival order is
        // not what this asserts.)
        final sent = alice.controller.transfers
            .where(
              (view) => view.peer == carol.fingerprint && view.state.isSettled,
            )
            .map((view) => view.text)
            .toList();
        expect(
          sent.indexOf('first'),
          lessThan(sent.indexOf('second')),
          reason: 'the batch keeps the order it was handed over in',
        );
      },
    );

    test(
      'a forward to a peer with no Session becomes an unsent draft',
      () async {
        // Alice and Bob share a beacon hub; Carol is paired to Alice over a
        // direct dial but lives on another beacon network, so no Session can
        // ever form to her — the state a forward has to survive.
        final hubA = MemoryBeaconHub();
        final alice = await startDevice(hubA.a, 'Alice');
        final bob = await startDevice(hubA.b, 'Bob');
        final carol = await startDevice(MemoryBeaconHub().a, 'Carol');
        await pairUp(alice, bob);
        await alice.controller.sendText('hello bob', to: bob.fingerprint);
        await until(
          () =>
              bob.controller.transfers.any(
                (view) => view.text == 'hello bob' && view.state.isSettled,
              ) &&
              alice.controller.transfers.any(
                (view) =>
                    view.text == 'hello bob' &&
                    view.direction == TransferDirection.outgoing &&
                    view.state.isSettled,
              ),
          description: 'both ends to settle the original',
        );
        await pairDirectly(carol, alice);

        await alice.controller.forwardMessage(
          sentText(alice, 'hello bob'),
          to: carol.fingerprint,
        );

        expect(
          alice.controller.transfers.any(
            (view) =>
                view.unsent &&
                view.peer == carol.fingerprint &&
                view.text == 'hello bob',
          ),
          isTrue,
          reason: 'with no Session the forward is owed, not lost',
        );
        expect(carol.controller.transfers, isEmpty);
      },
    );

    test(
      'a file whose local copy is gone fails the forward and is counted',
      () async {
        final (alice, bob, carol) = await trio();
        final home = tempDirectory('local-transfer-forward-');
        final source = File('${home.path}${Platform.pathSeparator}out.bin')
          ..writeAsBytesSync(List<int>.filled(32, 7));
        await alice.controller.sendFile(source, to: bob.fingerprint);
        await until(
          () => bob.offers.isNotEmpty,
          description: 'Bob to be offered the file',
        );
        await bob.controller.acceptInto(
          bob.offers.single,
          tempDirectory('local-transfer-forward-in-'),
        );
        await until(
          () => alice.controller.transfers.any(
            (view) =>
                view.kind == PayloadKind.file &&
                view.direction == TransferDirection.outgoing &&
                view.state.isSettled,
          ),
          description: 'the outgoing file Transfer to settle',
        );
        final view = alice.controller.transfers.singleWhere(
          (view) =>
              view.kind == PayloadKind.file &&
              view.direction == TransferDirection.outgoing,
        );
        expect(view.canForward, isTrue);

        // The file the message points at is gone: the forward cannot carry
        // bytes that are not there, and says so by counting the failure.
        source.deleteSync();
        final failed = await alice.controller.forwardMessages([
          view,
        ], to: carol.fingerprint);

        expect(failed, 1);
        expect(carol.controller.transfers, isEmpty);
        await expectLater(
          alice.controller.forwardMessage(view, to: carol.fingerprint),
          throwsA(
            isA<AppStateException>().having(
              (error) => error.refusal,
              'refusal',
              AppRefusal.localFileMissing,
            ),
          ),
        );
      },
    );

    test('a file that is still here forwards as a file offer', () async {
      final (alice, bob, carol) = await trio();
      final home = tempDirectory('local-transfer-forward-');
      final source = File('${home.path}${Platform.pathSeparator}keep.bin')
        ..writeAsBytesSync(List<int>.filled(48, 9));
      await alice.controller.sendFile(source, to: bob.fingerprint);
      await until(
        () => bob.offers.isNotEmpty,
        description: 'Bob to be offered the file',
      );
      await bob.controller.acceptInto(
        bob.offers.single,
        tempDirectory('local-transfer-forward-in-'),
      );
      await until(
        () => alice.controller.transfers.any(
          (view) =>
              view.kind == PayloadKind.file &&
              view.direction == TransferDirection.outgoing &&
              view.state.isSettled,
        ),
        description: 'the outgoing file Transfer to settle',
      );
      final view = alice.controller.transfers.singleWhere(
        (view) =>
            view.kind == PayloadKind.file &&
            view.direction == TransferDirection.outgoing,
      );

      await alice.controller.forwardMessage(view, to: carol.fingerprint);

      await until(
        () => carol.offers.isNotEmpty,
        description: 'Carol to be offered the forwarded file',
      );
      expect(carol.offers.single.kind, PayloadKind.file);
      expect(carol.offers.single.items.map((item) => item.name), ['keep.bin']);
      await carol.controller.reject(carol.offers.single);
      await until(
        () => alice.controller.transfers.every(
          (candidate) => candidate.state.isSettled,
        ),
        description: "Alice's Transfers to settle after Carol's refusal",
      );
    });
  });

  group('group chat', () {
    /// Three Devices that have all paired into one Owner Group, with a
    /// Session between Alice and each of the others — the fan-out's two
    /// preconditions.
    ///
    /// Waits on the Sessions *by peer* rather than on "a Session exists":
    /// with three Devices on one hub every pair connects on its own, and
    /// "some Session is up" is not the fact the group needs.
    Future<(TestDevice, TestDevice, TestDevice)> trio() async {
      bool hasSession(TestDevice from, TestDevice to) => from
          .controller
          .sessions
          .any((session) => session.peer == to.fingerprint);
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      final bob = await startDevice(hub.b, 'Bob');
      final carol = await startDevice(hub.join(), 'Carol');
      // Pairing is automatic on one hub; what is *not* guaranteed is that
      // every pair opens a Session — the fan-out needs Alice's Sessions to
      // each member specifically, so they are dialled once Discovery has
      // placed the peers.
      await until(
        () =>
            alice.controller.isPaired &&
            bob.controller.isPaired &&
            carol.controller.isPaired,
        description: 'all three Devices to pair',
        timeout: const Duration(seconds: 25),
      );
      await until(
        () =>
            alice.controller.peers.any(
              (peer) => peer.fingerprint == bob.fingerprint && peer.isDiallable,
            ) &&
            alice.controller.peers.any(
              (peer) =>
                  peer.fingerprint == carol.fingerprint && peer.isDiallable,
            ),
        description: 'Alice to have both members diallable',
        timeout: const Duration(seconds: 25),
      );
      // A dial that loses the crossed-dial race leaves no Session behind, so
      // the nudge repeats while the wait runs rather than firing once.
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      var lastNudge = DateTime.fromMillisecondsSinceEpoch(0);
      while (!(hasSession(alice, bob) &&
          hasSession(bob, alice) &&
          hasSession(alice, carol) &&
          hasSession(carol, alice))) {
        if (DateTime.now().isAfter(deadline)) {
          fail('Alice to hold a Session with each member');
        }
        if (DateTime.now().difference(lastNudge) > const Duration(seconds: 2)) {
          lastNudge = DateTime.now();
          for (final member in [bob, carol]) {
            try {
              await alice.controller.connect(member.fingerprint);
            } on AppStateException {
              // Already open.
            } on HandshakeException {
              // The member's own dial won the race.
            }
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      return (alice, bob, carol);
    }

    GroupView? groupOn(TestDevice device, String id) {
      for (final group in device.controller.groups) {
        if (group.id == id) return group;
      }
      return null;
    }

    test('a created group converges on every member', () async {
      final (alice, bob, carol) = await trio();

      final record = await alice.controller.createGroup(
        name: 'Team',
        members: {bob.fingerprint, carol.fingerprint},
      );

      await until(
        () =>
            groupOn(bob, record.id) != null &&
            groupOn(carol, record.id) != null,
        description: 'the create operation to reach both members',
        timeout: const Duration(seconds: 25),
      );
      for (final device in [alice, bob, carol]) {
        final group = groupOn(device, record.id);
        expect(group, isNotNull, reason: device.controller.self.alias);
        expect(group!.name, 'Team');
        expect(group.memberCount, 3);
        expect(group.dissolved, isFalse);
      }
      expect(groupOn(alice, record.id)!.isCreator, isTrue);
      expect(groupOn(bob, record.id)!.isCreator, isFalse);
      expect(groupOn(carol, record.id)!.isCreator, isFalse);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a group message fans out and marks its mentions', () async {
      final (alice, bob, carol) = await trio();
      final record = await alice.controller.createGroup(
        name: 'Team',
        members: {bob.fingerprint, carol.fingerprint},
      );
      await until(
        () => groupOn(bob, record.id) != null,
        description: 'Bob to learn the group',
        timeout: const Duration(seconds: 25),
      );

      final mentions = alice.controller.mentionsInGroupText(
        record.id,
        '@Bob ping',
      );
      expect(mentions, {bob.fingerprint});
      await alice.controller.sendGroupText(
        record.id,
        '@Bob ping',
        mentions: mentions,
      );

      await until(
        () =>
            bob.controller.transfers.any(
              (view) =>
                  view.group == record.id &&
                  view.text == '@Bob ping' &&
                  view.peer == alice.fingerprint,
            ) &&
            carol.controller.transfers.any(
              (view) => view.group == record.id && view.text == '@Bob ping',
            ),
        description: 'both members to receive the message',
        timeout: const Duration(seconds: 25),
      );

      final bobView = bob.controller.transfers.singleWhere(
        (view) => view.group == record.id && view.text == '@Bob ping',
      );
      expect(bobView.mentionsMe, isTrue);
      expect(bobView.mentions, contains(bob.fingerprint));
      expect(bobView.kind, PayloadKind.text);

      final carolView = carol.controller.transfers.singleWhere(
        (view) => view.group == record.id && view.text == '@Bob ping',
      );
      expect(carolView.mentionsMe, isFalse);

      // The sender's own copy is the same message, drawn once: every member
      // copy collapses onto the one handle the sender minted.
      final aliceViews = alice.controller.transfers
          .where((view) => view.group == record.id && view.text == '@Bob ping')
          .toList();
      expect(aliceViews, hasLength(1));
      expect(aliceViews.single.direction, TransferDirection.outgoing);
      expect(aliceViews.single.peer, alice.fingerprint);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('only the creator manages the group', () async {
      final (alice, bob, carol) = await trio();
      final record = await alice.controller.createGroup(
        name: 'Team',
        members: {bob.fingerprint, carol.fingerprint},
      );
      await until(
        () =>
            groupOn(bob, record.id) != null &&
            groupOn(carol, record.id) != null,
        description: 'the group to reach every member',
        timeout: const Duration(seconds: 25),
      );

      // A member cannot rename, add, remove or dissolve.
      await expectLater(
        bob.controller.renameGroup(record.id, 'Mine now'),
        throwsA(isA<AppStateException>()),
      );
      await expectLater(
        bob.controller.dissolveGroup(record.id),
        throwsA(isA<AppStateException>()),
      );

      await alice.controller.renameGroup(record.id, 'Crew');
      await until(
        () =>
            groupOn(bob, record.id)?.name == 'Crew' &&
            groupOn(carol, record.id)?.name == 'Crew',
        description: 'the rename to reach every member',
        timeout: const Duration(seconds: 25),
      );

      await alice.controller.removeGroupMember(record.id, carol.fingerprint);
      await until(
        () => groupOn(carol, record.id) == null,
        description: 'Carol to leave the group list',
        timeout: const Duration(seconds: 25),
      );
      await expectLater(
        carol.controller.sendGroupText(record.id, 'still here?'),
        throwsA(isA<AppStateException>()),
      );

      await alice.controller.dissolveGroup(record.id);
      await until(
        () =>
            groupOn(alice, record.id)?.dissolved == true &&
            groupOn(bob, record.id)?.dissolved == true,
        description: 'the dissolve to reach the remaining members',
        timeout: const Duration(seconds: 25),
      );
      await expectLater(
        bob.controller.sendGroupText(record.id, 'anyone?'),
        throwsA(isA<AppStateException>()),
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a message owed to an offline member is queued and delivered on reconnect', () async {
      final hub = MemoryBeaconHub();
      final aliceId = await OwnerIdentity.generate();
      final bobId = await OwnerIdentity.generate();
      final carolId = await OwnerIdentity.generate();
      final secret = randomBytes(PairingSecret.keyBytes);
      // All three share one Owner Group secret, so Carol — started only
      // after the message is sent — is already a member when it appears.
      LocalProfile profileFor(
        OwnerIdentity identity,
        String alias,
        List<Fingerprint> others,
      ) => presetProfile(
        identity: identity,
        alias: alias,
        group: OwnerGroup(self: identity.fingerprint, members: others),
        secret: secret,
      );

      final alice = await startDevice(
        hub.a,
        'Alice',
        store: await storeFor(
          profileFor(aliceId, 'Alice', [
            bobId.fingerprint,
            carolId.fingerprint,
          ]),
        ),
      );
      final bob = await startDevice(
        hub.b,
        'Bob',
        store: await storeFor(
          profileFor(bobId, 'Bob', [aliceId.fingerprint, carolId.fingerprint]),
        ),
      );
      await until(
        () =>
            alice.controller.sessions.any(
              (session) => session.peer == bob.fingerprint,
            ) &&
            bob.controller.sessions.any(
              (session) => session.peer == alice.fingerprint,
            ),
        description: 'the preset-paired Devices to connect',
        timeout: const Duration(seconds: 25),
      );

      final record = await alice.controller.createGroup(
        name: 'Late',
        members: {bob.fingerprint, carolId.fingerprint},
      );
      await alice.controller.sendGroupText(record.id, 'see you later');
      await until(
        () => bob.controller.transfers.any(
          (view) => view.group == record.id && view.text == 'see you later',
        ),
        description: 'Bob to receive the message while Carol is absent',
        timeout: const Duration(seconds: 25),
      );

      // Carol joins the link only now: the group operation and the queued
      // message are both owed to her, and both have to arrive. The Session
      // is nudged rather than waited for — Discovery's own sweep has its
      // own pace, and the flush this test is about fires on the Session,
      // not on the sweep.
      final carol = await startDevice(
        hub.join(),
        'Carol',
        store: await storeFor(
          profileFor(carolId, 'Carol', [
            aliceId.fingerprint,
            bobId.fingerprint,
          ]),
        ),
      );
      final sessionDeadline = DateTime.now().add(const Duration(seconds: 25));
      while (!(alice.controller.sessions.any(
            (session) => session.peer == carol.fingerprint,
          ) &&
          carol.controller.sessions.any(
            (session) => session.peer == alice.fingerprint,
          ))) {
        if (DateTime.now().isAfter(sessionDeadline)) {
          fail('Carol to hold a Session with Alice');
        }
        for (final (from, to) in [
          (alice.controller, carolId.fingerprint),
          (carol.controller, aliceId.fingerprint),
        ]) {
          try {
            await from.connect(to);
          } on Object {
            // Already open, not diallable yet, or the other dial won.
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      final deliverDeadline = DateTime.now().add(const Duration(seconds: 30));
      while (!(groupOn(carol, record.id) != null &&
          carol.controller.transfers.any(
            (view) => view.group == record.id && view.text == 'see you later',
          ))) {
        if (DateTime.now().isAfter(deliverDeadline)) {
          fail('the queued group state and message to reach Carol');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a member added after the create converges like a founder', () async {
      final (alice, bob, carol) = await trio();
      final record = await alice.controller.createGroup(
        name: 'Team',
        members: {bob.fingerprint},
      );
      await until(
        () => groupOn(bob, record.id) != null,
        description: 'the create to reach Bob',
        timeout: const Duration(seconds: 25),
      );
      // Carol was never in the create's roster: the add operation is the
      // first she ever sees of the group, and it must be enough — the
      // adoption rule cannot demand the create she never received.
      expect(groupOn(carol, record.id), isNull);

      await alice.controller.addGroupMembers(record.id, {carol.fingerprint});
      await until(
        () =>
            groupOn(carol, record.id) != null &&
            groupOn(carol, record.id)!.memberCount == 3,
        description: 'the add to reach Carol',
        timeout: const Duration(seconds: 25),
      );
      for (final device in [alice, bob, carol]) {
        expect(groupOn(device, record.id)!.memberCount, 3);
      }
      // And the group actually works for her: a message she sends fans out.
      await carol.controller.sendGroupText(record.id, 'hello all');
      await until(
        () =>
            alice.controller.transfers.any(
              (view) =>
                  view.group == record.id &&
                  view.text == 'hello all' &&
                  view.peer == carol.fingerprint,
            ) &&
            bob.controller.transfers.any(
              (view) =>
                  view.group == record.id &&
                  view.text == 'hello all' &&
                  view.peer == carol.fingerprint,
            ),
        description: 'Carol\'s message to reach both members',
        timeout: const Duration(seconds: 25),
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('two members leaving in the same tick both converge', () async {
      final (alice, bob, carol) = await trio();
      final record = await alice.controller.createGroup(
        name: 'Team',
        members: {bob.fingerprint, carol.fingerprint},
      );
      await until(
        () =>
            groupOn(bob, record.id) != null &&
            groupOn(carol, record.id) != null,
        description: 'the group to reach every member',
        timeout: const Duration(seconds: 25),
      );

      // Both leaves are minted against the same seq: whichever arrives
      // second shares a sequence number with the state it corrects, and
      // must still be applied — a member that "left" but stayed on the
      // roster forever is the bug this pins down.
      await Future.wait([
        bob.controller.leaveGroup(record.id),
        carol.controller.leaveGroup(record.id),
      ]);
      await until(
        () => groupOn(alice, record.id)?.memberCount == 1,
        description: 'both leaves to reach Alice',
        timeout: const Duration(seconds: 25),
      );
      await until(
        () =>
            groupOn(bob, record.id) == null &&
            groupOn(carol, record.id) == null,
        description: 'both leavers to be gone from their own lists',
        timeout: const Duration(seconds: 25),
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'a member leaves and the roster converges without the creator',
      () async {
        final (alice, bob, carol) = await trio();
        final record = await alice.controller.createGroup(
          name: 'Team',
          members: {bob.fingerprint, carol.fingerprint},
        );
        await until(
          () =>
              groupOn(bob, record.id) != null &&
              groupOn(carol, record.id) != null,
          description: 'the group to reach every member',
          timeout: const Duration(seconds: 25),
        );

        await bob.controller.leaveGroup(record.id);
        await until(
          () =>
              groupOn(alice, record.id)?.memberCount == 2 &&
              groupOn(carol, record.id)?.memberCount == 2,
          description: 'the leave to reach the remaining members',
          timeout: const Duration(seconds: 25),
        );
        // Bob keeps the record for its history but it is no longer a member.
        final bobGroup = groupOn(bob, record.id);
        expect(bobGroup, isNull);
        expect(
          () => bob.controller.sendGroupText(record.id, 'still here?'),
          throwsA(isA<AppStateException>()),
        );
        // The creator cannot leave by leaving — that is what dissolve is for.
        await expectLater(
          alice.controller.leaveGroup(record.id),
          throwsA(isA<ArgumentError>()),
        );
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('a mention written under a local remark still notifies', () async {
      final (alice, bob, carol) = await trio();
      final record = await alice.controller.createGroup(
        name: 'Team',
        members: {bob.fingerprint, carol.fingerprint},
      );
      await until(
        () =>
            groupOn(bob, record.id) != null &&
            groupOn(carol, record.id) != null,
        description: 'the group to reach every member',
        timeout: const Duration(seconds: 25),
      );

      // '老王' is a name only Alice knows: it is her local remark for Bob,
      // not anything Bob announced. The envelope carries the token beside
      // the fingerprint so receivers verify the words rather than
      // re-deriving a name they never heard.
      alice.controller.setPeerRemark(bob.fingerprint, '老王');
      final mentions = alice.controller.mentionsInGroupText(
        record.id,
        '@老王 在吗',
      );
      expect(mentions, {bob.fingerprint});

      await alice.controller.sendGroupText(
        record.id,
        '@老王 在吗',
        mentions: mentions,
      );
      await until(
        () => bob.controller.transfers.any(
          (view) =>
              view.group == record.id &&
              view.text == '@老王 在吗' &&
              view.mentionsMe,
        ),
        description: 'Bob to be notified under his remark name',
        timeout: const Duration(seconds: 25),
      );
      await until(
        () => carol.controller.transfers.any(
          (view) => view.group == record.id && view.text == '@老王 在吗',
        ),
        description: 'Carol to receive the same message',
        timeout: const Duration(seconds: 25),
      );
      final carolView = carol.controller.transfers.singleWhere(
        (view) => view.group == record.id && view.text == '@老王 在吗',
      );
      expect(carolView.mentionsMe, isFalse);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a group and its conversation survive a restart', () async {
      final kept = MemoryMessageStore();
      final hub = MemoryBeaconHub();
      final alice = await startDevice(hub.a, 'Alice');
      // The profile store is what a restart keeps: the message store alone
      // would hand the second Device a new identity, and a group record
      // names its members by fingerprint.
      final bobStore = MemoryProfileStore();
      final bob = await startDevice(
        hub.b,
        'Bob',
        store: bobStore,
        messageStore: kept,
      );
      await pairUp(alice, bob);
      await connect(alice, bob);

      final record = await alice.controller.createGroup(
        name: 'Team',
        members: {bob.fingerprint},
      );
      await until(
        () => groupOn(bob, record.id) != null,
        description: 'the group to reach Bob',
        timeout: const Duration(seconds: 25),
      );
      await alice.controller.sendGroupText(record.id, 'see you at six');
      await until(
        () => bob.controller.transfers.any(
          (view) => view.group == record.id && view.text == 'see you at six',
        ),
        description: 'the message to reach Bob',
        timeout: const Duration(seconds: 25),
      );

      // The write is debounced, so the store is polled the way the
      // persistence tests poll it: what matters is that a restart reads
      // both the record and the message back.
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      StoredConversation? stored;
      while (DateTime.now().isBefore(deadline)) {
        stored = await loadConversation(kept);
        if (stored.groups.any((group) => group.id == record.id) &&
            stored.messages.any(
              (message) => message.text == 'see you at six',
            )) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        stored!.groups.any((group) => group.id == record.id),
        isTrue,
        reason: 'the group record was never written out',
      );
      expect(
        stored.messages.any((message) => message.text == 'see you at six'),
        isTrue,
        reason: 'the group message was never written out',
      );

      await bob.controller.close();
      final restarted = await startDevice(
        hub.b,
        'Bob',
        store: bobStore,
        messageStore: kept,
      );

      final group = groupOn(restarted, record.id);
      expect(
        group,
        isNotNull,
        reason: 'the record did not survive the restart',
      );
      expect(group!.name, 'Team');
      expect(group.memberCount, 2);
      expect(group.dissolved, isFalse);
      final restored = restarted.controller.transfers.singleWhere(
        (view) => view.group == record.id && view.text == 'see you at six',
      );
      expect(restored.direction, TransferDirection.incoming);
      expect(restored.state, TransferState.completed);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('a message owed across a sender restart is still delivered', () async {
      final hub = MemoryBeaconHub();
      final aliceId = await OwnerIdentity.generate();
      final carolId = await OwnerIdentity.generate();
      final secret = randomBytes(PairingSecret.keyBytes);
      final kept = MemoryMessageStore();
      LocalProfile profileFor(
        OwnerIdentity identity,
        String alias,
        List<Fingerprint> others,
      ) => presetProfile(
        identity: identity,
        alias: alias,
        group: OwnerGroup(self: identity.fingerprint, members: others),
        secret: secret,
      );

      // Carol is a member of the Owner Group and of the chat group, but no
      // Device of hers exists yet — everything sent to her waits in Alice's
      // outbox, on disk, before Alice herself goes away.
      final aliceStore = await storeFor(
        profileFor(aliceId, 'Alice', [carolId.fingerprint]),
      );
      final alice = await startDevice(
        hub.a,
        'Alice',
        store: aliceStore,
        messageStore: kept,
      );

      final record = await alice.controller.createGroup(
        name: 'Late',
        members: {carolId.fingerprint},
      );
      await alice.controller.sendGroupText(record.id, 'see you later');

      // The owed copies — the create operation and the message — have to be
      // in the file before the restart, or the test would be asserting
      // nothing about durability.
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      StoredConversation? stored;
      while (DateTime.now().isBefore(deadline)) {
        stored = await loadConversation(kept);
        if (stored.groupOutbox.isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        stored!.groupOutbox,
        isNotEmpty,
        reason: 'nothing was ever queued for the absent member',
      );

      await alice.controller.close();
      final aliceAgain = await startDevice(
        hub.a,
        'Alice',
        store: aliceStore,
        messageStore: kept,
      );

      // Carol appears only now. The Session is nudged rather than waited
      // for, the way the late-join test does it: the flush this test is
      // about fires on the Session, not on Discovery's own sweep.
      final carol = await startDevice(
        hub.join(),
        'Carol',
        store: await storeFor(
          profileFor(carolId, 'Carol', [aliceId.fingerprint]),
        ),
      );
      final sessionDeadline = DateTime.now().add(const Duration(seconds: 25));
      while (!(aliceAgain.controller.sessions.any(
            (session) => session.peer == carol.fingerprint,
          ) &&
          carol.controller.sessions.any(
            (session) => session.peer == aliceId.fingerprint,
          ))) {
        if (DateTime.now().isAfter(sessionDeadline)) {
          fail('Carol to hold a Session with Alice');
        }
        for (final (from, to) in [
          (aliceAgain.controller, carolId.fingerprint),
          (carol.controller, aliceId.fingerprint),
        ]) {
          try {
            await from.connect(to);
          } on Object {
            // Already open, not diallable yet, or the other dial won.
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }

      final deliverDeadline = DateTime.now().add(const Duration(seconds: 30));
      while (!(groupOn(carol, record.id) != null &&
          carol.controller.transfers.any(
            (view) => view.group == record.id && view.text == 'see you later',
          ))) {
        if (DateTime.now().isAfter(deliverDeadline)) {
          fail('the queued group state and message to reach Carol');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('screenshot settings', () {
    test('并发 setScreenshotHotkey 串行落盘且参数校验走异步 ArgumentError', () async {
      final store = _ControlledProfileStore();
      final device = await startDevice(
        MemoryBeaconHub().a,
        'Alice',
        store: store,
      );
      final controller = device.controller;

      await expectLater(
        controller.setScreenshotHotkey('Alt+Shift+Q'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        controller.setScreenshotHotkey('f01'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        controller.setScreenshotHotkey('win+d'),
        throwsA(isA<ArgumentError>()),
      );
      // 过滤掉 controller.start() 初次落盘的记录，只观察后续改键写入。
      store.startedHotkeys.clear();
      store.completedHotkeys.clear();
      store.maxActiveSaves = 0;
      expect(store.startedHotkeys, isEmpty);
      expect(controller.screenshotHotkey, defaultScreenshotHotkey);

      final firstStarted = Completer<void>();
      final releaseFirst = Completer<void>();
      store.beforeWrite = (profile) async {
        if (profile['screenshotHotkey'] == 'ctrl+shift+f' &&
            !firstStarted.isCompleted) {
          firstStarted.complete();
          await releaseFirst.future;
        }
      };

      final first = controller.setScreenshotHotkey('ctrl+shift+f');
      final second = controller.setScreenshotHotkey('ctrl+shift+g');
      await firstStarted.future;

      // 第一次写盘被人为阻塞时，第二次绝不能并发进入 store.save，
      // 内存当前值仍是先写入的 F（由串行队列保证先后顺序）。
      expect(controller.screenshotHotkey, 'ctrl+shift+f');
      expect(store.maxActiveSaves, 1);
      expect(store.completedHotkeys, isEmpty);

      releaseFirst.complete();
      await Future.wait([first, second]);
      store.beforeWrite = null;

      expect(store.maxActiveSaves, 1);
      expect(store.completedHotkeys, ['ctrl+shift+f', 'ctrl+shift+g']);
      expect(controller.screenshotHotkey, 'ctrl+shift+g');
      expect(_storedHotkey(await store.load()), 'ctrl+shift+g');
    });

    test('第一次改键延迟写盘失败后回滚并 notify，第二次仍生效且内存与磁盘一致', () async {
      final store = _ControlledProfileStore();
      final device = await startDevice(
        MemoryBeaconHub().a,
        'Alice',
        store: store,
      );
      final controller = device.controller;
      final notifiedValues = <String>[];
      final subscription = controller.changes.listen((_) {
        notifiedValues.add(controller.screenshotHotkey);
      });
      addTearDown(subscription.cancel);

      final firstStarted = Completer<void>();
      final releaseFirst = Completer<void>();
      store.beforeWrite = (profile) async {
        if (profile['screenshotHotkey'] == 'ctrl+shift+f') {
          firstStarted.complete();
          await releaseFirst.future;
        }
      };
      store.failProfile = (profile) =>
          profile['screenshotHotkey'] == 'ctrl+shift+f';

      final first = controller.setScreenshotHotkey('ctrl+shift+f');
      final second = controller.setScreenshotHotkey('ctrl+shift+g');
      await firstStarted.future;
      expect(store.maxActiveSaves, 1);
      releaseFirst.complete();

      await expectLater(first, throwsA(isA<FileSystemException>()));
      // 第一次失败回滚与第二次成功提交都会触发 notify（_changes 为异步广播流，
      // 投递时内存已是最终的 G；单次失败无后续写入时回滚 notify 恢复旧键 A
      // 由下方专项用例验证）。
      await Future<void>.delayed(Duration.zero);
      expect(notifiedValues, isNotEmpty);
      await second;
      await Future<void>.delayed(Duration.zero);

      expect(controller.screenshotHotkey, 'ctrl+shift+g');
      expect(_storedHotkey(await store.load()), 'ctrl+shift+g');
      expect(store.completedHotkeys, isNot(contains('ctrl+shift+f')));
      expect(store.completedHotkeys.last, 'ctrl+shift+g');
      expect(notifiedValues.last, 'ctrl+shift+g');
    });

    test('改键与总开关回滚时也触发 notify，使宿主把原生热键恢复为旧值', () async {
      final store = _ControlledProfileStore();
      final device = await startDevice(
        MemoryBeaconHub().a,
        'Alice',
        store: store,
      );
      final controller = device.controller;
      final transientValues = <String>[];
      final nativeSnapshots = <String>[];
      store.beforeWrite = (profile) async {
        transientValues.add(
          '${profile['screenshotEnabled']}:${profile['screenshotHotkey']}',
        );
      };
      // 模拟宿主订阅 controller.changes 并把当前内存热键同步到系统。
      final subscription = controller.changes.listen((_) {
        nativeSnapshots.add(
          '${controller.screenshotEnabled}:${controller.screenshotHotkey}',
        );
      });
      addTearDown(subscription.cancel);

      store.failProfile = (profile) =>
          profile['screenshotHotkey'] == 'ctrl+shift+f';
      await expectLater(
        controller.setScreenshotHotkey('ctrl+shift+f'),
        throwsA(isA<FileSystemException>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.screenshotHotkey, defaultScreenshotHotkey);
      // store.save 期间内存曾瞬时变为 F，失败回滚后通过 notify 让宿主恢复为 A。
      expect(transientValues, ['true:ctrl+shift+f']);
      expect(nativeSnapshots, ['true:$defaultScreenshotHotkey']);

      transientValues.clear();
      nativeSnapshots.clear();
      store.failProfile = (profile) => profile['screenshotEnabled'] == false;
      await expectLater(
        controller.setScreenshotEnabled(false),
        throwsA(isA<FileSystemException>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.screenshotEnabled, isTrue);
      expect(transientValues, ['false:$defaultScreenshotHotkey']);
      expect(nativeSnapshots, ['true:$defaultScreenshotHotkey']);
    });

    test('saveLocalProfile 在首个 await 前快照 JSON，后一次内存修改不污染前一次写盘', () async {
      final inner = MemoryProfileStore();
      final identity = await OwnerIdentity.generate();
      final profile = DeviceProfile(
        self: identity.fingerprint,
        alias: 'Alice',
        platform: DevicePlatform.windows,
      )..screenshotHotkey = 'ctrl+shift+f';
      final local = LocalProfile(identity: identity, profile: profile);
      final slowStore = _DelayedFirstSaveStore(inner);

      final firstSave = saveLocalProfile(local, slowStore);
      // profileJson 在 saveLocalProfile 首个 await 前已同步快照，随后即使内存
      // 在 exportSeed 微任务完成、store.save 被调用之前就发生修改也不会污染快照。
      local.profile.screenshotHotkey = 'ctrl+shift+g';
      await slowStore.enteredStoreSave.future;
      slowStore.releaseFirstSave.complete();
      await firstSave;
      await saveLocalProfile(local, inner);

      // 第一次 store.save 收到的 JSON 必须是快照 F，而不是被后续修改污染的 G。
      expect(_storedHotkey(slowStore.firstSaved), 'ctrl+shift+f');
      expect(_storedHotkey(await inner.load()), 'ctrl+shift+g');
    });
  });
}

final class _ControlledProfileStore implements ProfileStore {
  final _inner = MemoryProfileStore();
  final startedHotkeys = <String>[];
  final completedHotkeys = <String>[];
  int activeSaves = 0;
  int maxActiveSaves = 0;

  bool Function(Map<String, Object?> profile)? failProfile;
  Future<void> Function(Map<String, Object?> profile)? beforeWrite;

  @override
  Future<Map<String, Object?>?> load() => _inner.load();

  @override
  Future<void> save(Map<String, Object?> json) async {
    final profile = Map<String, Object?>.from(json['profile']! as Map);
    final hotkey = profile['screenshotHotkey']! as String;
    startedHotkeys.add(hotkey);
    activeSaves++;
    if (activeSaves > maxActiveSaves) maxActiveSaves = activeSaves;
    try {
      final hook = beforeWrite;
      if (hook != null) await hook(profile);
      final shouldFail = failProfile?.call(profile) ?? false;
      if (shouldFail) {
        throw const FileSystemException('simulated disk full');
      }
      await _inner.save(json);
      completedHotkeys.add(hotkey);
    } finally {
      activeSaves--;
    }
  }
}

String? _storedHotkey(Map<String, Object?>? json) {
  final profile = json?['profile'] as Map?;
  return profile?['screenshotHotkey'] as String?;
}

final class _DelayedFirstSaveStore implements ProfileStore {
  _DelayedFirstSaveStore(this._inner);

  final ProfileStore _inner;
  Map<String, Object?>? firstSaved;
  final enteredStoreSave = Completer<void>();
  final releaseFirstSave = Completer<void>();
  var _calls = 0;

  @override
  Future<Map<String, Object?>?> load() => _inner.load();

  @override
  Future<void> save(Map<String, Object?> json) async {
    _calls++;
    if (_calls == 1) {
      enteredStoreSave.complete();
      await releaseFirstSave.future;
      firstSaved = Map<String, Object?>.from(json);
    }
    await _inner.save(json);
  }
}
