import '../clipboard/clipboard_capability.dart';
import '../emoji/emoji_table.dart';
import '../emoji/recent_emoji_store.dart';
import 'bubble_skin.dart';
import '../host/close_behaviour.dart';
import '../identity/device_descriptor.dart';
import '../identity/fingerprint.dart';
import '../identity/owner_group.dart';
import '../screenshot/capture_action.dart';
import '../update/update_check_interval.dart';

/// A Device this one has dealt with before, remembered so it can be reached
/// and recognised again without Discovery.
///
/// A Known Device is *observations*, not trust. Nothing here grants the peer
/// anything: membership of the Owner Group is the trust decision, and it is
/// recorded there, not here.
final class KnownDevice {
  const KnownDevice({
    required this.fingerprint,
    required this.alias,
    required this.platform,
    this.lastSeen,
    this.lastAddress,
  });

  /// The Device's stable identity.
  final Fingerprint fingerprint;

  /// The Alias the Device last announced. Self-reported, and shown as such.
  final String alias;

  /// The platform the Device last announced.
  final DevicePlatform platform;

  /// When this Device last interacted with the peer, in UTC.
  final DateTime? lastSeen;

  /// The address the peer was last reached at, if it was reached at all.
  final String? lastAddress;

  /// A copy with [alias], [platform], [lastSeen] or [lastAddress] replaced.
  KnownDevice copyWith({
    String? alias,
    DevicePlatform? platform,
    DateTime? lastSeen,
    String? lastAddress,
  }) => KnownDevice(
    fingerprint: fingerprint,
    alias: alias ?? this.alias,
    platform: platform ?? this.platform,
    lastSeen: lastSeen ?? this.lastSeen,
    lastAddress: lastAddress ?? this.lastAddress,
  );

  Map<String, Object?> toJson() => {
    'fp': fingerprint.hex,
    'alias': alias,
    'platform': platform.wireName,
    if (lastSeen != null) 'seen': lastSeen!.toUtc().toIso8601String(),
    if (lastAddress != null) 'addr': lastAddress,
  };

  static KnownDevice fromJson(Map<String, Object?> json) => KnownDevice(
    fingerprint: Fingerprint(_string(json, 'fp')),
    alias: _string(json, 'alias'),
    platform: DevicePlatform.fromWireName(_string(json, 'platform')),
    lastSeen: _optionalDateTime(json, 'seen'),
    lastAddress: _optionalString(json, 'addr'),
  );

  @override
  bool operator ==(Object other) =>
      other is KnownDevice && other.fingerprint == fingerprint;

  @override
  int get hashCode => fingerprint.hashCode;

  @override
  String toString() => 'KnownDevice(${fingerprint.short()}, "$alias")';

  static String _string(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value is! String) {
      throw FormatException('"$key" must be a string');
    }
    return value;
  }

  static String? _optionalString(Map<String, Object?> json, String key) {
    final value = json[key];
    if (value == null) return null;
    if (value is! String) {
      throw FormatException('"$key" must be a string when present');
    }
    return value;
  }

  static DateTime? _optionalDateTime(Map<String, Object?> json, String key) {
    final raw = _optionalString(json, key);
    if (raw == null) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) {
      throw FormatException('"$key" is not an ISO-8601 timestamp: "$raw"');
    }
    return parsed;
  }
}

