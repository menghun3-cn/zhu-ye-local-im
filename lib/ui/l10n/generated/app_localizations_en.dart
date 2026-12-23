// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'Zhuye Local Transfer';

  @override
  String get startupFailureTitle => 'Zhuye Local Transfer could not start';

  @override
  String get tabConversation => 'Conversations';

  @override
  String get tabTransfers => 'Transfers';

  @override
  String get tabAi => 'AI';

  @override
  String get tabMy => 'My';

  @override
  String get tabDevices => 'Devices';

  @override
  String get tabClipboard => 'Clipboard';

  @override
  String get tabSettings => 'Settings';

  @override
  String get tabAbout => 'About';

  @override
  String failureUnreachable(String detail) {
    return 'Could not reach the Device: $detail';
  }

  @override
  String failurePairing(String detail) {
    return 'Automatic connection failed: $detail';
  }

  @override
  String failureCannotReach(String detail) {
    return 'Could not reach the other Device: $detail. Check that it is running, that both machines are on the same network, and that its firewall allows incoming TCP 47656.';
  }

  @override
  String refusalSessionAlreadyOpen(String peer) {
    return 'A Session with $peer is already open.';
  }

  @override
  String refusalPeerAddressUnknown(String peer) {
    return 'Nothing is known about where $peer is. Wait until this Device has discovered it, then try again.';
  }

  @override
  String get refusalNoAddressGiven => 'No address was given.';

  @override
  String refusalPortNotAPort(String value) {
    return '$value is not a port.';
  }

  @override
  String get refusalOfferAlreadyAnswered =>
      'This offer has already been answered.';

  @override
  String get refusalNoPeerConnected => 'No Device is connected.';

  @override
  String refusalNoSessionOpen(String peer) {
    return 'No Session is open with $peer.';
  }

  @override
  String get refusalSeveralPeersConnected =>
      'More than one Device is connected; name the one to send to.';

  @override
  String get refusalNotPaired =>
      'This Device has not joined a group yet, so it accepts no Sessions.';

  @override
  String refusalNoFreeFileName(String name) {
    return 'No free name is left for \"$name\" in that folder.';
  }

  @override
  String get refusalInvalidAddress => 'Enter an IP address.';

  @override
  String refusalDeviceNotReachable(String address) {
    return 'No Device answered at $address.';
  }

  @override
  String get refusalEmptyFolder => 'That folder has no files to send.';

  @override
  String refusalTooManyFiles(String count) {
    return 'That folder holds $count files, more than one transfer can carry.';
  }

  @override
  String get refusalFilesTooLarge =>
      'That folder is too large for one transfer.';

  @override
  String refusalFileTooLarge(String name) {
    return '\"$name\" is over the size limit for a single file.';
  }

  @override
  String refusalLocalFileMissing(String name) {
    return '\"$name\" is no longer on this machine.';
  }

  @override
  String get kindText => 'Text';

  @override
  String get kindFiles => 'Files';

  @override
  String get kindImages => 'Images';

  @override
  String get kindClipboard => 'Clipboard';

  @override
  String get kindEmoji => 'Emoji';

  @override
  String get stateAwaitingDecision => 'Waiting for an answer';

  @override
  String get stateTransferring => 'Transferring';

  @override
  String get stateVerifying => 'Checking';

  @override
  String get stateCompleted => 'Done';

  @override
  String get stateRejected => 'Refused';

  @override
  String get stateCancelled => 'Cancelled';

  @override
  String get stateWithdrawn => 'Withdrawn';

  @override
  String get stateFailed => 'Failed';

  @override
  String transferElapsed(String duration) {
    return 'Elapsed $duration';
  }

  @override
  String transferTook(String duration) {
    return 'Took $duration';
  }

  @override
  String durationSeconds(int seconds) {
    return '${seconds}s';
  }

  @override
  String durationMinutes(int minutes, int seconds) {
    return '${minutes}m ${seconds}s';
  }

  @override
  String durationHours(int hours, int minutes) {
    return '${hours}h ${minutes}m';
  }

  @override
  String get clipboardModeOff => 'Off';

  @override
  String get clipboardModeStage => 'Ask me';

  @override
  String get clipboardModeMirror => 'Mirror';

  @override
  String get clipboardModeOffMeans =>
      'Nothing is captured, and nothing arrives.';

  @override
  String get clipboardModeStageMeans =>
      'A copy here travels to the group. Incoming copies wait for you.';

  @override
  String get clipboardModeMirrorMeans =>
      'A copy here travels to the group, and incoming copies replace this clipboard on their own.';

  @override
  String get yes => 'yes';

  @override
  String get no => 'no';

  @override
  String get neverSeen => 'Never seen';

  @override
  String peerNotAccepting(String address) {
    return '$address, not accepting Sessions';
  }

  @override
  String get timeNever => 'never';

  @override
  String get timeJustNow => 'just now';

  @override
  String get timeAMinuteAgo => 'a minute ago';

  @override
  String timeMinutesAgo(int count) {
    return '$count minutes ago';
  }

  @override
  String get timeAnHourAgo => 'an hour ago';

  @override
  String timeHoursAgo(int count) {
    return '$count hours ago';
  }

  @override
  String get timeYesterday => 'yesterday';

  @override
  String timeDaysAgo(int count) {
    return '$count days ago';
  }

  @override
  String get byAddress => 'By address';

  @override
  String get devicesEmptyHint =>
      'Nothing has been discovered yet. Devices running this app on the same network appear here; one Discovery cannot reach can still be dialled by address.';

  @override
  String get localIpAddress => 'This device\'s IP';

  @override
  String get localIpUnavailable => 'This device\'s address is unavailable';

  @override
  String get rename => 'Rename';

  @override
  String get factPlatform => 'Platform';

  @override
  String get factOwnerGroup => 'Owner Group';

  @override
  String get factSessions => 'Sessions';

  @override
  String get factListening => 'Listening';

  @override
  String clipboardCanOriginate(String value) {
    return 'can originate: $value';
  }

  @override
  String clipboardCanApply(String value) {
    return 'can apply: $value';
  }

  @override
  String groupDevices(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count Devices',
      one: '1 Device',
    );
    return '$_temp0';
  }

  @override
  String sessionsOpen(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count open',
      one: '1 open',
    );
    return '$_temp0';
  }

  @override
  String get sessionsAutoConnectPending =>
      'establishing a connection automatically';

  @override
  String get connectionNotReady => 'connection channel not ready';

  @override
  String onPort(int port) {
    return 'on port $port';
  }

  @override
  String get automaticConnectionsTitle => 'Automatic connections';

  @override
  String get automaticConnectionsBody =>
      'Devices running this app on the same local network connect automatically when they are discovered. Send text, images, files and emoji directly; no pairing or request to accept.';

  @override
  String get automaticConnectionsReady =>
      'Ready: discovered Devices connect automatically';

  @override
  String get automaticConnectionsUnavailable =>
      'This Device cannot accept automatic connections right now, but it can still connect outwards.';

  @override
  String get factAutomaticConnections => 'Automatic connections';

  @override
  String get peerNameNotAnnounced => 'name not announced yet';

  @override
  String get sessionOpen => 'Session open';

  @override
  String lastSeen(String when) {
    return 'last seen $when';
  }

  @override
  String get notInOwnerGroup => 'not in this Owner Group';

  @override
  String get trusted => 'trusted';

  @override
  String get presenceOnline => 'Online';

  @override
  String get presenceConnecting => 'Connecting';

  @override
  String get presenceOffline => 'Offline';

  @override
  String presenceOfflineWithLastSeen(String when) {
    return 'Offline · $when';
  }

  @override
  String get menuSendFile => 'Send a file';

  @override
  String get menuSendFolder => 'Send a folder';

  @override
  String get menuSendEmoji => 'Send an emoji';

  @override
  String get emojiRecent => 'Recent';

  @override
  String get dropToAttach => 'Let go to attach';

  @override
  String get trustDevice => 'Trust this Device';

  @override
  String get stopTrustingDevice => 'Stop trusting this Device';

  @override
  String get openSession => 'Open a Session';

  @override
  String get nothingToDialYet =>
      'Nothing to dial yet: this Device has not been seen';

  @override
  String get nothingKnownAboutPeer =>
      'Nothing known about where this Device is';

  @override
  String get connect => 'Connect';

  @override
  String get connectingAutomatically => 'Connecting automatically';

  @override
  String get autoReconnectPending => 'will reconnect automatically';

  @override
  String get autoConnectingSoon =>
      'waiting for the other Device to become reachable';

  @override
  String get transfersEmptyHint =>
      'No files have been transferred yet. Text messages live in their conversations, not here.';

  @override
  String transferTo(String peer) {
    return 'To $peer';
  }

  @override
  String transferFrom(String peer) {
    return 'From $peer';
  }

  @override
  String andMore(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'and $count more',
      one: 'and 1 more',
    );
    return '$_temp0';
  }

  @override
  String bytesOf(String transferred, String total) {
    return '$transferred of $total';
  }

  @override
  String get accept => 'Accept';

  @override
  String get refuse => 'Refuse';

  @override
  String get cancelSend => 'Cancel sending';

  @override
  String get messageUnsent => 'Not sent';

  @override
  String get messageUnsentHint =>
      'Not sent — goes out on its own when they\'re back; tap to resend now';

  @override
  String get resendMessageTitle => 'Resend this message?';

  @override
  String get resendMessageBody =>
      'It was not delivered. It will send itself when they\'re back — resend it now?';

  @override
  String get resend => 'Resend';

  @override
  String get whereShouldFilesLand => 'Where should these files land?';

  @override
  String get whereShouldThisArrive => 'Where should this arrive?';

  @override
  String get openContainingFolder => 'Open containing folder';

  @override
  String get cannotOpenFolder => 'Could not open that folder.';

  @override
  String get openFile => 'Open';

  @override
  String get cannotOpenFile => 'Could not open that file.';

  @override
  String get copyFile => 'Copy file';

  @override
  String get cannotCopyFile => 'Could not copy that file.';

  @override
  String get copyImage => 'Copy image';

  @override
  String get cannotCopyImage => 'Could not copy that image.';

  @override
  String get copyText => 'Copy text';

  @override
  String get cannotCopyText => 'Could not copy that text.';

  @override
  String get copySelection => 'Copy';

  @override
  String get deleteMessage => 'Delete';

  @override
  String get withdrawMessage => 'Withdraw';

  @override
  String get shareFile => 'Share';

  @override
  String get cannotShareFile => 'Could not share that file.';

  @override
  String get shareByLink => 'Share by link';

  @override
  String get shareByLinkTitle => 'Share by link';

  @override
  String get shareByLinkDesc =>
      'Anyone with this link can download the file. The link expires in 30 minutes.';

  @override
  String get shareByLinkExpiry => 'Link expires in 30 minutes';

  @override
  String get shareByLinkCopied => 'Link copied to clipboard';

  @override
  String get shareByLinkCopy => 'Copy';

  @override
  String get shareByLinkFailed => 'Failed to create link';

  @override
  String get shareByLinkCopyQr => 'Copy QR code';

  @override
  String get shareByLinkCopiedQr => 'QR code copied to clipboard';

  @override
  String get shareByLinkCopyQrFailed => 'Could not copy the QR code.';

  @override
  String get shareByLinkNoFiles => 'No files to share.';

  @override
  String get shareByLinkDropHint => 'Release to create a share link';

  @override
  String get shareByLinkQrEnlarge => 'Tap to enlarge the QR code';

  @override
  String shareByLinkFileCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count files',
      one: '1 file',
    );
    return '$_temp0';
  }

  @override
  String get forward => 'Forward';

  @override
  String get multiSelect => 'Select';

  @override
  String get forwardTo => 'Forward to';

  @override
  String get noDevicesToForward => 'No Devices to forward to yet.';

  @override
  String get searchForwardTargets => 'Search Devices';

  @override
  String get forwardTargetNoMatch => 'No Device matches that search.';

  @override
  String selectedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count selected',
      one: '1 selected',
    );
    return '$_temp0';
  }

  @override
  String forwardFailedCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count messages could not be forwarded.',
      one: '1 message could not be forwarded.',
    );
    return '$_temp0';
  }

  @override
  String get clipboardSyncHeader => 'Clipboard sync';

  @override
  String get clipboardWaitingHeader => 'Waiting for you';

  @override
  String get clipboardAppliedHeader => 'Put on this clipboard';

  @override
  String get clipboardNothingStaged => 'Nothing is waiting to be applied.';

  @override
  String get clipboardNothingApplied =>
      'Nothing has reached this clipboard yet.';

  @override
  String get clipboardNeedsGroup =>
      'Clipboard sync happens inside an Owner Group, and this Device is not in one yet.';

  @override
  String get clipboardPeersHeader => 'Devices that may share the clipboard';

  @override
  String get clipboardPeersHint =>
      'Only the devices ticked below receive what this Device copies, and only their entries are applied here.';

  @override
  String get clipboardPeersEmpty =>
      'No connected Devices yet; when one appears automatically, come back and tick it for clipboard sharing.';

  @override
  String get clipboardNoteBoth =>
      'Copies made here travel to the group, and copies from the group replace this clipboard.';

  @override
  String get clipboardNoteApplyOnly =>
      'This platform only lets an app read its clipboard while its window is on screen, so copies made here travel only while this window is focused. Copies from the group are applied at any time.';

  @override
  String get clipboardNoteOriginateOnly =>
      'Copies made here travel to the group. This platform cannot apply a copy that arrives.';

  @override
  String get clipboardNoteNone =>
      'This platform lets this app do nothing with its clipboard, in either direction.';

  @override
  String entryFrom(String origin, String when) {
    return 'from $origin · $when';
  }

  @override
  String get apply => 'Apply';

  @override
  String get settingsThisDevice => 'This Device';

  @override
  String get settingsWhereThingsGo => 'Where things go';

  @override
  String get settingsNotices => 'Notices';

  @override
  String get settingsWindowAndStartup => 'Window and startup';

  @override
  String get settingsStartWithWindows => 'Start with Windows';

  @override
  String get settingsStartWithWindowsOn => 'Starts by itself when you sign in.';

  @override
  String get settingsStartWithWindowsOff => 'You start it yourself.';

  @override
  String get settingsCloseButton => 'When the close button is clicked';

  @override
  String get settingsCloseToTray => 'Minimise to the notification area';

  @override
  String get settingsCloseQuit => 'Quit';

  @override
  String get settingsCloseToTrayHint =>
      'The window is hidden and the app keeps running in the background, so it can still receive things.';

  @override
  String get settingsCloseQuitHint => 'Closing the window ends the app.';

  @override
  String get settingsUpdate => 'Update checks';

  @override
  String get settingsPeriodicUpdateTitle =>
      'Check for updates in the background';

  @override
  String get settingsPeriodicUpdateOn =>
      'The app checks for a newer build on its own.';

  @override
  String get settingsPeriodicUpdateOff =>
      'The app only checks when you ask it to.';

  @override
  String get settingsUpdateFrequency => 'How often';

  @override
  String get settingsUpdateHint =>
      'A check asks GitHub for the published version and sends nothing about this Device. Turning it off leaves the startup check alone.';

  @override
  String get updateIntervalHourly => 'Every hour';

  @override
  String get updateIntervalSixHours => 'Every 6 hours';

  @override
  String get updateIntervalDaily => 'Daily';

  @override
  String get updateIntervalThreeDays => 'Every 3 days';

  @override
  String get factAlias => 'Alias';

  @override
  String get factFingerprint => 'Fingerprint';

  @override
  String get renameThisDevice => 'Rename this Device';

  @override
  String get factIdentity => 'Identity';

  @override
  String get notStoredOnThisDevice => 'not stored on this Device';

  @override
  String get noIdentityHint =>
      'This Device has nowhere to keep its identity, so it runs in memory: it works, and after a restart it must discover other Devices and connect automatically again.';

  @override
  String get factReceivedFiles => 'Received files';

  @override
  String get noDefaultFolder => 'no default folder';

  @override
  String get nothingWentWrong => 'Nothing has gone wrong.';

  @override
  String get aboutDescription =>
      'Zhuye Local Transfer moves text, files and clipboard entries between your own Devices over the local network. There is no server, no account and no cloud: every transfer stays inside this network. The only thing that reaches outside is a question to GitHub about the published version — once at startup, then on the frequency you choose in Settings — and it sends no content of any kind.';

  @override
  String aboutVersion(String version) {
    return 'Version $version';
  }

  @override
  String get aboutCheckForUpdates => 'Check for updates';

  @override
  String get aboutChecking => 'Checking…';

  @override
  String get aboutUpToDate => 'This is the latest version.';

  @override
  String aboutUpdateAvailable(String version) {
    return 'Version $version is available.';
  }

  @override
  String get aboutUpdateNotes => 'Release notes';

  @override
  String get aboutOpenDownload => 'Open the download page';

  @override
  String get aboutWebsite => 'Website';

  @override
  String get aboutOpenWebsite => 'Open the website';

  @override
  String get aboutNoRelease =>
      'No version has been published yet, so there is nothing to compare this build against.';

  @override
  String get aboutUnreachable =>
      'The update server could not be reached. Check the network, or download the new version by hand.';

  @override
  String get aboutHowToUpgrade =>
      'To upgrade: close the app, download the new zip, and unpack it over this folder. Nothing else is kept outside this folder except %APPDATA%\\LocalTransfer, which holds this Device\'s identity and must not be touched.';

  @override
  String get aboutUpdate => 'Update';

  @override
  String get aboutUpdateDownloading => 'Downloading';

  @override
  String get aboutUpdateVerifying => 'Checking what arrived…';

  @override
  String get aboutUpdateStaging => 'Unpacking…';

  @override
  String get aboutUpdateInstalling => 'Opening the system installer…';

  @override
  String get aboutUpdateFailedTitle => 'The update was not completed';

  @override
  String get aboutUpdateInstallHint =>
      'Press Update: the package is fetched into the update folder beside this program, checked against the checksum the release published, and then the program closes, updates itself and reopens — the press was already the answer. When that cannot be done, the button beside it opens the page to download by hand.';

  @override
  String get aboutUpdateInstallHintAndroid =>
      'Press Update: the APK is fetched into this app\'s private folder, checked against the checksum the release published, and then handed to the system installer. On the first install, Android may ask you to allow this app to install unknown apps.';

  @override
  String get aboutUpdateReady =>
      'The update package is ready. Press Update again to install it — no new download.';

  @override
  String get aboutUpdateReadyAndroid =>
      'The APK is ready. Press Update again to open the system installer — no new download.';

  @override
  String get aboutHowToUpgradeAndroid =>
      'To upgrade: press Update to fetch and check the APK, then hand it to Android\'s installer. The download page is still there if you prefer to install it by hand.';

  @override
  String get updateFailureUnsupported =>
      'This platform cannot replace itself. Download the new version by hand.';

  @override
  String get updateFailureNoAsset =>
      'The release does not carry the file this copy needs. Download it by hand.';

  @override
  String get updateFailureNoDigest =>
      'The release publishes no checksum for its file, so nothing can be checked before it is installed. Download it by hand.';

  @override
  String get updateFailureNotWritable =>
      'The folder this app runs from cannot be written to. Download the new version by hand and unpack it over this folder.';

  @override
  String get updateFailureDownload =>
      'The download did not finish. Check the network, then try again.';

  @override
  String get updateFailureChecksum =>
      'What arrived is not what the release published, so it has been thrown away.';

  @override
  String get updateFailureUnpack =>
      'The download arrived but could not be unpacked. Try again, or download the new version by hand.';

  @override
  String get updateFailureHandover =>
      'A previous replacement did not finish. Download the new version by hand and unpack it over this folder.';

  @override
  String get updateFailurePermission =>
      'This app is not yet allowed to install unknown apps. Allow it in Android Settings, then come back and press the button again.';

  @override
  String get updateFailureInstaller =>
      'The system installer did not open. Try again, or open the download page and install the APK by hand.';

  @override
  String get myCardTroubleshooting => 'Troubleshooting';

  @override
  String get myCardTroubleshootingSummary =>
      'Network diagnostics and common solutions';

  @override
  String get shareByLinkEmpty =>
      'No shared links yet. Click the button above to select files, or drop files here.';

  @override
  String get troubleshootingTitle => 'Troubleshooting';

  @override
  String get troubleshootingDiagnostics => 'Diagnostics';

  @override
  String get troubleshootingNetworkCheck => 'Network connection';

  @override
  String get troubleshootingNetworkCheckDesc =>
      'Check if your device is connected to the network';

  @override
  String get troubleshootingFirewallCheck => 'Firewall settings';

  @override
  String get troubleshootingFirewallCheckDesc =>
      'Ensure the app is allowed through the firewall';

  @override
  String get troubleshootingPortCheck => 'Port availability';

  @override
  String get troubleshootingPortCheckDesc =>
      'Verify required ports are not blocked';

  @override
  String get troubleshootingVpnCheck => 'VPN interference';

  @override
  String get troubleshootingVpnCheckDesc =>
      'Check if VPN is affecting local network discovery';

  @override
  String get troubleshootingSolutions => 'Common solutions';

  @override
  String get troubleshootingManualIp => 'Manual IP connection';

  @override
  String get troubleshootingManualIpDesc =>
      'Use the + button in the conversation list to manually enter an IP address';

  @override
  String get troubleshootingFirewall => 'Firewall configuration';

  @override
  String get troubleshootingFirewallDesc =>
      'Allow the app in Windows Firewall settings';

  @override
  String get troubleshootingRestart => 'Restart the app';

  @override
  String get troubleshootingRestartDesc => 'Close and reopen the application';

  @override
  String get troubleshootingStatusOk => 'OK';

  @override
  String get troubleshootingStatusWarning => 'Warning';

  @override
  String get troubleshootingStatusError => 'Problem found';

  @override
  String get troubleshootingStatusUnsupported => 'Not applicable';

  @override
  String get troubleshootingChecking => 'Checking…';

  @override
  String get troubleshootingRecheck => 'Re-check';

  @override
  String troubleshootingNetworkOk(int count) {
    return '$count network interfaces available';
  }

  @override
  String get troubleshootingNetworkNone => 'No usable network interface';

  @override
  String troubleshootingPortListening(
    String session,
    String pairing,
    String discovery,
    String link,
  ) {
    return 'Session $session · Pairing $pairing · Discovery UDP $discovery · Link TCP $link';
  }

  @override
  String get troubleshootingPortFallbackNote =>
      'A fallback port still works through Discovery; a direct dial on the well-known port will not.';

  @override
  String troubleshootingLinkPortFallback(String port) {
    return 'Link shares are on fallback TCP $port; make sure the firewall allows it.';
  }

  @override
  String troubleshootingLinkPortIdle(String port) {
    return 'Link sharing has not started yet; the next share will try TCP $port.';
  }

  @override
  String get troubleshootingFirewallOpen =>
      'Inbound rules allow this app on the required ports';

  @override
  String troubleshootingFirewallBlocked(String missing) {
    return 'No inbound allow rule covers: $missing';
  }

  @override
  String get troubleshootingFirewallUnknown =>
      'Could not determine the firewall state';

  @override
  String get troubleshootingFirewallUnsupported => 'Only applies on Windows';

  @override
  String get troubleshootingOpenFirewallPorts => 'Open firewall ports';

  @override
  String get troubleshootingFirewallNotNeeded =>
      'The required ports are not blocked';

  @override
  String get troubleshootingOpeningFirewall =>
      'Waiting for administrator consent…';

  @override
  String get troubleshootingFirewallOpened => 'Firewall rules added';

  @override
  String get troubleshootingFirewallCancelled => 'Cancelled';

  @override
  String get troubleshootingFirewallFailed =>
      'Could not add the rules — allow the ports manually';

  @override
  String get firewallOfferTitle => 'Windows Firewall is blocking connections';

  @override
  String firewallOfferBody(String missing) {
    return 'No inbound allow rule covers: $missing. Other devices will not be able to discover or reach this PC. Open the ports now? (One administrator consent is required.)';
  }

  @override
  String get firewallOfferAllow => 'Allow incoming connections';

  @override
  String get firewallOfferLater => 'Not now';

  @override
  String get troubleshootingVpnNone => 'No VPN or tunnel adapter detected';

  @override
  String troubleshootingVpnFound(String names) {
    return 'Possible VPN or tunnel adapters: $names';
  }

  @override
  String get railUpdate => 'Update';

  @override
  String get railUpdateRunning => 'Updating';

  @override
  String railUpdatePercent(int percent) {
    return '$percent%';
  }

  @override
  String get aliasHelper => 'What other Devices show for this one';

  @override
  String get cancel => 'Cancel';

  @override
  String get close => 'Close';

  @override
  String get save => 'Save';

  @override
  String get manualAddressTitle => 'Reach a Device by address';

  @override
  String get fieldAddress => 'Address';

  @override
  String get addressHelper => 'For a Device Discovery cannot find';

  @override
  String get fieldPort => 'Port';

  @override
  String get portIsANumber => 'A port is a number.';

  @override
  String get manualAddressNote =>
      'Nothing is known about this Device beforehand, so the Session is what proves it belongs in your Owner Group. A Device in a different group is refused.';

  @override
  String get connectByAddress => 'Connect by IP';

  @override
  String get connectByAddressTitle => 'Connect by IP';

  @override
  String get fieldIpAddress => 'IP address';

  @override
  String get connectByAddressNote =>
      'The address is probed first. A Device already in this group connects directly; any other Device is paired automatically before the Session opens.';

  @override
  String get openConversation => 'Open conversation';

  @override
  String get conversationEmpty =>
      'Nothing has been sent or received here yet. Text and images arrive straight away; a file waits for the other Device to accept it.';

  @override
  String get messageHint => 'Type a message';

  @override
  String get send => 'Send';

  @override
  String get removeAttachment => 'Remove';

  @override
  String get conversationListEmpty =>
      'No conversations yet. A nearby Device running this app connects automatically and appears here when discovered.';

  @override
  String get searchConversations => 'Search conversation content';

  @override
  String get conversationSearchEmpty =>
      'No conversation or message matches that search.';

  @override
  String get clearSearch => 'Clear search';

  @override
  String get clearConversation => 'Clear chat history';

  @override
  String get clearConversationConfirmTitle => 'Clear chat history?';

  @override
  String get clearConversationConfirmBody =>
      'The text, files and images in this conversation will be deleted from this device. This cannot be undone. Clipboard history is not affected.';

  @override
  String get clearConversationConfirmAction => 'Clear';

  @override
  String get deleteConversation => 'Delete';

  @override
  String get deleteConversationConfirmTitle => 'Delete conversation?';

  @override
  String get deleteConversationConfirmBody =>
      'This forgets the Device and its pairing permissions, closes the connection and clears chat and clipboard history plus unsent drafts. Files you sent or received are kept, and the current system clipboard content stays. This cannot be undone.';

  @override
  String get editRemark => 'Edit remark';

  @override
  String get remarkFieldLabel => 'Remark';

  @override
  String get remarkHelper =>
      'Shown on this Device instead of the announced name or address. The other Device never sees it. Leave empty to clear.';

  @override
  String get conversationPickOne =>
      'Pick a conversation on the left, or wait for a nearby Device to connect automatically.';

  @override
  String conversationUnread(int count) {
    return '[$count]';
  }

  @override
  String sendFileTitle(String peer) {
    return 'Send a file to $peer';
  }

  @override
  String get fieldPath => 'Path';

  @override
  String get pathHelper => 'Copy a path, or type one';

  @override
  String get noFileBrowserNote =>
      'This build has no file browser: it ships no plugins, and a native dialog for each platform is its own change. A path is what it takes for now.';

  @override
  String noSuchFile(String path) {
    return 'There is no file at \"$path\".';
  }

  @override
  String get fieldFolder => 'Folder';

  @override
  String get folderHelper => 'Created if it does not exist';

  @override
  String get folderRequired =>
      'A folder is needed: a name from the peer must not be allowed to choose one.';

  @override
  String get folderNote =>
      'A name that arrives with the Transfer is untrusted: it can name a file inside this folder and nothing else.';

  @override
  String get acceptIntoFolder => 'Accept into this folder';

  @override
  String get browseFolder => 'Choose a folder…';

  @override
  String get changeIncomingFolder => 'Change…';

  @override
  String get incomingFolderHint =>
      'Received files are saved here by default. You can still pick another folder for each one.';

  @override
  String get incomingFolderUnset =>
      'You are asked where to save each file as it arrives.';

  @override
  String get folderNotSaved =>
      'Not saved — press Enter, or click away, to keep this folder.';

  @override
  String get myPageTitle => 'My';

  @override
  String get myCardDevices => 'Devices';

  @override
  String myCardDevicesSummary(int count) {
    return 'Known devices: $count';
  }

  @override
  String get myCardClipboard => 'Clipboard';

  @override
  String get myCardClipboardSummary => 'Sync enabled';

  @override
  String get myCardClipboardSummaryDisabled => 'Sync disabled';

  @override
  String get myCardScreenshot => 'Screenshot';

  @override
  String get myCardScreenshotSummaryEnabled => 'On · global hotkey active';

  @override
  String get myCardScreenshotSummaryDisabled => 'Off';

  @override
  String get screenshotHotkeyUnavailable =>
      'That shortcut is unavailable or already taken';

  @override
  String get myCardSettings => 'Settings';

  @override
  String get myCardSettingsSummary => 'Receive folder configured';

  @override
  String get myCardSettingsSummaryUnset => 'Receive folder not set';

  @override
  String get myCardAbout => 'About';

  @override
  String myCardAboutSummary(String version) {
    return 'Version $version';
  }

  @override
  String myCardAboutSummaryUpdate(String version) {
    return 'Version $version · Update available';
  }

  @override
  String get myCardFeedback => 'Feedback or suggestions';

  @override
  String get myCardFeedbackSummary => 'QQ group';

  @override
  String get myViewDetails => 'View details';

  @override
  String get myCardDevTools => 'Developer toolbox';

  @override
  String get myCardDevToolsSummary =>
      'Codecs, hashes, timestamps and other utilities';

  @override
  String get devtoolsTitle => 'Developer toolbox';

  @override
  String get devtoolsInput => 'Input';

  @override
  String get devtoolsOutput => 'Output';

  @override
  String get devtoolsOutputEmpty => 'Output appears here';

  @override
  String get devtoolsCopied => 'Copied';

  @override
  String get devtoolsEncode => 'Encode';

  @override
  String get devtoolsDecode => 'Decode';

  @override
  String get devtoolsFormat => 'Format';

  @override
  String get devtoolsMinify => 'Minify';

  @override
  String get devtoolsGenerate => 'Generate';

  @override
  String get devtoolsToolBase64 => 'Base64';

  @override
  String get devtoolsToolUrl => 'URL codec';

  @override
  String get devtoolsToolJson => 'JSON';

  @override
  String get devtoolsToolXml => 'XML';

  @override
  String get devtoolsToolHash => 'Hash';

  @override
  String get devtoolsToolUuid => 'UUID';

  @override
  String get devtoolsToolTimestamp => 'Timestamp';

  @override
  String get devtoolsToolCron => 'Cron';

  @override
  String get devtoolsToolColor => 'Color';

  @override
  String get devtoolsToolWordCount => 'Word count';

  @override
  String get devtoolsToolPassword => 'Password';

  @override
  String get devtoolsToolRegex => 'Regex';

  @override
  String get devtoolsToolDiff => 'Diff';

  @override
  String get devtoolsToolQr => 'QR code';

  @override
  String get devtoolsToolHttp => 'HTTP';

  @override
  String get devtoolsTimestampHint => 'Unix timestamp or ISO 8601 time';

  @override
  String get devtoolsTimestampUnixSeconds => 'Unix seconds';

  @override
  String get devtoolsTimestampUnixMillis => 'Unix milliseconds';

  @override
  String get devtoolsTimestampIsoUtc => 'ISO 8601 (UTC)';

  @override
  String get devtoolsTimestampIsoLocal => 'Local time';

  @override
  String get devtoolsColorHint => '#RGB, #RRGGBB or rgb(r, g, b)';

  @override
  String get devtoolsColorHex => 'HEX';

  @override
  String get devtoolsColorRgb => 'RGB';

  @override
  String get devtoolsColorHsl => 'HSL';

  @override
  String get devtoolsPasswordLength => 'Length';

  @override
  String get devtoolsPasswordUpper => 'Uppercase';

  @override
  String get devtoolsPasswordLower => 'Lowercase';

  @override
  String get devtoolsPasswordDigits => 'Digits';

  @override
  String get devtoolsPasswordSymbols => 'Symbols';

  @override
  String get devtoolsPasswordGenerate => 'Generate';

  @override
  String get devtoolsRegexPattern => 'Pattern';

  @override
  String get devtoolsRegexTestText => 'Text to test';

  @override
  String get devtoolsRegexCaseSensitive => 'Case sensitive';

  @override
  String get devtoolsRegexMultiLine => 'Multi-line';

  @override
  String get devtoolsRegexDotAll => 'Dot matches newline';

  @override
  String get devtoolsRegexUnicode => 'Unicode';

  @override
  String devtoolsRegexMatchCount(int count) {
    return '$count matches';
  }

  @override
  String get devtoolsRegexNoMatches => 'No matches';

  @override
  String get devtoolsStatsCharacters => 'Characters';

  @override
  String get devtoolsStatsNoWhitespace => 'Characters (no spaces)';

  @override
  String get devtoolsStatsWords => 'Words';

  @override
  String get devtoolsStatsLines => 'Lines';

  @override
  String get devtoolsStatsBytes => 'Bytes (UTF-8)';

  @override
  String get devtoolsQrHint => 'Scan with a phone camera to open';

  @override
  String get devtoolsQrTooLong => 'Too long for a QR code — shorten the text';

  @override
  String get devtoolsRegexTimedOut =>
      'The pattern took too long — try a simpler one';

  @override
  String devtoolsRegexTruncated(int kept, int total) {
    return 'Only the first $kept of $total matches are kept — the copy button carries exactly these';
  }

  @override
  String get devtoolsCopyFailed => 'Copy failed';

  @override
  String get devtoolsOutputTruncated =>
      'Output truncated for display — copy for the full text';

  @override
  String get devtoolsErrorNotBase64 => 'Not valid Base64';

  @override
  String get devtoolsErrorBadUrlEncoding => 'Not valid URL encoding';

  @override
  String get devtoolsErrorNotJson => 'Not valid JSON';

  @override
  String get devtoolsErrorJsonTooComplex =>
      'Valid JSON, but nested too deeply for this tool';

  @override
  String get devtoolsErrorBadPattern => 'Invalid regular expression';

  @override
  String get devtoolsErrorPasswordOptions =>
      'These options cannot produce a password';

  @override
  String get devtoolsErrorTimestamp => 'Not a recognizable timestamp';

  @override
  String get devtoolsErrorColor => 'Not a recognizable colour';

  @override
  String get back => 'Back';

  @override
  String get devtoolsQrSaved => 'QR code saved';

  @override
  String get devtoolsQrSaveFailed => 'Could not save the QR code';

  @override
  String get devtoolsErrorNotXml => 'Not valid XML';

  @override
  String get devtoolsErrorXmlTooComplex =>
      'Valid XML, but nested too deeply for this tool';

  @override
  String get devtoolsErrorBadCron => 'Not a valid cron expression';

  @override
  String get devtoolsErrorDiffTooLarge =>
      'Too much text to diff — each side is limited to 1500 lines';

  @override
  String devtoolsErrorHttpFailed(String detail) {
    return 'Request failed: $detail';
  }

  @override
  String get devtoolsDiffBefore => 'Before';

  @override
  String get devtoolsDiffAfter => 'After';

  @override
  String get devtoolsCronExpression => 'Cron expression';

  @override
  String get devtoolsCronNextRun => 'Next run';

  @override
  String get devtoolsCronNoRuns => 'No runs in the next 10 years';

  @override
  String get devtoolsHttpUrl => 'URL';

  @override
  String get devtoolsHttpHeaders => 'Headers — one per line, Name: value';

  @override
  String get devtoolsHttpBody => 'Body';

  @override
  String get devtoolsHttpSend => 'Send';

  @override
  String get devtoolsHttpSending => 'Sending…';

  @override
  String get devtoolsHttpTruncated => 'response truncated at 5 MB';

  @override
  String get devtoolsHttpHeadersTruncated =>
      'response headers truncated — only the first are shown';

  @override
  String get devtoolsHttpCharsetFallback =>
      'response declared a charset this tool cannot decode — body shown as UTF-8, characters may look wrong';

  @override
  String get devtoolsHttpResponse => 'Response';

  @override
  String get devtoolsHttpCancel => 'Cancel';

  @override
  String get devtoolsCopyAll => 'Copy all';

  @override
  String get settingsBubbles => 'Message bubbles';

  @override
  String get bubbleSkinMine => 'Bubbles I send';

  @override
  String get bubbleSkinTheirs => 'Bubbles I receive';

  @override
  String get bubbleSkinCurrentDefault => 'Theme colours';

  @override
  String get bubbleSkinPickerTitle => 'Bubble skin';

  @override
  String get bubbleSkinSampleMessage => 'This is what a message looks like';

  @override
  String get bubbleSkinSectionDefault => 'Default';

  @override
  String get bubbleSkinSectionGradients => 'Gradients';

  @override
  String get bubbleSkinSectionPictures => 'Bundled pictures';

  @override
  String get bubbleSkinCustomGradient => 'Custom gradient';

  @override
  String get bubbleSkinChoosePicture => 'Choose a picture…';

  @override
  String get bubbleSkinInkDark => 'Dark text';

  @override
  String get bubbleSkinInkLight => 'Light text';

  @override
  String get bubbleSkinScrimNone => 'No dimming';

  @override
  String get bubbleSkinScrimLight => 'Light dimming';

  @override
  String get bubbleSkinScrimHeavy => 'Heavy dimming';

  @override
  String get bubbleSkinDirectionHorizontal => 'Horizontal';

  @override
  String get bubbleSkinDirectionVertical => 'Vertical';

  @override
  String get bubbleSkinDirectionDiagonal => 'Diagonal';

  @override
  String get bubbleSkinAddColour => 'Add colour';

  @override
  String get bubbleSkinRemoveColour => 'Remove';

  @override
  String get bubbleSkinUseThis => 'Use this skin';

  @override
  String get bubbleSkinDone => 'Done';

  @override
  String get bubbleSkinCustomLabel => 'Custom';

  @override
  String get bubbleSkinBadFormat =>
      'That file cannot be a bubble picture — use PNG, JPG, WebP or BMP.';

  @override
  String get bubbleSkinImportFailed =>
      'The picture could not be copied into the app\'s folder, so it was not saved.';

  @override
  String get bubbleSkinImageUnavailable => 'Picture unavailable';

  @override
  String get bubbleSkinImageRules =>
      'The picture is cropped to fill the bubble, so keep the important part near the centre and leave margin around the edges — a bubble is short for a short message and tall for a long one. A width of 512 pixels or more keeps it sharp; anything over about 2 MB gains nothing. Busy backgrounds make the text hard to read — use the dimming options to keep it legible. PNG, JPG, WebP and BMP work; GIF does not. The app keeps its own copy, so moving or deleting the original changes nothing.';

  @override
  String get bubbleSkinPresetBamboo => 'Bamboo';

  @override
  String get bubbleSkinPresetAurora => 'Morning mist';

  @override
  String get bubbleSkinPresetSakura => 'Sakura';

  @override
  String get bubbleSkinPresetHoney => 'Honey';

  @override
  String get bubbleSkinPresetMeadow => 'Meadow';

  @override
  String get bubbleSkinPresetDusk => 'Dusk';

  @override
  String get bubbleSkinPresetMint => 'Mint';

  @override
  String get bubbleSkinPresetDuskPhoto => 'Dusk photo';

  @override
  String get bubbleSkinPresetOcean => 'Ocean';

  @override
  String get bubbleSkinPresetGraphite => 'Graphite';

  @override
  String get bubbleSkinPresetApricot => 'Apricot';

  @override
  String get bubbleSkinPresetLilac => 'Lilac';

  @override
  String get aiLoadFailed => 'The AI configuration could not be read';

  @override
  String get aiPageHint =>
      'Providers and their keys stay on this Device and are never shared with the group. The gateway listens on this machine only unless switched to the LAN.';

  @override
  String get aiCopied => 'Copied';

  @override
  String get aiCopyFailed => 'Copy failed — the clipboard refused the write';

  @override
  String get aiNavGateway => 'Gateway';

  @override
  String get aiSectionProviders => 'Providers';

  @override
  String get aiAddProvider => 'Add provider';

  @override
  String get aiProviderCustom => 'Custom endpoint';

  @override
  String get aiProviderGroupCloud => 'Cloud providers';

  @override
  String get aiProviderGroupLocal => 'Local runtimes';

  @override
  String get aiProviderGroupCustom => 'Custom';

  @override
  String get aiProviderName => 'Name';

  @override
  String get aiProviderApiKey => 'API key';

  @override
  String get aiProviderApiKeyHint =>
      'Stored encrypted on this Device; leave empty for local models';

  @override
  String get aiProviderProxy => 'Proxy';

  @override
  String get aiProviderProxyHint =>
      'HTTP proxy for this provider only, e.g. http://127.0.0.1:7890 — leave empty to connect directly';

  @override
  String get aiProviderModels => 'Models';

  @override
  String aiProviderModelCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count models on',
      one: '1 model on',
    );
    return '$_temp0';
  }

  @override
  String get aiKindPreset => 'Preset';

  @override
  String get aiKindCustom => 'Custom';

  @override
  String get aiKindBuiltin => 'Built-in free';

  @override
  String get aiKindLocal => 'Local';

  @override
  String get aiEditProvider => 'Provider';

  @override
  String get aiEndpointHint => 'Base URL, e.g. https://api.example.com/v1';

  @override
  String get aiFetchModels => 'Fetch models';

  @override
  String get aiFetchEmpty => 'The provider reported no models';

  @override
  String aiFetchAdded(int count) {
    return 'Added $count new model(s)';
  }

  @override
  String get aiFetchNoFree => 'No free models to add';

  @override
  String get aiModelFree => 'Free';

  @override
  String get aiTestConnection => 'Test connection';

  @override
  String aiConnectionOk(int count) {
    return 'Connection OK — the provider reports $count model(s)';
  }

  @override
  String get aiProtocolOpenaiChat => 'OpenAI Chat';

  @override
  String get aiProtocolOpenaiResponses => 'OpenAI Responses';

  @override
  String get aiProtocolAnthropic => 'Anthropic Messages';

  @override
  String get aiProtocolGemini => 'Gemini';

  @override
  String get aiSectionGroups => 'Routing groups';

  @override
  String get aiAddGroup => 'Add routing group';

  @override
  String get aiEditGroup => 'Routing group';

  @override
  String get aiGroupName => 'Name';

  @override
  String get aiGroupMembers => 'Members, tried in order';

  @override
  String get aiGroupEmpty =>
      'No members yet — add at least one model or group.';

  @override
  String get aiGroupsEmpty => 'No routing groups yet.';

  @override
  String aiGroupMemberCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count members',
      one: '1 member',
    );
    return '$_temp0';
  }

  @override
  String get aiAddMember => 'Add member';

  @override
  String get aiMoveUp => 'Move up';

  @override
  String get aiMoveDown => 'Move down';

  @override
  String get aiGatewayTitle => 'Local AI gateway';

  @override
  String get aiGatewayOn =>
      'OpenAI-compatible tools on this machine can use the enabled models';

  @override
  String get aiGatewayOff =>
      'Local tools cannot reach the configured providers';

  @override
  String get aiGatewayEndpoint => 'Endpoint';

  @override
  String get aiGatewayKeys => 'Gateway keys';

  @override
  String get aiGatewayKeyAdd => 'Add gateway key';

  @override
  String get aiGatewayKeyNameHint => 'Key name (e.g. Laptop)';

  @override
  String get aiGatewayKeySecretHint => 'Custom key (optional)';

  @override
  String get aiGatewayKeyCreate => 'Create';

  @override
  String get aiGatewayKeyCancel => 'Cancel';

  @override
  String aiGatewayKeyUsage(int requests, String tokens) {
    return '$requests requests · $tokens tokens';
  }

  @override
  String get aiGatewayKeyDuplicate => 'That key already exists';

  @override
  String get aiGatewayKeyReveal => 'Show key';

  @override
  String get aiGatewayKeyHide => 'Hide key';

  @override
  String get aiDeleteKeyTitle => 'Delete gateway key?';

  @override
  String get aiDeleteKeyBody =>
      'Clients using this key lose access immediately. The last remaining key cannot be deleted.';

  @override
  String get aiGatewayNotListening => 'Configured, but not listening right now';

  @override
  String get aiGatewayNotListeningHint =>
      'The gateway is enabled but did not bind — check that the port is free, then turn the gateway off and on again (or restart the app).';

  @override
  String get aiGatewayHint =>
      'Point an OpenAI-compatible client at this endpoint with a gateway key as its API key.';

  @override
  String get aiGatewayScope => 'Listen on';

  @override
  String get aiGatewayScopeLoopback => 'This device only';

  @override
  String get aiGatewayScopeLan => 'Local network';

  @override
  String get aiGatewayLanEndpoint => 'LAN endpoint';

  @override
  String get aiGatewayLanHint =>
      'LAN mode answers on every network interface over plain HTTP, so any device on the network that has the gateway key can use the configured providers. Keep the key private and only enable this on networks you trust.';

  @override
  String get aiGatewayLanConfirmTitle =>
      'Expose the gateway on the local network?';

  @override
  String get aiGatewayLanConfirmBody =>
      'LAN mode binds to all interfaces and serves plain HTTP — the gateway key can be observed on the network. Only enable this on networks you trust.';

  @override
  String get aiGatewayLanConfirmAction => 'Enable';

  @override
  String get aiGatewayKeysCorrupt =>
      'The gateway key file is corrupted and could not be read — existing keys are unavailable until the file is repaired.';

  @override
  String get aiRoutingTitle => 'Routing';

  @override
  String get aiRoutingSource => 'Agent';

  @override
  String get aiRoutingGateway => 'Gateway';

  @override
  String aiRoutingCooling(int seconds) {
    return 'Cooling ${seconds}s';
  }

  @override
  String get aiRoutingFailed => 'Last request failed';

  @override
  String get aiRoutingAnswering => 'Answering…';

  @override
  String aiRoutingLiveAnswering(String stats) {
    return 'Answering… · $stats';
  }

  @override
  String aiRoutingLiveTokens(String tokens) {
    return '≈$tokens tok';
  }

  @override
  String aiRoutingLiveRate(String rate) {
    return '≈$rate tok/s';
  }

  @override
  String get aiRoutingEmpty => 'No providers yet.';

  @override
  String aiRoutingMoreProviders(int count) {
    return '$count more providers active';
  }

  @override
  String get aiRequestsTitle => 'Requests';

  @override
  String get aiRequestsWindow => 'Last 7 days';

  @override
  String get aiRequestsLive => 'Live';

  @override
  String get aiRequestsLiveWindow => 'Last 3 hours';

  @override
  String get aiRequestsAll => 'All history';

  @override
  String get aiRequestsEmpty => 'No requests yet.';

  @override
  String aiLogSeconds(String value) {
    return '${value}s';
  }

  @override
  String aiLogMetrics(
    String duration,
    String ttft,
    String tokens,
    String percent,
    String speed,
  ) {
    return '$duration · first token $ttft · $tokens tokens · $percent cached · $speed tok/s';
  }

  @override
  String get aiLogInputUncached => 'Input (uncached)';

  @override
  String get aiLogOutput => 'Output';

  @override
  String get aiLogCacheRead => 'Cache read';

  @override
  String get aiLogCacheWrite => 'Cache write';

  @override
  String get aiDeleteProviderTitle => 'Delete provider?';

  @override
  String get aiDeleteProviderBody =>
      'The provider\'s key and models are removed, and every routing-group member pointing at it is dropped.';

  @override
  String get aiDeleteGroupTitle => 'Delete routing group?';

  @override
  String get aiDeleteGroupBody =>
      'The group disappears from /v1/models. Groups that list it as a member keep the reference but it will no longer resolve.';

  @override
  String get kindGroup => 'Group';

  @override
  String get kindGroupCtl => 'Group update';

  @override
  String get refusalGroupUnavailable =>
      'That group is no longer available on this Device.';

  @override
  String get newGroup => 'New group';

  @override
  String get createGroupTitle => 'Start a group chat';

  @override
  String get fieldGroupName => 'Group name';

  @override
  String get groupNameHint => 'Shown to every member';

  @override
  String get groupNameRequired => 'Give the group a name.';

  @override
  String get groupMembersField => 'Members';

  @override
  String get groupMembersHint => 'Devices in your Owner Group';

  @override
  String get groupNoMembers => 'Pick at least one other Device.';

  @override
  String get groupNoCandidates =>
      'No other Devices are in your Owner Group yet.';

  @override
  String get groupCreate => 'Create';

  @override
  String groupMembersSummary(int total, int online) {
    String _temp0 = intl.Intl.pluralLogic(
      total,
      locale: localeName,
      other: '$total Devices',
      one: '1 Device',
    );
    return '$_temp0 · $online online';
  }

  @override
  String get groupDissolvedBadge => 'Dissolved';

  @override
  String get groupReadOnly =>
      'This group was dissolved. Its history stays readable, but nothing more can be sent.';

  @override
  String get groupRename => 'Rename group';

  @override
  String get groupManageMembers => 'Manage members';

  @override
  String get groupAddMembers => 'Add members';

  @override
  String get groupRemoveMember => 'Remove from group';

  @override
  String get groupDissolve => 'Dissolve group';

  @override
  String get groupDissolveConfirmTitle => 'Dissolve this group?';

  @override
  String get groupDissolveConfirmBody =>
      'The group ends for every member. Its history stays readable on each Device, and nothing more can be sent.';

  @override
  String get groupDissolveConfirmAction => 'Dissolve';

  @override
  String get groupLeave => 'Leave group';

  @override
  String get groupLeaveConfirmTitle => 'Leave this group?';

  @override
  String get groupLeaveConfirmBody =>
      'You stop receiving this group\'s messages and can no longer send to it. The creator can add you back.';

  @override
  String get groupLeaveConfirmAction => 'Leave';

  @override
  String get deleteGroupConfirmTitle => 'Delete this group?';

  @override
  String get deleteGroupConfirmBody =>
      'The group and its history are removed from this Device only. Other members keep theirs.';

  @override
  String get groupEventCreate => 'Group created';

  @override
  String get groupEventRename => 'Group renamed';

  @override
  String groupEventAdd(String name) {
    return '$name joined';
  }

  @override
  String groupEventRemove(String name) {
    return '$name was removed';
  }

  @override
  String get groupEventDissolve => 'Group dissolved';

  @override
  String groupEventLeave(String name) {
    return '$name left';
  }

  @override
  String get sysQueueFull =>
      'Some queued messages were dropped — too many were waiting to be sent.';

  @override
  String get sysSendFailed => 'A queued message could not be delivered.';

  @override
  String get messageGroupQueued => 'Queued';

  @override
  String get messageGroupQueuedHint => 'Waiting for a member to come online';

  @override
  String groupOwedMembers(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Reaching $count more members',
      one: 'Reaching 1 more member',
    );
    return '$_temp0';
  }

  @override
  String get mentionedYou => 'Mentioned you';

  @override
  String get groupMembersTitle => 'Members';

  @override
  String get groupMemberSelf => 'this Device';

  @override
  String get groupMemberCreator => 'Owner';

  @override
  String groupMemberRemoveConfirm(String name) {
    return 'Remove $name from the group?';
  }

  @override
  String groupRemoveMemberTooltip(String name) {
    return 'Remove $name from the group';
  }

  @override
  String groupAddMemberTooltip(String name) {
    return 'Add $name to the group';
  }

  @override
  String get aiPolishTooltip => 'Polish with AI';

  @override
  String get aiPolishNoRuntime => 'AI is not configured on this Device';

  @override
  String get aiPolishNoModel => 'No AI model is available';

  @override
  String aiPolishFailed(String error) {
    return 'Polish failed: $error';
  }

  @override
  String get aiPolishPreviewTitle => 'Polished draft';

  @override
  String get aiPolishReplace => 'Replace';

  @override
  String get aiPolishDiscarded =>
      'Polish result discarded — the conversation is no longer showing';

  @override
  String get aiSectionSettings => 'Settings';

  @override
  String get aiDefaultModel => 'Default model';

  @override
  String get aiDefaultModelAuto => 'Automatic';

  @override
  String get aiDefaultModelHint =>
      'The model built-in AI features use, such as polishing a message draft. Automatic prefers a routing group, then the first available model.';

  @override
  String get aiPolishPromptTitle => 'Polish prompt';

  @override
  String get aiPolishPromptHint =>
      'System prompt sent with every polish request. Leave empty to use the built-in one.';
}
