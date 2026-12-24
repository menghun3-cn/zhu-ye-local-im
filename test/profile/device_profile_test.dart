import 'package:test/test.dart';

import 'package:local_transfer/core/clipboard/clipboard_capability.dart';
import 'package:local_transfer/core/host/close_behaviour.dart';
import 'package:local_transfer/core/identity/fingerprint.dart';
import 'package:local_transfer/core/identity/owner_group.dart';
import 'package:local_transfer/core/profile/bubble_skin.dart';
import 'package:local_transfer/core/profile/device_profile.dart';
import 'package:local_transfer/core/screenshot/capture_action.dart';
import 'package:local_transfer/core/update/update_check_interval.dart';

Fingerprint _fp(String seed) {
  // 64 hex characters derived from a readable seed, so test intent stays
  // visible: _fp('a') is a stable, distinct identity.
  final hex = seed.codeUnitAt(0).toRadixString(16).padLeft(2, '0') * 32;
  return Fingerprint(hex);
}

DateTime get _now => DateTime.utc(2026, 9, 30, 8);

void main() {
  group('DeviceProfile', () {
    test('a new profile is alone in its own group', () {
      final self = _fp('a');
      final profile = DeviceProfile(
        self: self,
        alias: 'Desk',
        platform: DevicePlatform.windows,
      );
      expect(profile.group.isAlone, isTrue);
      expect(profile.group.contains(self), isTrue);
    });

    test('a hostile alias is sanitised the same way a peer name would be', () {
      final profile = DeviceProfile(
        self: _fp('a'),
        alias: '  Desk\x1b[31m  ',
        platform: DevicePlatform.windows,
      );
      expect(profile.alias, 'Desk[31m');
    });

    test('an empty alias falls back, it does not crash', () {
      final profile = DeviceProfile(
        self: _fp('a'),
        alias: '   ',
        platform: DevicePlatform.windows,
      );
      expect(profile.alias, 'Unnamed device');
    });

    group('recent emojis', () {
      test('a new profile has no recents', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        expect(profile.recentEmojis, isEmpty);
      });

      test('remembering moves the face to the front and persists', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        profile.rememberEmoji('😀');
        profile.rememberEmoji('😂');
        profile.rememberEmoji('😀');
        expect(profile.recentEmojis, ['😀', '😂']);

        final decoded = DeviceProfile.fromJson(profile.toJson());
        expect(decoded.recentEmojis, ['😀', '😂']);
      });

      test('a face outside the table never enters the strip', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
          recentEmojis: ['😀', '👻', '😂'],
        );
        expect(profile.recentEmojis, ['😀', '😂']);
        profile.rememberEmoji('👻');
        expect(profile.recentEmojis, ['😀', '😂']);
      });

      test('a profile written before the key exists reads with no recents', () {
        final json = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        ).toJson();
        json.remove('recentEmojis');
        expect(DeviceProfile.fromJson(json).recentEmojis, isEmpty);
      });
    });

    group('favorites', () {
      test('marking and unmarking is reflected in isFavorite', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        final peer = _fp('b');
        expect(profile.isFavorite(peer), isFalse);
        profile.setFavorite(peer, value: true);
        expect(profile.isFavorite(peer), isTrue);
        profile.setFavorite(peer, value: false);
        expect(profile.isFavorite(peer), isFalse);
      });

      test('marking twice cannot create duplicates', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        profile.setFavorite(_fp('b'), value: true);
        profile.setFavorite(_fp('b'), value: true);
        expect(profile.favorites, hasLength(1));
      });

      test('self can never be a favorite', () {
        final self = _fp('a');
        final profile = DeviceProfile(
          self: self,
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        profile.setFavorite(self, value: true);
        expect(profile.isFavorite(self), isFalse);
      });

      test('group members are not silently favourites', () {
        final self = _fp('a');
        final member = _fp('b');
        final profile = DeviceProfile(
          self: self,
          alias: 'Desk',
          platform: DevicePlatform.windows,
          group: OwnerGroup(self: self, members: [member]),
        );
        expect(profile.group.contains(member), isTrue);
        expect(profile.isFavorite(member), isFalse);
      });
    });

    group('known devices', () {
      test('noteDevice records and refreshes a peer', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        final peer = _fp('b');
        profile.noteDevice(
          KnownDevice(
            fingerprint: peer,
            alias: 'Phone',
            platform: DevicePlatform.android,
          ),
        );
        expect(profile.known(peer)!.alias, 'Phone');
        profile.noteDevice(
          KnownDevice(
            fingerprint: peer,
            alias: 'Renamed',
            platform: DevicePlatform.android,
            lastSeen: _now,
          ),
        );
        expect(profile.known(peer)!.alias, 'Renamed');
        expect(profile.knownDevices, hasLength(1));
      });

      test('self is never recorded as a known device', () {
        final self = _fp('a');
        final profile = DeviceProfile(
          self: self,
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        profile.noteDevice(
          KnownDevice(
            fingerprint: self,
            alias: 'Me',
            platform: DevicePlatform.windows,
          ),
        );
        expect(profile.knownDevices, isEmpty);
      });

      test('forgetDevice removes every trace of a peer and keeps others', () {
        final self = _fp('a');
        final doomed = _fp('b');
        final kept = _fp('c');
        final profile = DeviceProfile(
          self: self,
          alias: 'Desk',
          platform: DevicePlatform.windows,
          group: OwnerGroup(self: self, members: [doomed, kept]),
          favorites: {doomed, kept},
          clipboardPeers: {doomed, kept},
          known: {
            doomed.hex: KnownDevice(
              fingerprint: doomed,
              alias: 'Doomed',
              platform: DevicePlatform.android,
            ),
            kept.hex: KnownDevice(
              fingerprint: kept,
              alias: 'Kept',
              platform: DevicePlatform.windows,
            ),
          },
        );

        profile.forgetDevice(doomed);

        expect(profile.known(doomed), isNull);
        expect(profile.isFavorite(doomed), isFalse);
        expect(profile.isClipboardPeer(doomed), isFalse);
        expect(profile.group.contains(doomed), isFalse);
        expect(profile.known(kept), isNotNull);
        expect(profile.isFavorite(kept), isTrue);
        expect(profile.isClipboardPeer(kept), isTrue);
        expect(profile.group.contains(kept), isTrue);
      });
    });

    group('remarks', () {
      DeviceProfile profileOf() => DeviceProfile(
        self: _fp('a'),
        alias: 'Desk',
        platform: DevicePlatform.windows,
      );

      test('a remark is set, read and cleared by Fingerprint', () {
        final profile = profileOf();
        final peer = _fp('b');
        expect(profile.remarkFor(peer), isNull);
        profile.setRemark(peer, 'upstairs laptop');
        expect(profile.remarkFor(peer), 'upstairs laptop');
        profile.setRemark(peer, '  ');
        expect(profile.remarkFor(peer), isNull);
        profile.setRemark(peer, null);
        expect(profile.remarkFor(peer), isNull);
      });

      test('a remark is sanitised like any other name on screen', () {
        final profile = profileOf();
        profile.setRemark(_fp('b'), '  NAS\x1b[31m  ');
        expect(profile.remarkFor(_fp('b')), 'NAS[31m');
      });

      test('self can never be remarked', () {
        final self = _fp('a');
        final profile = profileOf();
        profile.setRemark(self, 'me');
        expect(profile.remarkFor(self), isNull);
      });

      test('a remark survives a JSON round trip', () {
        final profile = profileOf();
        profile.setRemark(_fp('b'), 'upstairs laptop');
        final restored = DeviceProfile.fromJson(profile.toJson());
        expect(restored.remarkFor(_fp('b')), 'upstairs laptop');
      });

      test('a profile written before remarks existed reads with none', () {
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
        });
        expect(restored.remarkFor(_fp('b')), isNull);
      });

      test('a remark under a key that is not a Fingerprint is rejected', () {
        expect(
          () => DeviceProfile.fromJson({
            'self': _fp('a').hex,
            'alias': 'Desk',
            'platform': 'windows',
            'remarks': {'not-a-fingerprint': 'x'},
          }),
          throwsA(isA<FormatException>()),
        );
      });

      test('forgetDevice takes the remark with it', () {
        // A Remark describes the peer, not the history: deleting the Device
        // must not leave a name pointing at nothing.
        final profile = profileOf();
        final doomed = _fp('b');
        final kept = _fp('c');
        profile.setRemark(doomed, 'doomed');
        profile.setRemark(kept, 'kept');
        profile.forgetDevice(doomed);
        expect(profile.remarkFor(doomed), isNull);
        expect(profile.remarkFor(kept), 'kept');
      });
    });

    group('the clipboard-sharing whitelist', () {
      test('starts empty, so pairing a Device shares nothing', () {
        // Separate from the group on purpose: joining an Owner Group is about
        // holding a Session, and says nothing about reading this clipboard.
        final self = _fp('a');
        final member = _fp('b');
        final profile = DeviceProfile(
          self: self,
          alias: 'Desk',
          platform: DevicePlatform.windows,
          group: OwnerGroup(self: self, members: [member]),
        );
        expect(profile.group.contains(member), isTrue);
        expect(profile.clipboardPeers, isEmpty);
        expect(profile.isClipboardPeer(member), isFalse);
      });

      test('adding and removing a peer is reflected in isClipboardPeer', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        final peer = _fp('b');
        profile.setClipboardPeer(peer, value: true);
        expect(profile.isClipboardPeer(peer), isTrue);
        expect(profile.clipboardPeers, [peer]);
        profile.setClipboardPeer(peer, value: false);
        expect(profile.isClipboardPeer(peer), isFalse);
        expect(profile.clipboardPeers, isEmpty);
      });

      test('adding the same peer twice cannot create duplicates', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        profile.setClipboardPeer(_fp('b'), value: true);
        profile.setClipboardPeer(_fp('b'), value: true);
        expect(profile.clipboardPeers, hasLength(1));
      });

      test('self can never be on its own whitelist', () {
        final self = _fp('a');
        final profile = DeviceProfile(
          self: self,
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        profile.setClipboardPeer(self, value: true);
        expect(profile.isClipboardPeer(self), isFalse);
      });

      test('the list survives a JSON round trip', () {
        final self = _fp('a');
        final profile = DeviceProfile(
          self: self,
          alias: 'Desk',
          platform: DevicePlatform.windows,
          clipboardPeers: {_fp('b'), _fp('c')},
        );
        final restored = DeviceProfile.fromJson(profile.toJson());
        expect(restored.clipboardPeers, profile.clipboardPeers);
        expect(restored.clipboardPeers, hasLength(2));
      });

      test('a profile JSON missing the list decodes to an empty one', () {
        // Saved by a build that predates the whitelist: the safe reading is
        // "nothing is shared", never "everything is".
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
        });
        expect(restored.clipboardPeers, isEmpty);
      });

      test('a non-string entry in the list is rejected, not ignored', () {
        expect(
          () => DeviceProfile.fromJson({
            'self': _fp('a').hex,
            'alias': 'Desk',
            'platform': 'windows',
            'clipboardPeers': [42],
          }),
          throwsA(isA<FormatException>()),
        );
      });
    });

    group('the incoming folder', () {
      test('starts unset, so the platform default applies', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        expect(profile.incomingDirectory, isNull);
      });

      test('remembers the folder the user chose', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        profile.setIncomingDirectory('D:/shared/inbox');
        expect(profile.incomingDirectory, 'D:/shared/inbox');
      });

      test('trims, and an empty answer goes back to the default', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        profile.setIncomingDirectory('  D:/shared/inbox  ');
        expect(profile.incomingDirectory, 'D:/shared/inbox');
        // Whitespace is how the screen says "no choice". A null-and-empty
        // distinction would be one the settings screen cannot show.
        profile.setIncomingDirectory('   ');
        expect(profile.incomingDirectory, isNull);
        profile.setIncomingDirectory(null);
        expect(profile.incomingDirectory, isNull);
      });

      test('a chosen folder survives a JSON round trip', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
          incomingDirectory: 'D:/shared/inbox',
        );
        final restored = DeviceProfile.fromJson(profile.toJson());
        expect(restored.incomingDirectory, 'D:/shared/inbox');
      });

      test('an unset folder is written as absent, not as null', () {
        // "Unset" and "cleared" are the same fact, so they get the same
        // spelling: the key is left out, and any build reads it as the
        // platform default.
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        expect(profile.toJson().containsKey('incomingDirectory'), isFalse);
      });

      test('a profile JSON missing the key decodes to unset', () {
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
        });
        expect(restored.incomingDirectory, isNull);
      });
    });

    group('the close button', () {
      DeviceProfile profileOf(DevicePlatform platform) =>
          DeviceProfile(self: _fp('a'), alias: 'Desk', platform: platform);

      test('defaults to hiding the window, because being reachable is the '
          'point', () {
        // The default is not a placeholder: an app whose job is receiving
        // things cannot do it after the last window closes, so the answer that
        // needs no user action is the one that keeps it running.
        expect(
          profileOf(DevicePlatform.windows).closeBehaviour,
          CloseBehaviour.minimiseToTray,
        );
      });

      test(
        'a profile written before the key existed decodes to the default',
        () {
          final restored = DeviceProfile.fromJson({
            'self': _fp('a').hex,
            'alias': 'Desk',
            'platform': 'windows',
          });
          expect(restored.closeBehaviour, CloseBehaviour.minimiseToTray);
        },
      );

      test('a value this build does not know decodes to the default', () {
        // Tolerant rather than strict: what is being read is a preference, and
        // a preference is not worth refusing to open a Device's identity file
        // over. A newer version writing a third behaviour must not make an
        // older one unable to start.
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
          'closeBehaviour': 'somewhere-else',
        });
        expect(restored.closeBehaviour, CloseBehaviour.minimiseToTray);
      });

      test('a value of the wrong type decodes to the default too', () {
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
          'closeBehaviour': 3,
        });
        expect(restored.closeBehaviour, CloseBehaviour.minimiseToTray);
      });

      test('the choice is written as its own name and read back', () {
        final profile = profileOf(DevicePlatform.windows)
          ..closeBehaviour = CloseBehaviour.quit;
        expect(profile.toJson()['closeBehaviour'], 'quit');
        expect(
          DeviceProfile.fromJson(profile.toJson()).closeBehaviour,
          CloseBehaviour.quit,
        );
      });

      test('the wire names are distinct and stable', () {
        // These two strings are a file format: they are what a profile written
        // today is read back with tomorrow, so they may be added to but not
        // renamed. Spelled out here rather than compared to themselves.
        expect(CloseBehaviour.minimiseToTray.wireName, 'tray');
        expect(CloseBehaviour.quit.wireName, 'quit');
        expect(
          CloseBehaviour.fromWireName('tray'),
          CloseBehaviour.minimiseToTray,
        );
        expect(CloseBehaviour.fromWireName('quit'), CloseBehaviour.quit);
        expect(CloseBehaviour.fromWireName('later'), isNull);
      });
    });

    group('the start-with-Windows choice', () {
      DeviceProfile profileOf(DevicePlatform platform) =>
          DeviceProfile(self: _fp('a'), alias: 'Desk', platform: platform);

      test('a new profile has not decided yet', () {
        // Null is the whole point of the field: it is what lets the app's
        // default apply exactly once, to a Device that has never been asked.
        expect(profileOf(DevicePlatform.windows).autostartPreference, isNull);
      });

      test('a profile written before the key existed reads as undecided', () {
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
        });
        expect(restored.autostartPreference, isNull);
      });

      test('a value of the wrong type reads as undecided too', () {
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
          'autostartPreference': 'yes',
        });
        expect(restored.autostartPreference, isNull);
      });

      test('the choice is written only once it has been made', () {
        final profile = profileOf(DevicePlatform.windows);
        expect(
          profile.toJson().containsKey('autostartPreference'),
          isFalse,
          reason: 'undecided is the absence of the key, not a stored null',
        );
        profile.autostartPreference = false;
        expect(profile.toJson()['autostartPreference'], isFalse);
        expect(
          DeviceProfile.fromJson(profile.toJson()).autostartPreference,
          isFalse,
        );
      });
    });

    group('the startup firewall offer', () {
      DeviceProfile profileOf(DevicePlatform platform) =>
          DeviceProfile(self: _fp('a'), alias: 'Desk', platform: platform);

      test('a new profile has not settled the offer yet', () {
        expect(profileOf(DevicePlatform.windows).firewallCheckDone, isFalse);
      });

      test('a profile written before the key existed reads as unsettled', () {
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
        });
        expect(restored.firewallCheckDone, isFalse);
      });

      test('a value of the wrong type reads as unsettled too', () {
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
          'firewallCheckDone': 'yes',
        });
        expect(restored.firewallCheckDone, isFalse);
      });

      test('settling survives a JSON round trip', () {
        final profile = profileOf(DevicePlatform.windows)
          ..firewallCheckDone = true;
        expect(profile.toJson()['firewallCheckDone'], isTrue);
        expect(
          DeviceProfile.fromJson(profile.toJson()).firewallCheckDone,
          isTrue,
        );
      });
    });

    group('the update-check interval', () {
      DeviceProfile profileOf(DevicePlatform platform) =>
          DeviceProfile(self: _fp('a'), alias: 'Desk', platform: platform);

      test('defaults to hourly, the quiet cadence the app ships with', () {
        expect(
          profileOf(DevicePlatform.windows).updateCheckInterval,
          UpdateCheckInterval.hourly,
        );
      });

      test(
        'a profile written before the key existed decodes to the default',
        () {
          final restored = DeviceProfile.fromJson({
            'self': _fp('a').hex,
            'alias': 'Desk',
            'platform': 'windows',
          });
          expect(restored.updateCheckInterval, UpdateCheckInterval.hourly);
        },
      );

      test('a value this build does not know decodes to the default', () {
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
          'updateCheckInterval': 'weekly',
        });
        expect(restored.updateCheckInterval, UpdateCheckInterval.hourly);
      });

      test('a value of the wrong type decodes to the default too', () {
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
          'updateCheckInterval': 3,
        });
        expect(restored.updateCheckInterval, UpdateCheckInterval.hourly);
      });

      test('the choice is written as its own name and read back', () {
        final profile = profileOf(DevicePlatform.windows)
          ..updateCheckInterval = UpdateCheckInterval.daily;
        expect(profile.toJson()['updateCheckInterval'], 'daily');
        expect(
          DeviceProfile.fromJson(profile.toJson()).updateCheckInterval,
          UpdateCheckInterval.daily,
        );
      });

      test('the wire names are distinct and stable and duration follows', () {
        expect(UpdateCheckInterval.off.wireName, 'off');
        expect(UpdateCheckInterval.hourly.wireName, 'hourly');
        expect(UpdateCheckInterval.everySixHours.wireName, 'six-hours');
        expect(UpdateCheckInterval.daily.wireName, 'daily');
        expect(UpdateCheckInterval.everyThreeDays.wireName, 'three-days');
        expect(
          UpdateCheckInterval.fromWireName('six-hours'),
          UpdateCheckInterval.everySixHours,
        );
        expect(UpdateCheckInterval.fromWireName('weekly'), isNull);
        expect(UpdateCheckInterval.off.duration, isNull);
        expect(UpdateCheckInterval.hourly.duration, const Duration(hours: 1));
        expect(
          UpdateCheckInterval.everySixHours.duration,
          const Duration(hours: 6),
        );
        expect(UpdateCheckInterval.daily.duration, const Duration(hours: 24));
        expect(
          UpdateCheckInterval.everyThreeDays.duration,
          const Duration(hours: 72),
        );
      });
    });

    group('the bubble skins', () {
      DeviceProfile profileOf() => DeviceProfile(
        self: _fp('a'),
        alias: 'Desk',
        platform: DevicePlatform.windows,
      );

      final gradient = GradientBubbleSkin(
        colors: [0xFFA9DDBB, 0xFF4E9A6E],
        direction: BubbleGradientDirection.vertical,
        ink: BubbleSkinInk.dark,
      );
      final picture = ImageBubbleSkin(
        source: BubbleSkinImageSource.file,
        name: '/data/user/0/app/files/bubble_skins/skin-1-a.png',
        ink: BubbleSkinInk.light,
      );

      test('start unset on both sides, which is the theme', () {
        final profile = profileOf();
        expect(profile.outgoingBubbleSkin, isNull);
        expect(profile.incomingBubbleSkin, isNull);
      });

      test('the two sides are independent', () {
        final profile = profileOf()
          ..outgoingBubbleSkin = gradient
          ..incomingBubbleSkin = picture;
        expect(profile.outgoingBubbleSkin, gradient);
        expect(profile.incomingBubbleSkin, picture);
      });

      test('an unset skin is written as absent, not as null', () {
        expect(profileOf().toJson().containsKey('outgoingBubbleSkin'), isFalse);
        expect(profileOf().toJson().containsKey('incomingBubbleSkin'), isFalse);
      });

      test('both skins survive a JSON round trip', () {
        final profile = profileOf()
          ..outgoingBubbleSkin = gradient
          ..incomingBubbleSkin = picture;
        final restored = DeviceProfile.fromJson(profile.toJson());
        expect(restored.outgoingBubbleSkin, gradient);
        expect(restored.incomingBubbleSkin, picture);
      });

      test('a profile written before the keys existed reads as unset', () {
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
        });
        expect(restored.outgoingBubbleSkin, isNull);
        expect(restored.incomingBubbleSkin, isNull);
      });

      test('a skin this build cannot decode reads as unset, not as damage', () {
        // A newer build's fill type, or a hand-edited file: either way the
        // answer is "the theme's colours", never a profile that will not open.
        for (final bad in [
          'gradient',
          {'kind': 'plasma', 'ink': 'dark'},
          {
            'kind': 'gradient',
            'ink': 'dark',
            'colors': ['#000000'],
          },
        ]) {
          final restored = DeviceProfile.fromJson({
            'self': _fp('a').hex,
            'alias': 'Desk',
            'platform': 'windows',
            'outgoingBubbleSkin': bad,
          });
          expect(restored.outgoingBubbleSkin, isNull, reason: '$bad');
          expect(restored.incomingBubbleSkin, isNull);
        }
      });
    });

    test('canMirrorTo follows group membership, not favorites', () {
      final self = _fp('a');
      final member = _fp('b');
      final stranger = _fp('c');
      final profile = DeviceProfile(
        self: self,
        alias: 'Desk',
        platform: DevicePlatform.windows,
        group: OwnerGroup(self: self, members: [member]),
      );
      profile.setFavorite(stranger, value: true);
      expect(profile.canMirrorTo(member), isTrue);
      expect(profile.canMirrorTo(stranger), isFalse);
    });

    test('a JSON round trip preserves every field', () {
      final self = _fp('a');
      final member = _fp('b');
      final favourite = _fp('c');
      final profile = DeviceProfile(
        self: self,
        alias: 'Desk',
        platform: DevicePlatform.windows,
        group: OwnerGroup(self: self, members: [member]),
        favorites: {favourite},
        clipboardPeers: {_fp('e')},
        incomingDirectory: 'D:/shared/inbox',
        closeBehaviour: CloseBehaviour.quit,
        autostartPreference: false,
        firewallCheckDone: true,
        updateCheckInterval: UpdateCheckInterval.everyThreeDays,
        known: {
          _fp('d').hex: KnownDevice(
            fingerprint: _fp('d'),
            alias: 'Phone',
            platform: DevicePlatform.android,
            lastSeen: _now,
            lastAddress: '192.168.1.23',
          ),
        },
      );
      final restored = DeviceProfile.fromJson(profile.toJson());
      expect(restored.self, self);
      expect(restored.alias, 'Desk');
      expect(restored.platform, DevicePlatform.windows);
      expect(restored.group, profile.group);
      expect(restored.favorites, [favourite]);
      expect(restored.clipboardPeers, [_fp('e')]);
      expect(restored.incomingDirectory, 'D:/shared/inbox');
      expect(restored.closeBehaviour, CloseBehaviour.quit);
      expect(restored.autostartPreference, isFalse);
      expect(restored.firewallCheckDone, isTrue);
      expect(restored.updateCheckInterval, UpdateCheckInterval.everyThreeDays);
      final known = restored.known(_fp('d'));
      expect(known, isNotNull);
      expect(known!.alias, 'Phone');
      expect(known.platform, DevicePlatform.android);
      expect(known.lastSeen, _now);
      expect(known.lastAddress, '192.168.1.23');
    });

    test('a profile JSON missing a group decodes to a group of one', () {
      final restored = DeviceProfile.fromJson({
        'self': _fp('a').hex,
        'alias': 'Desk',
        'platform': 'windows',
      });
      expect(restored.group.isAlone, isTrue);
    });

    group('the screenshot feature', () {
      test(
        'a new profile has it on, because the hotkey is opt-in by press',
        () {
          final profile = DeviceProfile(
            self: _fp('a'),
            alias: 'Desk',
            platform: DevicePlatform.windows,
          );
          expect(profile.screenshotEnabled, isTrue);
        },
      );

      test('a profile JSON missing the flag stays off — an old install '
          'was never asked', () {
        final restored = DeviceProfile.fromJson({
          'self': _fp('a').hex,
          'alias': 'Desk',
          'platform': 'windows',
        });
        expect(restored.screenshotEnabled, isFalse);
      });
    });

    group('the capture-overlay keys', () {
      test('a new profile carries the defaults for every action', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        expect(profile.captureKey(CaptureAction.region), 'q');
        expect(profile.captureKey(CaptureAction.window), 'w');
        expect(profile.captureKey(CaptureAction.full), 'e');
        expect(profile.captureKey(CaptureAction.copy), 'enter');
        expect(profile.captureKey(CaptureAction.pin), 'ctrl+enter');
        expect(profile.captureKey(CaptureAction.cancel), 'escape');
      });

      test('custom bindings survive a JSON round trip', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        profile.setCaptureKey(CaptureAction.region, 'ctrl+shift+r');
        profile.setCaptureKey(CaptureAction.cancel, 'f12');
        final restored = DeviceProfile.fromJson(profile.toJson());
        expect(restored.captureKey(CaptureAction.region), 'ctrl+shift+r');
        expect(restored.captureKey(CaptureAction.cancel), 'f12');
        expect(restored.captureKey(CaptureAction.copy), 'enter');
      });

      test('a profile JSON missing the map reads as all defaults', () {
        final json = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        ).toJson();
        json.remove('captureKeys');
        final restored = DeviceProfile.fromJson(json);
        expect(restored.captureKey(CaptureAction.region), 'q');
        expect(restored.captureKey(CaptureAction.pin), 'ctrl+enter');
      });

      test('a malformed or colliding stored binding falls back per action', () {
        final json = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        ).toJson();
        json['captureKeys'] = {
          'region': 'not a key',
          'window': 'q', // collides with region's default
          'copy': 42, // wrong type
          'bogus': 'x', // an action this build does not know
        };
        final restored = DeviceProfile.fromJson(json);
        expect(restored.captureKey(CaptureAction.region), 'q');
        expect(restored.captureKey(CaptureAction.window), 'w');
        expect(restored.captureKey(CaptureAction.copy), 'enter');
        expect(restored.captureKey(CaptureAction.cancel), 'escape');
      });

      test('setCaptureKey refuses a binding another action holds', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        expect(
          () => profile.setCaptureKey(CaptureAction.window, 'q'),
          throwsArgumentError,
        );
        // Moving the incumbent first makes the same claim legal.
        profile.setCaptureKey(CaptureAction.region, 'f9');
        profile.setCaptureKey(CaptureAction.window, 'q');
        expect(profile.captureKey(CaptureAction.window), 'q');
      });

      test('setCaptureKey normalizes modifier order before storing', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        profile.setCaptureKey(CaptureAction.full, 'shift+ctrl+f7');
        expect(profile.captureKey(CaptureAction.full), 'ctrl+shift+f7');
      });

      test('标注与撤销保留键不能被改绑，手改 profile JSON 也会回退默认键', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        for (final reserved in ['a', 'r', 'o', 'b', 't', 'ctrl+z']) {
          expect(
            () => profile.setCaptureKey(CaptureAction.region, reserved),
            throwsArgumentError,
            reason: reserved,
          );
          expect(isReservedCaptureOverlayKey(reserved), isTrue);
        }
        expect(
          () => profile.setCaptureKey(CaptureAction.region, 'Z+Ctrl'),
          throwsArgumentError,
        );
        final json = profile.toJson();
        json['captureKeys'] = {
          'region': 'a',
          'window': 'ctrl+z',
          'full': 'o',
          'copy': 'enter',
          'pin': 'ctrl+enter',
          'cancel': 'escape',
        };
        final restored = DeviceProfile.fromJson(json);
        expect(restored.captureKey(CaptureAction.region), 'q');
        expect(restored.captureKey(CaptureAction.window), 'w');
        expect(restored.captureKey(CaptureAction.full), 'e');
      });

      test('系统抢占组合键不能改绑给遮罩动作，手改 JSON 也回退默认键', () {
        final profile = DeviceProfile(
          self: _fp('a'),
          alias: 'Desk',
          platform: DevicePlatform.windows,
        );
        for (final unsafe in [
          'win+q',
          'ctrl+win+a',
          'alt+f4',
          'alt+tab',
          'alt+space',
          'alt+escape',
        ]) {
          expect(
            () => profile.setCaptureKey(CaptureAction.region, unsafe),
            throwsArgumentError,
            reason: unsafe,
          );
          expect(isAllowedOverlayHotkey(unsafe), isFalse, reason: unsafe);
        }
        // Alt+Enter / Alt+A 等普通 Alt 组合允许在遮罩内使用。
        expect(isAllowedOverlayHotkey('alt+enter'), isTrue);
        expect(isAllowedOverlayHotkey('alt+a'), isTrue);
        expect(isAllowedOverlayHotkey('ctrl+enter'), isTrue);

        final json = profile.toJson();
        json['captureKeys'] = {
          'region': 'win+q',
          'window': 'alt+f4',
          'full': 'alt+tab',
          'copy': 'alt+space',
          'pin': 'alt+escape',
          'cancel': 'escape',
        };
        final restored = DeviceProfile.fromJson(json);
        expect(restored.captureKey(CaptureAction.region), 'q');
        expect(restored.captureKey(CaptureAction.window), 'w');
        expect(restored.captureKey(CaptureAction.full), 'e');
        expect(restored.captureKey(CaptureAction.copy), 'enter');
        expect(restored.captureKey(CaptureAction.pin), 'ctrl+enter');
      });
    });
  });

  group('the capture-hotkey grammar', () {
    test('bare keys and named keys are legal inside the overlay', () {
      expect(isCaptureHotkey('q'), isTrue);
      expect(isCaptureHotkey('enter'), isTrue);
      expect(isCaptureHotkey('escape'), isTrue);
      expect(isCaptureHotkey('ctrl+enter'), isTrue);
      expect(isCaptureHotkey('shift+alt+f12'), isTrue);
    });

    test('the summon hotkey demands a modifier, or a bare function key', () {
      expect(isScreenshotHotkey('q'), isFalse);
      expect(isScreenshotHotkey('a'), isFalse);
      expect(isScreenshotHotkey('enter'), isFalse);
      expect(isScreenshotHotkey('ctrl+shift+a'), isTrue);
      expect(isScreenshotHotkey('ctrl+f1'), isTrue);
      // A bare F-key is the one chord-free binding allowed: nothing else
      // uses it for typing, unlike a letter or `enter`.
      expect(isScreenshotHotkey('f1'), isTrue);
      expect(isScreenshotHotkey('f24'), isTrue);
      expect(isScreenshotHotkey('f25'), isFalse);
      expect(isScreenshotHotkey('f0'), isFalse);
      expect(isScreenshotHotkey('ctrl+f99'), isFalse);
    });

    test('全局热键拒绝 Win 组合、Alt+F4、裸 Shift+打字键和重复修饰符', () {
      for (final unsafe in [
        'shift+a',
        'shift+1',
        'win+d',
        'win+alt+ctrl+shift+f5',
        'alt+f4',
        'ctrl+alt+f4',
        'ctrl+alt+f4',
        'shift+alt+f4',
        'ctrl+ctrl+a',
        'alt+alt+b',
        'shift+shift+f5',
      ]) {
        expect(isScreenshotHotkey(unsafe), isFalse, reason: unsafe);
      }
      for (final safe in [
        'ctrl+shift+a',
        'alt+f8',
        'shift+f1',
        'ctrl+shift+f12',
        'f5',
      ]) {
        expect(isScreenshotHotkey(safe), isTrue, reason: safe);
      }
      final profile = DeviceProfile(
        self: _fp('a'),
        alias: 'Desk',
        platform: DevicePlatform.windows,
      )..screenshotHotkey = 'win+d';
      final json = profile.toJson()..['screenshotHotkey'] = 'alt+f4';
      expect(
        DeviceProfile.fromJson(json).screenshotHotkey,
        defaultScreenshotHotkey,
      );
    });

    test('modifier-only, key-only-modifier-order and junk are refused', () {
      expect(isCaptureHotkey('ctrl+shift'), isFalse);
      expect(isCaptureHotkey('q+ctrl'), isFalse);
      expect(isCaptureHotkey('ctrl++q'), isFalse);
      expect(isCaptureHotkey(''), isFalse);
      expect(isCaptureHotkey('hyper+q'), isFalse);
    });

    test('normalizeCaptureHotkey sorts modifiers into canonical order', () {
      expect(
        normalizeCaptureHotkey('win+alt+ctrl+shift+f5'),
        'ctrl+shift+alt+win+f5',
      );
      expect(normalizeCaptureHotkey('q'), 'q');
      expect(normalizeCaptureHotkey('junk'), isNull);
    });

    test('isScreenshotHotkey 只接受规范顺序的小写组合', () {
      for (final nonCanonical in [
        'alt+shift+q',
        'alt+ctrl+q',
        'shift+ctrl+q',
        'f1+shift',
        'a+alt',
        'ctrl+alt+shift+a+b',
        'f01',
        'F1',
        'Ctrl+shift+a',
        'CTRL+SHIFT+A',
        'alt+f4+shift',
      ]) {
        expect(isScreenshotHotkey(nonCanonical), isFalse, reason: nonCanonical);
      }
      expect(isScreenshotHotkey('shift+alt+q'), isTrue);
      expect(isScreenshotHotkey('ctrl+shift+alt+f5'), isTrue);
    });

    test('normalizeCaptureHotkey 规范修饰键顺序并拒绝非单主键或畸形输入', () {
      expect(normalizeCaptureHotkey('alt+shift+q'), 'shift+alt+q');
      expect(normalizeCaptureHotkey('alt+shift+ctrl+q'), 'ctrl+shift+alt+q');
      expect(
        normalizeCaptureHotkey('win+shift+alt+ctrl+q'),
        'ctrl+shift+alt+win+q',
      );
      for (final invalid in [
        'f01',
        'f1+shift',
        'a+alt',
        'ctrl+ctrl+a',
        'alt+f4+shift',
        'ctrl+a+b',
      ]) {
        expect(normalizeCaptureHotkey(invalid), isNull, reason: invalid);
      }
    });

    test('手改 JSON screenshotHotkey 为非规范形式时回退默认全局快捷键', () {
      final base = DeviceProfile(
        self: _fp('a'),
        alias: 'Desk',
        platform: DevicePlatform.windows,
      ).toJson();
      for (final bad in [
        'f01',
        'f1+shift',
        'a+alt',
        'alt+shift+q',
        'ctrl+ctrl+a',
        'win+d',
        'alt+f4',
        'shift+a',
      ]) {
        final restored = DeviceProfile.fromJson({
          ...base,
          'screenshotHotkey': bad,
        });
        expect(restored.screenshotHotkey, defaultScreenshotHotkey, reason: bad);
      }
      final canonical = DeviceProfile.fromJson({
        ...base,
        'screenshotHotkey': 'shift+alt+q',
      });
      expect(canonical.screenshotHotkey, 'shift+alt+q');
    });

    test('isAllowedOverlayHotkey 拒绝带额外修饰键的系统组合与 Ctrl+Esc', () {
      for (final unsafe in [
        'alt+f4',
        'shift+alt+tab',
        'ctrl+alt+tab',
        'ctrl+alt+space',
        'alt+escape',
        'ctrl+alt+escape',
        'ctrl+escape',
        'shift+ctrl+escape',
      ]) {
        expect(isAllowedOverlayHotkey(unsafe), isFalse, reason: unsafe);
      }
      // 无修饰 Esc 是遮罩默认取消键，普通 Alt 组合也允许。
      expect(isAllowedOverlayHotkey('escape'), isTrue);
      expect(isAllowedOverlayHotkey('alt+enter'), isTrue);
      expect(isAllowedOverlayHotkey('alt+a'), isTrue);
    });

    test('内联换行组合 Shift+Enter 禁绑给遮罩动作，手改 JSON 也回退默认键', () {
      final profile = DeviceProfile(
        self: _fp('a'),
        alias: 'Desk',
        platform: DevicePlatform.windows,
      );
      for (final action in CaptureAction.values) {
        expect(isAllowedOverlayHotkey('shift+enter'), isFalse);
        expect(isAllowedOverlayHotkey('Shift+Enter'), isFalse);
        expect(
          () => profile.setCaptureKey(action, 'shift+enter'),
          throwsArgumentError,
        );
      }
      final json = profile.toJson();
      json['captureKeys'] = {
        'region': 'shift+enter',
        'window': 'shift+enter',
        'full': 'shift+enter',
        'copy': 'shift+enter',
        'pin': 'shift+enter',
        'cancel': 'shift+enter',
      };
      final restored = DeviceProfile.fromJson(json);
      for (final action in CaptureAction.values) {
        expect(
          restored.captureKey(action),
          defaultCaptureKey(action),
          reason: action.wireName,
        );
      }
    });
  });

  group('KnownDevice', () {
    test('copyWith replaces only the named fields', () {
      final original = KnownDevice(
        fingerprint: _fp('b'),
        alias: 'Phone',
        platform: DevicePlatform.android,
      );
      final updated = original.copyWith(lastSeen: _now);
      expect(updated.alias, 'Phone');
      expect(updated.platform, DevicePlatform.android);
      expect(updated.lastSeen, _now);
      expect(updated.lastAddress, isNull);
    });

    test('a JSON round trip preserves every field', () {
      final original = KnownDevice(
        fingerprint: _fp('b'),
        alias: 'Phone',
        platform: DevicePlatform.android,
        lastSeen: _now,
        lastAddress: '192.168.1.23',
      );
      final restored = KnownDevice.fromJson(original.toJson());
      expect(restored.fingerprint, original.fingerprint);
      expect(restored.alias, original.alias);
      expect(restored.platform, original.platform);
      expect(restored.lastSeen, original.lastSeen);
      expect(restored.lastAddress, original.lastAddress);
    });

    test('equality is by fingerprint, so upserts compare cleanly', () {
      final a = KnownDevice(
        fingerprint: _fp('b'),
        alias: 'Phone',
        platform: DevicePlatform.android,
      );
      final b = KnownDevice(
        fingerprint: _fp('b'),
        alias: 'Phone (renamed)',
        platform: DevicePlatform.android,
      );
      expect(a, b);
    });
  });
}