/// Everything this Device knows about itself and the peers it has met.
///
/// This is the model, not the machinery. Loading and saving the profile is
/// the store's concern; claiming the identity on the wire is the handshake's;
/// what is here is the *state* those layers read and write:
///
/// * `alias` and `platform` — what this Device announces about itself;
/// * `group` — the Owner Group, which decides who may receive Mirrors;
/// * `favorites` — peers the user has marked as trusted. A marker the UI shows
///   and nothing more: per-Transfer confirmation is asked of every offer, from
///   every peer, favorited or not (`LocalTransferController` never answers one
///   on the user's behalf). Deliberately weaker than group membership, and
///   deliberately not a way to skip a prompt — see
///   `2026-09-30-pairing-requests-instead-of-a-window.md`;
/// * `clipboardPeers` — the peers the user has added to the clipboard-sharing
///   whitelist. Deliberately **empty by default**: group membership says a
///   Device may hold a Session, and says nothing about whether it may read
///   this clipboard. Until the user ticks a peer on the Clipboard surface,
///   nothing is mirrored in either direction (see the sharing-whitelist gate
///   in `ClipboardMirror`, the fourth of its four);
/// * `incomingDirectory` — where the user wants received files to land. Null
///   means "not chosen", and the platform's own default (Downloads on Windows,
///   the app's directory on Android) applies. This is a *preference*, not
///   permission: it decides the folder offered in the accept dialog, and
///   nothing about whether a Transfer may be accepted at all;
/// * `closeBehaviour` — what the window's close button does. Here rather than
///   in the window because the window cannot remember anything: it is the thing
///   that goes away. The host is told which one is in force as the app starts
///   and whenever it changes;
/// * `autostartPreference` — whether the start-with-Windows choice has been
///   made, and which way. Null means "never decided": the operating system
///   still holds the entry itself, and this is only the record that decides
///   whether the app's default may still apply. A Device minted before the
///   default flipped reads as decided-once, so an existing install is never
///   switched on behind the user's back;
/// * `firewallCheckDone` — whether the one-time startup firewall offer has
///   run its course: the check either found the ports open (or the question
///   did not apply) or the user answered the dialog. False is "not yet
///   settled", which a probe that could not answer leaves in place so the
///   next launch asks again;
/// * `known` — every Device met, favorited or not, for redial without
///   Discovery;
/// * `remarks` — the names the user gave peers on this Device. Local labels
///   keyed by Fingerprint: never announced, never synced, and cleared with
///   the peer when [forgetDevice] runs.
///
/// Mutators mutate in place. A profile is the live state of a running
/// Device, not a value object: an app layer holds one and lets the sessions,
/// automatic connection flow and the UI all read the same truth.
final class DeviceProfile {
  DeviceProfile({
    required this.self,
    required String alias,
    required this.platform,
    OwnerGroup? group,
    Set<Fingerprint> favorites = const {},
    Set<Fingerprint> clipboardPeers = const {},
    Map<String, KnownDevice> known = const {},
    Map<String, String> remarks = const {},
    List<String> recentEmojis = const [],
    this.incomingDirectory,
    this.closeBehaviour = CloseBehaviour.minimiseToTray,
    this.autostartPreference,
    this.firewallCheckDone = false,
    this.updateCheckInterval = UpdateCheckInterval.hourly,
    this.screenshotEnabled = true,
    this.screenshotHotkey = defaultScreenshotHotkey,
    Map<CaptureAction, String>? captureKeys,
    this.outgoingBubbleSkin,
    this.incomingBubbleSkin,
  }) : alias = DeviceProfile._sanitise(alias),
       group = group ?? OwnerGroup(self: self),
       captureKeys = {...defaultCaptureKeys, ...?captureKeys},
       _favorites = {...favorites}
         ..removeWhere((favourite) => favourite == self),
       _clipboardPeers = {...clipboardPeers}
         ..removeWhere((peer) => peer == self),
       _known = {...known}
         ..removeWhere((_, device) => device.fingerprint == self),
       _remarks = {
         for (final entry in remarks.entries)
           if (entry.key != self.hex && entry.value.trim().isNotEmpty)
             entry.key: _sanitise(entry.value),
       } {
    setRecentEmojis(recentEmojis);
  }

  /// This Device's own Fingerprint, from its [OwnerIdentity].
  ///
  /// Present as a field rather than derived from an identity here so the
  /// profile stays serialisable and testable without key material.
  final Fingerprint self;

  /// The Alias this Device announces. Sanitised exactly as a peer-supplied
  /// one would be: the same hostile-name rules apply to a name typed into
  /// this Device's own settings screen.
  String alias;

  /// The platform this Device runs on.
  final DevicePlatform platform;

  /// The Owner Group this Device belongs to. Always contains [self].
  OwnerGroup group;

  /// Where the user wants received files to land, or null for the platform's
  /// own default.
  ///
  /// Stored as the user typed or chose it, not resolved: a path that does not
  /// exist yet is still a folder the accept dialog can offer to create, and
  /// resolving it here would turn a choice into a failure on a machine where
  /// the drive is not mounted right now.
  String? incomingDirectory;

  /// What the window's close button does.
  ///
  /// Mutable and persisted, unlike the window itself: this outlives the thing
  /// it describes, and is read at startup to tell the host what to do — see
  /// [CloseBehaviour].
  CloseBehaviour closeBehaviour;

  /// Whether starting with the system has been decided, and which way.
  ///
  /// Three states, not two: null is "never decided", which is what a profile
  /// written before the choice existed — and a brand-new Device — carries. The
  /// entry itself lives in the operating system and is read back from there
  /// every launch; this field only records that the app's default-on has
  /// already had its one chance to apply, so it is never applied twice and a
  /// user's later "off" is not overwritten by it. See
  /// `2026-11-09-windows-autostart-defaults-on.md`.
  bool? autostartPreference;

  /// Whether the startup firewall offer has been settled — see the class doc.
  ///
  /// Written by the app layer once the offer is answered or rendered
  /// unnecessary, and read at startup to decide whether the check runs at
  /// all. Persisted like the other preferences: the offer is once per
  /// install, not once per process.
  bool firewallCheckDone;

  /// How often this Device asks GitHub whether a newer build has been
  /// published.
  ///
  /// Mutable and persisted, like [closeBehaviour]: the question "how often may
  /// this app reach out" has no meaning for a process that is not running, so
  /// the answer has to survive restarts. Defaults to hourly, which is what a
  /// tool whose whole point is receiving things quietly was shipped for.
  UpdateCheckInterval updateCheckInterval;

  /// Whether the screenshot feature is switched on.
  ///
  /// On for a new Device: the hotkey only answers when the user presses it,
  /// and the capture it opens is one Esc away from nothing — the cost of a
  /// forgotten feature is lower than the cost of a feature nobody finds.
  /// A profile written before this default flipped keeps its stored value,
  /// so an install that was never asked is not changed retroactively.
  /// Turning it off stops new captures and unregisters the hotkey; pins and
  /// history that already exist stay — they are the user's pictures, not
  /// the feature's state.
  bool screenshotEnabled;

  /// The accelerator that summons the capture overlay, as
  /// `modifier+modifier+key` in lower case — `ctrl+shift+a`.
  ///
  /// A string rather than a structure because the format is the wire format:
  /// the settings screen records it, the host parses it, and a profile
  /// written by a newer version that knows more modifiers still reads as a
  /// string here. [defaultScreenshotHotkey] is what an untouched profile
  /// resolves to.
  String screenshotHotkey;

  /// The bubble skin for messages this Device sends, or null for the theme's
  /// own colours.
  ///
  /// User data rather than a palette: a gradient or an image the user picked,
  /// kept here beside the other preferences and applied only to this
  /// installation — it is never announced and never synced. See
  /// [BubbleSkin] for the two fills a bubble can wear.
  BubbleSkin? outgoingBubbleSkin;

  /// The bubble skin for messages this Device receives, or null for the
  /// theme's own colours. Independent of [outgoingBubbleSkin]: the two sides
  /// of a conversation are styled separately because they are read
  /// separately.
  BubbleSkin? incomingBubbleSkin;

  /// The key bindings inside the capture overlay, one per [CaptureAction].
  ///
  /// Unlike [screenshotHotkey] these are matched by the overlay window
  /// itself, while it has the keyboard to itself — so a bare `q` is a legal
  /// binding here where the global hotkey would refuse it. Values are the
  /// normalized `modifier+key` strings [isCaptureHotkey] accepts; an action
  /// absent from the map resolves to [defaultCaptureKey].
  Map<CaptureAction, String> captureKeys;

  /// The binding currently in effect for [action] — the stored one, or the
  /// default when the map has none.
  String captureKey(CaptureAction action) =>
      captureKeys[action] ?? defaultCaptureKey(action);

  /// Sets the binding for [action] and answers nothing.
  ///
  /// [accelerator] must satisfy [isCaptureHotkey] and must not collide with
  /// another action's binding — two actions on one key would make the
  /// overlay's key handling a coin flip, so the second claim is refused
  /// here, where the user can still see why, rather than in the overlay,
  /// where it would look like a dead key.
  void setCaptureKey(CaptureAction action, String accelerator) {
    final normalized = normalizeCaptureHotkey(accelerator);
    if (normalized == null || !isAllowedOverlayHotkey(normalized)) {
      throw ArgumentError.value(accelerator, 'accelerator');
    }
    for (final other in CaptureAction.values) {
      if (other != action && captureKey(other) == normalized) {
        throw ArgumentError.value(
          accelerator,
          'accelerator',
          'already bound to ${other.wireName}',
        );
      }
    }
    captureKeys[action] = normalized;
  }

  final Set<Fingerprint> _favorites;
  final Set<Fingerprint> _clipboardPeers;
  final Map<String, KnownDevice> _known;
  final Map<String, String> _remarks;
  List<String> _recentEmojis = const [];

  /// The Fingerprints marked as favorites, sorted.
  List<Fingerprint> get favorites => _favorites.toList()..sort();

  /// Whether [fingerprint] is a favorite.
  bool isFavorite(Fingerprint fingerprint) => _favorites.contains(fingerprint);

  /// Sets whether [fingerprint] is a favorite.
  ///
  /// Marking [self] is a no-op: favoriting yourself would let a Device skip
  /// its own confirmation prompts, which is meaningless at best.
  void setFavorite(Fingerprint fingerprint, {required bool value}) {
    if (fingerprint == self) return;
    if (value) {
      _favorites.add(fingerprint);
    } else {
      _favorites.remove(fingerprint);
    }
  }

  /// Whether [fingerprint] may receive a Mirror without user action.
  bool canMirrorTo(Fingerprint fingerprint) => group.contains(fingerprint);

  /// The Fingerprints allowed to share the clipboard with this Device, sorted.
  List<Fingerprint> get clipboardPeers => _clipboardPeers.toList()..sort();

  /// Whether [fingerprint] is on the clipboard-sharing whitelist.
  bool isClipboardPeer(Fingerprint fingerprint) =>
      _clipboardPeers.contains(fingerprint);

  /// Sets whether [fingerprint] may share the clipboard with this Device.
  ///
  /// Adding [self] is a no-op: the whitelist decides which *peers* this
  /// Device exchanges clipboard entries with, and this Device is not one of
  /// its own peers.
  void setClipboardPeer(Fingerprint fingerprint, {required bool value}) {
    if (fingerprint == self) return;
    if (value) {
      _clipboardPeers.add(fingerprint);
    } else {
      _clipboardPeers.remove(fingerprint);
    }
  }

  /// Records or refreshes what is known about a peer.
  ///
  /// The fingerprint comes from the map key *and* the entry; when they
  /// disagree the entry wins, because the entry is the claim being made about
  /// itself. Storing the peer under a fingerprint it did not announce would
  /// let one Device poison another's record.
  void noteDevice(KnownDevice device) {
    if (device.fingerprint == self) return;
    _known[device.fingerprint.hex] = device;
  }

  /// Forgets everything this Device knows about [fingerprint].
  ///
  /// The one place a hard deletion updates: the known-device record, the
  /// favorite marker, the clipboard-sharing whitelist and the Owner Group
  /// membership all describe the same peer, and a deletion that misses one of
  /// them would leave a permission whose owner is no longer listed.
  void forgetDevice(Fingerprint fingerprint) {
    if (fingerprint == self) return;
    _known.remove(fingerprint.hex);
    _remarks.remove(fingerprint.hex);
    _favorites.remove(fingerprint);
    _clipboardPeers.remove(fingerprint);
    group = group.without(fingerprint);
  }

  /// What is known about [fingerprint], or null when the Device is unknown.
  KnownDevice? known(Fingerprint fingerprint) => _known[fingerprint.hex];

  /// The Remark the user gave [fingerprint] on this Device, or null.
  ///
  /// A Remark is a local label: it is what this Device calls the peer on
  /// screen, it is never announced on the wire, and no other Device ever
  /// sees it. It is keyed by Fingerprint so it survives the peer's address
  /// changing underneath it.
  String? remarkFor(Fingerprint fingerprint) => _remarks[fingerprint.hex];

  /// Sets or clears the Remark [fingerprint] is shown under on this Device.
  ///
  /// A blank [remark] clears it, which is how the user goes back to the
  /// announced name or address. [self] cannot be remarked: the Remark exists
  /// to tell *other* Devices apart, and this Device already has its Alias.
  /// The value is sanitised by the same rules a peer-announced name gets,
  /// because it lands in the same lists.
  void setRemark(Fingerprint fingerprint, String? remark) {
    if (fingerprint == self) return;
    final trimmed = remark?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      _remarks.remove(fingerprint.hex);
      return;
    }
    _remarks[fingerprint.hex] = _sanitise(trimmed);
  }

  /// The faces the composer's Recent strip should draw, newest first.
  List<String> get recentEmojis => List.unmodifiable(_recentEmojis);

  /// Makes [face] the most recently used emoticon, and answers the strip.
  ///
  /// A face outside the picker's table is refused: the strip is the fast path
  /// to faces this build can send, and a face nobody can choose again is not
  /// worth the space it would take.
  void rememberEmoji(String face) {
    _recentEmojis = rememberRecentEmoji(emojiFaces, _recentEmojis, face: face);
  }

  void setRecentEmojis(List<String> faces) {
    final known = emojiFaces.toSet();
    _recentEmojis = [
      for (final face in faces)
        if (known.contains(face)) face,
    ].take(recentEmojiLimit).toList();
  }

  /// Every Known Device, sorted by fingerprint.
  List<KnownDevice> get knownDevices =>
      _known.values.toList()
        ..sort((a, b) => a.fingerprint.compareTo(b.fingerprint));

  /// Sets where received files should land.
  ///
  /// An empty or whitespace-only [path] means "no choice", which is how the
  /// user goes back to the platform's default — a null-and-empty distinction
  /// would be a distinction the settings screen has no way to show.
  void setIncomingDirectory(String? path) {
    final trimmed = path?.trim();
    incomingDirectory = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  Map<String, Object?> toJson() => {
    'self': self.hex,
    'alias': alias,
    'platform': platform.wireName,
    'group': group.toJson(),
    'favorites': [for (final favorite in favorites) favorite.hex],
    'clipboardPeers': [for (final peer in clipboardPeers) peer.hex],
    if (incomingDirectory != null) 'incomingDirectory': incomingDirectory,
    'closeBehaviour': closeBehaviour.wireName,
    if (autostartPreference != null) 'autostartPreference': autostartPreference,
    'firewallCheckDone': firewallCheckDone,
    'updateCheckInterval': updateCheckInterval.wireName,
    'screenshotEnabled': screenshotEnabled,
    'screenshotHotkey': screenshotHotkey,
    'captureKeys': {
      for (final action in CaptureAction.values)
        action.wireName: captureKey(action),
    },
    if (outgoingBubbleSkin != null)
      'outgoingBubbleSkin': outgoingBubbleSkin!.toJson(),
    if (incomingBubbleSkin != null)
      'incomingBubbleSkin': incomingBubbleSkin!.toJson(),
    'known': [for (final device in knownDevices) device.toJson()],
    if (_remarks.isNotEmpty)
      'remarks': {
        for (final key in _remarks.keys.toList()..sort()) key: _remarks[key],
      },
    'recentEmojis': recentEmojis,
  };

  static DeviceProfile fromJson(Map<String, Object?> json) {
    final rawGroup = json['group'];
    final rawFavorites = json['favorites'];
    final rawClipboardPeers = json['clipboardPeers'];
    final rawKnown = json['known'];
    final rawRemarks = json['remarks'];
    final rawRecentEmojis = json['recentEmojis'];
    final platform = DevicePlatform.fromWireName(_string(json, 'platform'));
    final self = Fingerprint(_string(json, 'self'));
    final group = rawGroup == null
        ? null
        : OwnerGroup.fromJson(_object(rawGroup, 'group'));
    final favorites = <Fingerprint>{};
    if (rawFavorites is List) {
      for (final entry in rawFavorites) {
        if (entry is! String) {
          throw FormatException('"favorites[]" must be a string');
        }
        favorites.add(Fingerprint(entry));
      }
    }
    final clipboardPeers = <Fingerprint>{};
    if (rawClipboardPeers is List) {
      for (final entry in rawClipboardPeers) {
        if (entry is! String) {
          throw FormatException('"clipboardPeers[]" must be a string');
        }
        clipboardPeers.add(Fingerprint(entry));
      }
    }
    final known = <String, KnownDevice>{};
    if (rawKnown is List) {
      for (final entry in rawKnown) {
        final device = KnownDevice.fromJson(_object(entry, 'known[]'));
        known[device.fingerprint.hex] = device;
      }
    }
    final remarks = <String, String>{};
    if (rawRemarks is Map) {
      for (final entry in rawRemarks.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String || value is! String) {
          throw const FormatException('"remarks" entries must be strings');
        }
        // The key is a Fingerprint like every other peer reference in this
        // file: an entry under a key that is not one could never be looked
        // up, and keeping it would let a damaged file grow silently.
        Fingerprint(key);
        remarks[key] = value;
      }
    }
    final recentEmojis = <String>[];
    if (rawRecentEmojis is List) {
      for (final entry in rawRecentEmojis) {
        if (entry is! String) {
          throw FormatException('"recentEmojis[]" must be a string');
        }
        recentEmojis.add(entry);
      }
    }
    return DeviceProfile(
      self: self,
      alias: _string(json, 'alias'),
      platform: platform,
      group: group,
      favorites: favorites,
      clipboardPeers: clipboardPeers,
      known: known,
      remarks: remarks,
      recentEmojis: recentEmojis,
      incomingDirectory: _optionalString(json, 'incomingDirectory'),
      closeBehaviour: _closeBehaviour(json['closeBehaviour']),
      autostartPreference: json['autostartPreference'] is bool
          ? json['autostartPreference'] as bool
          : null,
      firewallCheckDone: json['firewallCheckDone'] is bool
          ? json['firewallCheckDone'] as bool
          : false,
      updateCheckInterval: _updateCheckInterval(json['updateCheckInterval']),
      screenshotEnabled: json['screenshotEnabled'] is bool
          ? json['screenshotEnabled'] as bool
          : false,
      screenshotHotkey: _screenshotHotkey(json['screenshotHotkey']),
      captureKeys: _captureKeys(json['captureKeys']),
      outgoingBubbleSkin: BubbleSkin.fromJson(json['outgoingBubbleSkin']),
      incomingBubbleSkin: BubbleSkin.fromJson(json['incomingBubbleSkin']),
    );
  }

  @override
  String toString() =>
      'DeviceProfile(${self.short()}, "$alias", '
      '${group.length} group, ${_favorites.length} favorites, '
      '${_clipboardPeers.length} clipboard peers, '
      '${_known.length} known, ${_remarks.length} remarks, '
      'close ${closeBehaviour.wireName}, '
      'update ${updateCheckInterval.wireName})';

  /// Delegated to [DeviceDescriptor.sanitiseAlias], so a name is sanitised
  /// identically wherever it enters the system: a name typed into this
  /// Device's own settings screen gets exactly the hostile-name rules a peer
  /// announces through.
  static String _sanitise(String raw) => DeviceDescriptor.sanitiseAlias(raw);
}

String _string(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String) {
    throw FormatException('"$key" must be a string, got ${value.runtimeType}');
  }
  return value;
}

String? _optionalString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('"$key" must be a string when present');
  }
  return value;
}

Map<String, Object?> _object(Object? value, String where) {
  if (value is! Map) {
    throw FormatException('$where must be an object, got ${value.runtimeType}');
  }
  return value.cast<String, Object?>();
}

/// Reads the close-button preference, falling back to the default.
///
/// Tolerant in both directions: a profile written before this key existed has
/// none, and a value a *newer* version invented is not damage to an older one.
/// Both of those mean "the user has not said otherwise", which is exactly what
/// the default is for — and a preference is not worth refusing to open a
/// Device's identity file over.
CloseBehaviour _closeBehaviour(Object? value) {
  if (value is! String) return CloseBehaviour.minimiseToTray;
  return CloseBehaviour.fromWireName(value) ?? CloseBehaviour.minimiseToTray;
}

/// Reads the update-check interval, falling back to the default.
///
/// Tolerant in both directions, the same way [CloseBehaviour] is: a profile
/// written before this key existed has none, and a value a *newer* version
/// invented is not damage to an older one. Both of those mean "the user has
/// not said otherwise", which is exactly what the default is for.
UpdateCheckInterval _updateCheckInterval(Object? value) {
  if (value is! String) return UpdateCheckInterval.hourly;
  return UpdateCheckInterval.fromWireName(value) ?? UpdateCheckInterval.hourly;
}

/// Reads the screenshot hotkey, falling back to the default.
///
/// Tolerant the same way the other preferences are: an absent or malformed
/// value means "the user has not said otherwise". A hotkey that cannot be
/// parsed is worse than the default — the settings screen offers the recorded
/// string back for editing either way.
String _screenshotHotkey(Object? value) {
  if (value is! String) return defaultScreenshotHotkey;
  return isScreenshotHotkey(value)
      ? (normalizeCaptureHotkey(value) ?? defaultScreenshotHotkey)
      : defaultScreenshotHotkey;
}

/// Reads the capture-overlay bindings, tolerant per action.
///
/// Each action resolves independently: a missing key, a malformed binding
/// or one this build's grammar refuses all mean "the user has not said
/// otherwise" for *that* action, which is its default — a profile written
/// by a newer version that knows more keys still opens. Actions are
/// visited in enum order so a binding that collides with an already-claimed
/// one loses to the earlier action. Should a hand-edited file claim every
/// default too, the action parks on an `f13`–`f24` key — obscure, valid,
/// and guaranteed free, because only five other actions can claim keys.
Map<CaptureAction, String> _captureKeys(Object? value) {
  final keys = <CaptureAction, String>{};
  final claimed = <String>{};
  for (final action in CaptureAction.values) {
    final raw = value is Map ? value[action.wireName] : null;
    var binding = raw is String && isAllowedOverlayHotkey(raw)
        ? normalizeCaptureHotkey(raw)
        : null;
    binding ??= defaultCaptureKey(action);
    if (claimed.contains(binding)) binding = defaultCaptureKey(action);
    if (claimed.contains(binding)) {
      for (var n = 13; n <= 24; n++) {
        final spare = 'f$n';
        if (!claimed.contains(spare)) {
          binding = spare;
          break;
        }
      }
    }
    keys[action] = binding!;
    claimed.add(binding);
  }
  return keys;
}

/// The accelerator a fresh profile starts with.
///
/// `Ctrl+Shift+A`: chosen over the PrintScreen default because it does not
/// steal the system's own screenshot key, and over the `Ctrl+Alt` family
/// because QQ (`Ctrl+Alt+A`/`S`) and WeChat (`Alt+A`) already own those
/// globally — a hotkey that loses the registration race fails silently,
/// which is the worst way for a shortcut to not work.
const String defaultScreenshotHotkey = 'ctrl+shift+a';

/// Whether [accelerator] is a hotkey string this build can register.
///
/// The grammar is `modifier+modifier+key`, lower-case, modifiers drawn from
/// `ctrl`, `shift`, `alt`, `win` and the key being a single letter, digit or
/// function key — plus one chord-free exception: a bare `f1`–`f24`. A
/// function key is the only key safe to claim globally without a modifier,
/// because nothing else uses it for typing; a bare letter or `enter` would
/// fire on ordinary use. Kept deliberately small: the recorder only ever
/// produces this shape, and anything else is refused at the settings screen
/// rather than at registration time, where the failure would be invisible.
bool isScreenshotHotkey(String accelerator) {
  final normalized = normalizeCaptureHotkey(accelerator);
  if (normalized == null || normalized != accelerator) return false;
  final parts = accelerator.split('+');
  if (parts.any((part) => part.isEmpty)) return false;
  if (parts.toSet().length != parts.length) return false;
  if (parts.length == 1) return _isFunctionKey(parts.single);
  if (parts.length > 4) return false;
  var sawKey = false;
  var hasCtrlOrAlt = false;
  var hasShift = false;
  for (final part in parts) {
    // Win+组合键属于系统外壳（开始菜单、锁屏等），全局截图不得抢占。
    if (part == 'win') return false;
    if (part == 'ctrl' || part == 'alt') hasCtrlOrAlt = true;
    if (part == 'shift') hasShift = true;
    if (const {'ctrl', 'shift', 'alt'}.contains(part)) continue;
    if (sawKey) return false;
    sawKey = true;
    if (!_isHotkeyKey(part)) return false;
  }
  if (!sawKey) return false;
  if (normalized.split('+').contains('alt') &&
      normalized.split('+').last == 'f4') {
    return false;
  }
  // Bare Shift+letter/digit is ordinary capital typing; require Ctrl or Alt.
  final last = parts.last;
  final isTypingKey = last.length == 1;
  if (isTypingKey && hasShift && !hasCtrlOrAlt) return false;
  return sawKey;
}

bool _isHotkeyKey(String key) {
  if (key.length == 1) {
    final code = key.codeUnitAt(0);
    return (code >= 0x61 && code <= 0x7A) || (code >= 0x30 && code <= 0x39);
  }
  return _isFunctionKey(key);
}

/// `f1`–`f24`, the only keys allowed to stand alone as the summon hotkey.
bool _isFunctionKey(String key) {
  if (!key.startsWith('f') || key.length > 3) return false;
  final n = int.tryParse(key.substring(1));
  return n != null && n >= 1 && n <= 24 && key == 'f$n';
}
