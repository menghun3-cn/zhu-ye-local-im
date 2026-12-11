import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh'),
  ];

  /// No description provided for @appTitle.
  ///
  /// In en, this message translates to:
  /// **'Zhuye Local Transfer'**
  String get appTitle;

  /// No description provided for @startupFailureTitle.
  ///
  /// In en, this message translates to:
  /// **'Zhuye Local Transfer could not start'**
  String get startupFailureTitle;

  /// No description provided for @tabConversation.
  ///
  /// In en, this message translates to:
  /// **'Conversations'**
  String get tabConversation;

  /// No description provided for @tabTransfers.
  ///
  /// In en, this message translates to:
  /// **'Transfers'**
  String get tabTransfers;

  /// No description provided for @tabAi.
  ///
  /// In en, this message translates to:
  /// **'AI'**
  String get tabAi;

  /// No description provided for @tabMy.
  ///
  /// In en, this message translates to:
  /// **'My'**
  String get tabMy;

  /// No description provided for @tabDevices.
  ///
  /// In en, this message translates to:
  /// **'Devices'**
  String get tabDevices;

  /// No description provided for @tabClipboard.
  ///
  /// In en, this message translates to:
  /// **'Clipboard'**
  String get tabClipboard;

  /// No description provided for @tabSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get tabSettings;

  /// No description provided for @tabAbout.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get tabAbout;

  /// No description provided for @failureUnreachable.
  ///
  /// In en, this message translates to:
  /// **'Could not reach the Device: {detail}'**
  String failureUnreachable(String detail);

  /// No description provided for @failurePairing.
  ///
  /// In en, this message translates to:
  /// **'Automatic connection failed: {detail}'**
  String failurePairing(String detail);

  /// No description provided for @failureCannotReach.
  ///
  /// In en, this message translates to:
  /// **'Could not reach the other Device: {detail}. Check that it is running, that both machines are on the same network, and that its firewall allows incoming TCP 47656.'**
  String failureCannotReach(String detail);

  /// No description provided for @refusalSessionAlreadyOpen.
  ///
  /// In en, this message translates to:
  /// **'A Session with {peer} is already open.'**
  String refusalSessionAlreadyOpen(String peer);

  /// No description provided for @refusalPeerAddressUnknown.
  ///
  /// In en, this message translates to:
  /// **'Nothing is known about where {peer} is. Wait until this Device has discovered it, then try again.'**
  String refusalPeerAddressUnknown(String peer);

  /// No description provided for @refusalNoAddressGiven.
  ///
  /// In en, this message translates to:
  /// **'No address was given.'**
  String get refusalNoAddressGiven;

  /// No description provided for @refusalPortNotAPort.
  ///
  /// In en, this message translates to:
  /// **'{value} is not a port.'**
  String refusalPortNotAPort(String value);

  /// No description provided for @refusalOfferAlreadyAnswered.
  ///
  /// In en, this message translates to:
  /// **'This offer has already been answered.'**
  String get refusalOfferAlreadyAnswered;

  /// No description provided for @refusalNoPeerConnected.
  ///
  /// In en, this message translates to:
  /// **'No Device is connected.'**
  String get refusalNoPeerConnected;

  /// No description provided for @refusalNoSessionOpen.
  ///
  /// In en, this message translates to:
  /// **'No Session is open with {peer}.'**
  String refusalNoSessionOpen(String peer);

  /// No description provided for @refusalSeveralPeersConnected.
  ///
  /// In en, this message translates to:
  /// **'More than one Device is connected; name the one to send to.'**
  String get refusalSeveralPeersConnected;

  /// No description provided for @refusalNotPaired.
  ///
  /// In en, this message translates to:
  /// **'This Device has not joined a group yet, so it accepts no Sessions.'**
  String get refusalNotPaired;

  /// No description provided for @refusalNoFreeFileName.
  ///
  /// In en, this message translates to:
  /// **'No free name is left for \"{name}\" in that folder.'**
  String refusalNoFreeFileName(String name);

  /// No description provided for @refusalInvalidAddress.
  ///
  /// In en, this message translates to:
  /// **'Enter an IP address.'**
  String get refusalInvalidAddress;

  /// No description provided for @refusalDeviceNotReachable.
  ///
  /// In en, this message translates to:
  /// **'No Device answered at {address}.'**
  String refusalDeviceNotReachable(String address);

  /// No description provided for @refusalEmptyFolder.
  ///
  /// In en, this message translates to:
  /// **'That folder has no files to send.'**
  String get refusalEmptyFolder;

  /// No description provided for @refusalTooManyFiles.
  ///
  /// In en, this message translates to:
  /// **'That folder holds {count} files, more than one transfer can carry.'**
  String refusalTooManyFiles(String count);

  /// No description provided for @refusalFilesTooLarge.
  ///
  /// In en, this message translates to:
  /// **'That folder is too large for one transfer.'**
  String get refusalFilesTooLarge;

  /// No description provided for @refusalFileTooLarge.
  ///
  /// In en, this message translates to:
  /// **'\"{name}\" is over the size limit for a single file.'**
  String refusalFileTooLarge(String name);

  /// No description provided for @refusalLocalFileMissing.
  ///
  /// In en, this message translates to:
  /// **'\"{name}\" is no longer on this machine.'**
  String refusalLocalFileMissing(String name);

  /// No description provided for @kindText.
  ///
  /// In en, this message translates to:
  /// **'Text'**
  String get kindText;

  /// No description provided for @kindFiles.
  ///
  /// In en, this message translates to:
  /// **'Files'**
  String get kindFiles;

  /// No description provided for @kindImages.
  ///
  /// In en, this message translates to:
  /// **'Images'**
  String get kindImages;

  /// No description provided for @kindClipboard.
  ///
  /// In en, this message translates to:
  /// **'Clipboard'**
  String get kindClipboard;

  /// No description provided for @kindEmoji.
  ///
  /// In en, this message translates to:
  /// **'Emoji'**
  String get kindEmoji;

  /// No description provided for @stateAwaitingDecision.
  ///
  /// In en, this message translates to:
  /// **'Waiting for an answer'**
  String get stateAwaitingDecision;

  /// No description provided for @stateTransferring.
  ///
  /// In en, this message translates to:
  /// **'Transferring'**
  String get stateTransferring;

  /// No description provided for @stateVerifying.
  ///
  /// In en, this message translates to:
  /// **'Checking'**
  String get stateVerifying;

  /// No description provided for @stateCompleted.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get stateCompleted;

  /// No description provided for @stateRejected.
  ///
  /// In en, this message translates to:
  /// **'Refused'**
  String get stateRejected;

  /// No description provided for @stateCancelled.
  ///
  /// In en, this message translates to:
  /// **'Cancelled'**
  String get stateCancelled;

  /// No description provided for @stateWithdrawn.
  ///
  /// In en, this message translates to:
  /// **'Withdrawn'**
  String get stateWithdrawn;

  /// No description provided for @stateFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get stateFailed;

  /// No description provided for @transferElapsed.
  ///
  /// In en, this message translates to:
  /// **'Elapsed {duration}'**
  String transferElapsed(String duration);

  /// No description provided for @transferTook.
  ///
  /// In en, this message translates to:
  /// **'Took {duration}'**
  String transferTook(String duration);

  /// No description provided for @durationSeconds.
  ///
  /// In en, this message translates to:
  /// **'{seconds}s'**
  String durationSeconds(int seconds);

  /// No description provided for @durationMinutes.
  ///
  /// In en, this message translates to:
  /// **'{minutes}m {seconds}s'**
  String durationMinutes(int minutes, int seconds);

  /// No description provided for @durationHours.
  ///
  /// In en, this message translates to:
  /// **'{hours}h {minutes}m'**
  String durationHours(int hours, int minutes);

  /// No description provided for @clipboardModeOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get clipboardModeOff;

  /// No description provided for @clipboardModeStage.
  ///
  /// In en, this message translates to:
  /// **'Ask me'**
  String get clipboardModeStage;

  /// No description provided for @clipboardModeMirror.
  ///
  /// In en, this message translates to:
  /// **'Mirror'**
  String get clipboardModeMirror;

  /// No description provided for @clipboardModeOffMeans.
  ///
  /// In en, this message translates to:
  /// **'Nothing is captured, and nothing arrives.'**
  String get clipboardModeOffMeans;

  /// No description provided for @clipboardModeStageMeans.
  ///
  /// In en, this message translates to:
  /// **'A copy here travels to the group. Incoming copies wait for you.'**
  String get clipboardModeStageMeans;

  /// No description provided for @clipboardModeMirrorMeans.
  ///
  /// In en, this message translates to:
  /// **'A copy here travels to the group, and incoming copies replace this clipboard on their own.'**
  String get clipboardModeMirrorMeans;

  /// No description provided for @yes.
  ///
  /// In en, this message translates to:
  /// **'yes'**
  String get yes;

  /// No description provided for @no.
  ///
  /// In en, this message translates to:
  /// **'no'**
  String get no;

  /// No description provided for @neverSeen.
  ///
  /// In en, this message translates to:
  /// **'Never seen'**
  String get neverSeen;

  /// No description provided for @peerNotAccepting.
  ///
  /// In en, this message translates to:
  /// **'{address}, not accepting Sessions'**
  String peerNotAccepting(String address);

  /// No description provided for @timeNever.
  ///
  /// In en, this message translates to:
  /// **'never'**
  String get timeNever;

  /// No description provided for @timeJustNow.
  ///
  /// In en, this message translates to:
  /// **'just now'**
  String get timeJustNow;

  /// No description provided for @timeAMinuteAgo.
  ///
  /// In en, this message translates to:
  /// **'a minute ago'**
  String get timeAMinuteAgo;

  /// No description provided for @timeMinutesAgo.
  ///
  /// In en, this message translates to:
  /// **'{count} minutes ago'**
  String timeMinutesAgo(int count);

  /// No description provided for @timeAnHourAgo.
  ///
  /// In en, this message translates to:
  /// **'an hour ago'**
  String get timeAnHourAgo;

  /// No description provided for @timeHoursAgo.
  ///
  /// In en, this message translates to:
  /// **'{count} hours ago'**
  String timeHoursAgo(int count);

  /// No description provided for @timeYesterday.
  ///
  /// In en, this message translates to:
  /// **'yesterday'**
  String get timeYesterday;

  /// No description provided for @timeDaysAgo.
  ///
  /// In en, this message translates to:
  /// **'{count} days ago'**
  String timeDaysAgo(int count);

  /// No description provided for @byAddress.
  ///
  /// In en, this message translates to:
  /// **'By address'**
  String get byAddress;

  /// No description provided for @devicesEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'Nothing has been discovered yet. Devices running this app on the same network appear here; one Discovery cannot reach can still be dialled by address.'**
  String get devicesEmptyHint;

  /// No description provided for @localIpAddress.
  ///
  /// In en, this message translates to:
  /// **'This device\'s IP'**
  String get localIpAddress;

  /// No description provided for @localIpUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This device\'s address is unavailable'**
  String get localIpUnavailable;

  /// No description provided for @rename.
  ///
  /// In en, this message translates to:
  /// **'Rename'**
  String get rename;

  /// No description provided for @factPlatform.
  ///
  /// In en, this message translates to:
  /// **'Platform'**
  String get factPlatform;

  /// No description provided for @factOwnerGroup.
  ///
  /// In en, this message translates to:
  /// **'Owner Group'**
  String get factOwnerGroup;

  /// No description provided for @factSessions.
  ///
  /// In en, this message translates to:
  /// **'Sessions'**
  String get factSessions;

  /// No description provided for @factListening.
  ///
  /// In en, this message translates to:
  /// **'Listening'**
  String get factListening;

  /// No description provided for @clipboardCanOriginate.
  ///
  /// In en, this message translates to:
  /// **'can originate: {value}'**
  String clipboardCanOriginate(String value);

  /// No description provided for @clipboardCanApply.
  ///
  /// In en, this message translates to:
  /// **'can apply: {value}'**
  String clipboardCanApply(String value);

  /// No description provided for @groupDevices.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 Device} other{{count} Devices}}'**
  String groupDevices(int count);

  /// No description provided for @sessionsOpen.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 open} other{{count} open}}'**
  String sessionsOpen(int count);

  /// No description provided for @sessionsAutoConnectPending.
  ///
  /// In en, this message translates to:
  /// **'establishing a connection automatically'**
  String get sessionsAutoConnectPending;

  /// No description provided for @connectionNotReady.
  ///
  /// In en, this message translates to:
  /// **'connection channel not ready'**
  String get connectionNotReady;

  /// No description provided for @onPort.
  ///
  /// In en, this message translates to:
  /// **'on port {port}'**
  String onPort(int port);

  /// No description provided for @automaticConnectionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Automatic connections'**
  String get automaticConnectionsTitle;

  /// No description provided for @automaticConnectionsBody.
  ///
  /// In en, this message translates to:
  /// **'Devices running this app on the same local network connect automatically when they are discovered. Send text, images, files and emoji directly; no pairing or request to accept.'**
  String get automaticConnectionsBody;

  /// No description provided for @automaticConnectionsReady.
  ///
  /// In en, this message translates to:
  /// **'Ready: discovered Devices connect automatically'**
  String get automaticConnectionsReady;

  /// No description provided for @automaticConnectionsUnavailable.
  ///
  /// In en, this message translates to:
  /// **'This Device cannot accept automatic connections right now, but it can still connect outwards.'**
  String get automaticConnectionsUnavailable;

  /// No description provided for @factAutomaticConnections.
  ///
  /// In en, this message translates to:
  /// **'Automatic connections'**
  String get factAutomaticConnections;

  /// No description provided for @peerNameNotAnnounced.
  ///
  /// In en, this message translates to:
  /// **'name not announced yet'**
  String get peerNameNotAnnounced;

  /// No description provided for @sessionOpen.
  ///
  /// In en, this message translates to:
  /// **'Session open'**
  String get sessionOpen;

  /// No description provided for @lastSeen.
  ///
  /// In en, this message translates to:
  /// **'last seen {when}'**
  String lastSeen(String when);

  /// No description provided for @notInOwnerGroup.
  ///
  /// In en, this message translates to:
  /// **'not in this Owner Group'**
  String get notInOwnerGroup;

  /// No description provided for @trusted.
  ///
  /// In en, this message translates to:
  /// **'trusted'**
  String get trusted;

  /// No description provided for @presenceOnline.
  ///
  /// In en, this message translates to:
  /// **'Online'**
  String get presenceOnline;

  /// No description provided for @presenceConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting'**
  String get presenceConnecting;

  /// No description provided for @presenceOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get presenceOffline;

  /// No description provided for @presenceOfflineWithLastSeen.
  ///
  /// In en, this message translates to:
  /// **'Offline · {when}'**
  String presenceOfflineWithLastSeen(String when);

  /// No description provided for @menuSendFile.
  ///
  /// In en, this message translates to:
  /// **'Send a file'**
  String get menuSendFile;

  /// No description provided for @menuSendFolder.
  ///
  /// In en, this message translates to:
  /// **'Send a folder'**
  String get menuSendFolder;

  /// No description provided for @menuSendEmoji.
  ///
  /// In en, this message translates to:
  /// **'Send an emoji'**
  String get menuSendEmoji;

  /// No description provided for @emojiRecent.
  ///
  /// In en, this message translates to:
  /// **'Recent'**
  String get emojiRecent;

  /// No description provided for @dropToAttach.
  ///
  /// In en, this message translates to:
  /// **'Let go to attach'**
  String get dropToAttach;

  /// No description provided for @trustDevice.
  ///
  /// In en, this message translates to:
  /// **'Trust this Device'**
  String get trustDevice;

  /// No description provided for @stopTrustingDevice.
  ///
  /// In en, this message translates to:
  /// **'Stop trusting this Device'**
  String get stopTrustingDevice;

  /// No description provided for @openSession.
  ///
  /// In en, this message translates to:
  /// **'Open a Session'**
  String get openSession;

  /// No description provided for @nothingToDialYet.
  ///
  /// In en, this message translates to:
  /// **'Nothing to dial yet: this Device has not been seen'**
  String get nothingToDialYet;

  /// No description provided for @nothingKnownAboutPeer.
  ///
  /// In en, this message translates to:
  /// **'Nothing known about where this Device is'**
  String get nothingKnownAboutPeer;

  /// No description provided for @connect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get connect;

  /// No description provided for @connectingAutomatically.
  ///
  /// In en, this message translates to:
  /// **'Connecting automatically'**
  String get connectingAutomatically;

  /// No description provided for @autoReconnectPending.
  ///
  /// In en, this message translates to:
  /// **'will reconnect automatically'**
  String get autoReconnectPending;

  /// No description provided for @autoConnectingSoon.
  ///
  /// In en, this message translates to:
  /// **'waiting for the other Device to become reachable'**
  String get autoConnectingSoon;

  /// No description provided for @transfersEmptyHint.
  ///
  /// In en, this message translates to:
  /// **'No files have been transferred yet. Text messages live in their conversations, not here.'**
  String get transfersEmptyHint;

  /// No description provided for @transferTo.
  ///
  /// In en, this message translates to:
  /// **'To {peer}'**
  String transferTo(String peer);

  /// No description provided for @transferFrom.
  ///
  /// In en, this message translates to:
  /// **'From {peer}'**
  String transferFrom(String peer);

  /// No description provided for @andMore.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{and 1 more} other{and {count} more}}'**
  String andMore(int count);

  /// No description provided for @bytesOf.
  ///
  /// In en, this message translates to:
  /// **'{transferred} of {total}'**
  String bytesOf(String transferred, String total);

  /// No description provided for @accept.
  ///
  /// In en, this message translates to:
  /// **'Accept'**
  String get accept;

  /// No description provided for @refuse.
  ///
  /// In en, this message translates to:
  /// **'Refuse'**
  String get refuse;

  /// No description provided for @cancelSend.
  ///
  /// In en, this message translates to:
  /// **'Cancel sending'**
  String get cancelSend;

  /// No description provided for @messageUnsent.
  ///
  /// In en, this message translates to:
  /// **'Not sent'**
  String get messageUnsent;

  /// No description provided for @messageUnsentHint.
  ///
  /// In en, this message translates to:
  /// **'Not sent — goes out on its own when they\'re back; tap to resend now'**
  String get messageUnsentHint;

  /// No description provided for @resendMessageTitle.
  ///
  /// In en, this message translates to:
  /// **'Resend this message?'**
  String get resendMessageTitle;

  /// No description provided for @resendMessageBody.
  ///
  /// In en, this message translates to:
  /// **'It was not delivered. It will send itself when they\'re back — resend it now?'**
  String get resendMessageBody;

  /// No description provided for @resend.
  ///
  /// In en, this message translates to:
  /// **'Resend'**
  String get resend;

  /// No description provided for @whereShouldFilesLand.
  ///
  /// In en, this message translates to:
  /// **'Where should these files land?'**
  String get whereShouldFilesLand;

  /// No description provided for @whereShouldThisArrive.
  ///
  /// In en, this message translates to:
  /// **'Where should this arrive?'**
  String get whereShouldThisArrive;

  /// No description provided for @openContainingFolder.
  ///
  /// In en, this message translates to:
  /// **'Open containing folder'**
  String get openContainingFolder;

  /// No description provided for @cannotOpenFolder.
  ///
  /// In en, this message translates to:
  /// **'Could not open that folder.'**
  String get cannotOpenFolder;

  /// No description provided for @openFile.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get openFile;

  /// No description provided for @cannotOpenFile.
  ///
  /// In en, this message translates to:
  /// **'Could not open that file.'**
  String get cannotOpenFile;

  /// No description provided for @copyFile.
  ///
  /// In en, this message translates to:
  /// **'Copy file'**
  String get copyFile;

  /// No description provided for @cannotCopyFile.
  ///
  /// In en, this message translates to:
  /// **'Could not copy that file.'**
  String get cannotCopyFile;

  /// No description provided for @copyImage.
  ///
  /// In en, this message translates to:
  /// **'Copy image'**
  String get copyImage;

  /// No description provided for @cannotCopyImage.
  ///
  /// In en, this message translates to:
  /// **'Could not copy that image.'**
  String get cannotCopyImage;

  /// No description provided for @copyText.
  ///
  /// In en, this message translates to:
  /// **'Copy text'**
  String get copyText;

  /// No description provided for @cannotCopyText.
  ///
  /// In en, this message translates to:
  /// **'Could not copy that text.'**
  String get cannotCopyText;

  /// No description provided for @copySelection.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get copySelection;

  /// No description provided for @deleteMessage.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get deleteMessage;

  /// No description provided for @withdrawMessage.
  ///
  /// In en, this message translates to:
  /// **'Withdraw'**
  String get withdrawMessage;

  /// No description provided for @shareFile.
  ///
  /// In en, this message translates to:
  /// **'Share'**
  String get shareFile;

  /// No description provided for @cannotShareFile.
  ///
  /// In en, this message translates to:
  /// **'Could not share that file.'**
  String get cannotShareFile;

  /// No description provided for @shareByLink.
  ///
  /// In en, this message translates to:
  /// **'Share by link'**
  String get shareByLink;

  /// No description provided for @shareByLinkTitle.
  ///
  /// In en, this message translates to:
  /// **'Share by link'**
  String get shareByLinkTitle;

  /// No description provided for @shareByLinkDesc.
  ///
  /// In en, this message translates to:
  /// **'Anyone with this link can download the file. The link expires in 30 minutes.'**
  String get shareByLinkDesc;

  /// No description provided for @shareByLinkExpiry.
  ///
  /// In en, this message translates to:
  /// **'Link expires in 30 minutes'**
  String get shareByLinkExpiry;

  /// No description provided for @shareByLinkCopied.
  ///
  /// In en, this message translates to:
  /// **'Link copied to clipboard'**
  String get shareByLinkCopied;

  /// No description provided for @shareByLinkCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get shareByLinkCopy;

  /// No description provided for @shareByLinkFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed to create link'**
  String get shareByLinkFailed;

  /// No description provided for @shareByLinkCopyQr.
  ///
  /// In en, this message translates to:
  /// **'Copy QR code'**
  String get shareByLinkCopyQr;

  /// No description provided for @shareByLinkCopiedQr.
  ///
  /// In en, this message translates to:
  /// **'QR code copied to clipboard'**
  String get shareByLinkCopiedQr;

  /// No description provided for @shareByLinkCopyQrFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not copy the QR code.'**
  String get shareByLinkCopyQrFailed;

  /// No description provided for @shareByLinkNoFiles.
  ///
  /// In en, this message translates to:
  /// **'No files to share.'**
  String get shareByLinkNoFiles;

  /// No description provided for @shareByLinkDropHint.
  ///
  /// In en, this message translates to:
  /// **'Release to create a share link'**
  String get shareByLinkDropHint;

  /// No description provided for @shareByLinkQrEnlarge.
  ///
  /// In en, this message translates to:
  /// **'Tap to enlarge the QR code'**
  String get shareByLinkQrEnlarge;

  /// No description provided for @shareByLinkFileCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 file} other{{count} files}}'**
  String shareByLinkFileCount(int count);

  /// No description provided for @forward.
  ///
  /// In en, this message translates to:
  /// **'Forward'**
  String get forward;

  /// No description provided for @multiSelect.
  ///
  /// In en, this message translates to:
  /// **'Select'**
  String get multiSelect;

  /// No description provided for @forwardTo.
  ///
  /// In en, this message translates to:
  /// **'Forward to'**
  String get forwardTo;

  /// No description provided for @noDevicesToForward.
  ///
  /// In en, this message translates to:
  /// **'No Devices to forward to yet.'**
  String get noDevicesToForward;

  /// No description provided for @searchForwardTargets.
  ///
  /// In en, this message translates to:
  /// **'Search Devices'**
  String get searchForwardTargets;

  /// No description provided for @forwardTargetNoMatch.
  ///
  /// In en, this message translates to:
  /// **'No Device matches that search.'**
  String get forwardTargetNoMatch;

  /// No description provided for @selectedCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 selected} other{{count} selected}}'**
  String selectedCount(int count);

  /// No description provided for @forwardFailedCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 message could not be forwarded.} other{{count} messages could not be forwarded.}}'**
  String forwardFailedCount(int count);

  /// No description provided for @clipboardSyncHeader.
  ///
  /// In en, this message translates to:
  /// **'Clipboard sync'**
  String get clipboardSyncHeader;

  /// No description provided for @clipboardWaitingHeader.
  ///
  /// In en, this message translates to:
  /// **'Waiting for you'**
  String get clipboardWaitingHeader;

  /// No description provided for @clipboardAppliedHeader.
  ///
  /// In en, this message translates to:
  /// **'Put on this clipboard'**
  String get clipboardAppliedHeader;

  /// No description provided for @clipboardNothingStaged.
  ///
  /// In en, this message translates to:
  /// **'Nothing is waiting to be applied.'**
  String get clipboardNothingStaged;

  /// No description provided for @clipboardNothingApplied.
  ///
  /// In en, this message translates to:
  /// **'Nothing has reached this clipboard yet.'**
  String get clipboardNothingApplied;

  /// No description provided for @clipboardNeedsGroup.
  ///
  /// In en, this message translates to:
  /// **'Clipboard sync happens inside an Owner Group, and this Device is not in one yet.'**
  String get clipboardNeedsGroup;

  /// No description provided for @clipboardPeersHeader.
  ///
  /// In en, this message translates to:
  /// **'Devices that may share the clipboard'**
  String get clipboardPeersHeader;

  /// No description provided for @clipboardPeersHint.
  ///
  /// In en, this message translates to:
  /// **'Only the devices ticked below receive what this Device copies, and only their entries are applied here.'**
  String get clipboardPeersHint;

  /// No description provided for @clipboardPeersEmpty.
  ///
  /// In en, this message translates to:
  /// **'No connected Devices yet; when one appears automatically, come back and tick it for clipboard sharing.'**
  String get clipboardPeersEmpty;

  /// No description provided for @clipboardNoteBoth.
  ///
  /// In en, this message translates to:
  /// **'Copies made here travel to the group, and copies from the group replace this clipboard.'**
  String get clipboardNoteBoth;

  /// No description provided for @clipboardNoteApplyOnly.
  ///
  /// In en, this message translates to:
  /// **'This platform only lets an app read its clipboard while its window is on screen, so copies made here travel only while this window is focused. Copies from the group are applied at any time.'**
  String get clipboardNoteApplyOnly;

  /// No description provided for @clipboardNoteOriginateOnly.
  ///
  /// In en, this message translates to:
  /// **'Copies made here travel to the group. This platform cannot apply a copy that arrives.'**
  String get clipboardNoteOriginateOnly;

  /// No description provided for @clipboardNoteNone.
  ///
  /// In en, this message translates to:
  /// **'This platform lets this app do nothing with its clipboard, in either direction.'**
  String get clipboardNoteNone;

  /// No description provided for @entryFrom.
  ///
  /// In en, this message translates to:
  /// **'from {origin} · {when}'**
  String entryFrom(String origin, String when);

  /// No description provided for @apply.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get apply;

  /// No description provided for @settingsThisDevice.
  ///
  /// In en, this message translates to:
  /// **'This Device'**
  String get settingsThisDevice;

  /// No description provided for @settingsWhereThingsGo.
  ///
  /// In en, this message translates to:
  /// **'Where things go'**
  String get settingsWhereThingsGo;

  /// No description provided for @settingsNotices.
  ///
  /// In en, this message translates to:
  /// **'Notices'**
  String get settingsNotices;

  /// No description provided for @settingsWindowAndStartup.
  ///
  /// In en, this message translates to:
  /// **'Window and startup'**
  String get settingsWindowAndStartup;

  /// No description provided for @settingsStartWithWindows.
  ///
  /// In en, this message translates to:
  /// **'Start with Windows'**
  String get settingsStartWithWindows;

  /// No description provided for @settingsStartWithWindowsOn.
  ///
  /// In en, this message translates to:
  /// **'Starts by itself when you sign in.'**
  String get settingsStartWithWindowsOn;

  /// No description provided for @settingsStartWithWindowsOff.
  ///
  /// In en, this message translates to:
  /// **'You start it yourself.'**
  String get settingsStartWithWindowsOff;

  /// No description provided for @settingsCloseButton.
  ///
  /// In en, this message translates to:
  /// **'When the close button is clicked'**
  String get settingsCloseButton;

  /// No description provided for @settingsCloseToTray.
  ///
  /// In en, this message translates to:
  /// **'Minimise to the notification area'**
  String get settingsCloseToTray;

  /// No description provided for @settingsCloseQuit.
  ///
  /// In en, this message translates to:
  /// **'Quit'**
  String get settingsCloseQuit;

  /// No description provided for @settingsCloseToTrayHint.
  ///
  /// In en, this message translates to:
  /// **'The window is hidden and the app keeps running in the background, so it can still receive things.'**
  String get settingsCloseToTrayHint;

  /// No description provided for @settingsCloseQuitHint.
  ///
  /// In en, this message translates to:
  /// **'Closing the window ends the app.'**
  String get settingsCloseQuitHint;

  /// No description provided for @settingsUpdate.
  ///
  /// In en, this message translates to:
  /// **'Update checks'**
  String get settingsUpdate;

  /// No description provided for @settingsPeriodicUpdateTitle.
  ///
  /// In en, this message translates to:
  /// **'Check for updates in the background'**
  String get settingsPeriodicUpdateTitle;

  /// No description provided for @settingsPeriodicUpdateOn.
  ///
  /// In en, this message translates to:
  /// **'The app checks for a newer build on its own.'**
  String get settingsPeriodicUpdateOn;

  /// No description provided for @settingsPeriodicUpdateOff.
  ///
  /// In en, this message translates to:
  /// **'The app only checks when you ask it to.'**
  String get settingsPeriodicUpdateOff;

  /// No description provided for @settingsUpdateFrequency.
  ///
  /// In en, this message translates to:
  /// **'How often'**
  String get settingsUpdateFrequency;

  /// No description provided for @settingsUpdateHint.
  ///
  /// In en, this message translates to:
  /// **'A check asks GitHub for the published version and sends nothing about this Device. Turning it off leaves the startup check alone.'**
  String get settingsUpdateHint;

  /// No description provided for @updateIntervalHourly.
  ///
  /// In en, this message translates to:
  /// **'Every hour'**
  String get updateIntervalHourly;

  /// No description provided for @updateIntervalSixHours.
  ///
  /// In en, this message translates to:
  /// **'Every 6 hours'**
  String get updateIntervalSixHours;

  /// No description provided for @updateIntervalDaily.
  ///
  /// In en, this message translates to:
  /// **'Daily'**
  String get updateIntervalDaily;

  /// No description provided for @updateIntervalThreeDays.
  ///
  /// In en, this message translates to:
  /// **'Every 3 days'**
  String get updateIntervalThreeDays;

  /// No description provided for @factAlias.
  ///
  /// In en, this message translates to:
  /// **'Alias'**
  String get factAlias;

  /// No description provided for @factFingerprint.
  ///
  /// In en, this message translates to:
  /// **'Fingerprint'**
  String get factFingerprint;

  /// No description provided for @renameThisDevice.
  ///
  /// In en, this message translates to:
  /// **'Rename this Device'**
  String get renameThisDevice;

  /// No description provided for @factIdentity.
  ///
  /// In en, this message translates to:
  /// **'Identity'**
  String get factIdentity;

  /// No description provided for @notStoredOnThisDevice.
  ///
  /// In en, this message translates to:
  /// **'not stored on this Device'**
  String get notStoredOnThisDevice;

  /// No description provided for @noIdentityHint.
  ///
  /// In en, this message translates to:
  /// **'This Device has nowhere to keep its identity, so it runs in memory: it works, and after a restart it must discover other Devices and connect automatically again.'**
  String get noIdentityHint;

  /// No description provided for @factReceivedFiles.
  ///
  /// In en, this message translates to:
  /// **'Received files'**
  String get factReceivedFiles;

  /// No description provided for @noDefaultFolder.
  ///
  /// In en, this message translates to:
  /// **'no default folder'**
  String get noDefaultFolder;

  /// No description provided for @nothingWentWrong.
  ///
  /// In en, this message translates to:
  /// **'Nothing has gone wrong.'**
  String get nothingWentWrong;

  /// No description provided for @aboutDescription.
  ///
  /// In en, this message translates to:
  /// **'Zhuye Local Transfer moves text, files and clipboard entries between your own Devices over the local network. There is no server, no account and no cloud: every transfer stays inside this network. The only thing that reaches outside is a question to GitHub about the published version — once at startup, then on the frequency you choose in Settings — and it sends no content of any kind.'**
  String get aboutDescription;

  /// No description provided for @aboutVersion.
  ///
  /// In en, this message translates to:
  /// **'Version {version}'**
  String aboutVersion(String version);

  /// No description provided for @aboutCheckForUpdates.
  ///
  /// In en, this message translates to:
  /// **'Check for updates'**
  String get aboutCheckForUpdates;

  /// No description provided for @aboutChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get aboutChecking;

  /// No description provided for @aboutUpToDate.
  ///
  /// In en, this message translates to:
  /// **'This is the latest version.'**
  String get aboutUpToDate;

  /// No description provided for @aboutUpdateAvailable.
  ///
  /// In en, this message translates to:
  /// **'Version {version} is available.'**
  String aboutUpdateAvailable(String version);

  /// No description provided for @aboutUpdateNotes.
  ///
  /// In en, this message translates to:
  /// **'Release notes'**
  String get aboutUpdateNotes;

  /// No description provided for @aboutOpenDownload.
  ///
  /// In en, this message translates to:
  /// **'Open the download page'**
  String get aboutOpenDownload;

  /// No description provided for @aboutWebsite.
  ///
  /// In en, this message translates to:
  /// **'Website'**
  String get aboutWebsite;

  /// No description provided for @aboutOpenWebsite.
  ///
  /// In en, this message translates to:
  /// **'Open the website'**
  String get aboutOpenWebsite;

  /// No description provided for @aboutNoRelease.
  ///
  /// In en, this message translates to:
  /// **'No version has been published yet, so there is nothing to compare this build against.'**
  String get aboutNoRelease;

  /// No description provided for @aboutUnreachable.
  ///
  /// In en, this message translates to:
  /// **'The update server could not be reached. Check the network, or download the new version by hand.'**
  String get aboutUnreachable;

  /// No description provided for @aboutHowToUpgrade.
  ///
  /// In en, this message translates to:
  /// **'To upgrade: close the app, download the new zip, and unpack it over this folder. Nothing else is kept outside this folder except %APPDATA%\\LocalTransfer, which holds this Device\'s identity and must not be touched.'**
  String get aboutHowToUpgrade;

  /// No description provided for @aboutUpdate.
  ///
  /// In en, this message translates to:
  /// **'Update'**
  String get aboutUpdate;

  /// No description provided for @aboutUpdateDownloading.
  ///
  /// In en, this message translates to:
  /// **'Downloading'**
  String get aboutUpdateDownloading;

  /// No description provided for @aboutUpdateVerifying.
  ///
  /// In en, this message translates to:
  /// **'Checking what arrived…'**
  String get aboutUpdateVerifying;

  /// No description provided for @aboutUpdateStaging.
  ///
  /// In en, this message translates to:
  /// **'Unpacking…'**
  String get aboutUpdateStaging;

  /// No description provided for @aboutUpdateInstalling.
  ///
  /// In en, this message translates to:
  /// **'Opening the system installer…'**
  String get aboutUpdateInstalling;

  /// No description provided for @aboutUpdateFailedTitle.
  ///
  /// In en, this message translates to:
  /// **'The update was not completed'**
  String get aboutUpdateFailedTitle;

  /// No description provided for @aboutUpdateInstallHint.
  ///
  /// In en, this message translates to:
  /// **'Press Update: the package is fetched into the update folder beside this program, checked against the checksum the release published, and then the program closes, updates itself and reopens — the press was already the answer. When that cannot be done, the button beside it opens the page to download by hand.'**
  String get aboutUpdateInstallHint;

  /// No description provided for @aboutUpdateInstallHintAndroid.
  ///
  /// In en, this message translates to:
  /// **'Press Update: the APK is fetched into this app\'s private folder, checked against the checksum the release published, and then handed to the system installer. On the first install, Android may ask you to allow this app to install unknown apps.'**
  String get aboutUpdateInstallHintAndroid;

  /// No description provided for @aboutUpdateReady.
  ///
  /// In en, this message translates to:
  /// **'The update package is ready. Press Update again to install it — no new download.'**
  String get aboutUpdateReady;

  /// No description provided for @aboutUpdateReadyAndroid.
  ///
  /// In en, this message translates to:
  /// **'The APK is ready. Press Update again to open the system installer — no new download.'**
  String get aboutUpdateReadyAndroid;

  /// No description provided for @aboutHowToUpgradeAndroid.
  ///
  /// In en, this message translates to:
  /// **'To upgrade: press Update to fetch and check the APK, then hand it to Android\'s installer. The download page is still there if you prefer to install it by hand.'**
  String get aboutHowToUpgradeAndroid;

  /// No description provided for @updateFailureUnsupported.
  ///
  /// In en, this message translates to:
  /// **'This platform cannot replace itself. Download the new version by hand.'**
  String get updateFailureUnsupported;

  /// No description provided for @updateFailureNoAsset.
  ///
  /// In en, this message translates to:
  /// **'The release does not carry the file this copy needs. Download it by hand.'**
  String get updateFailureNoAsset;

  /// No description provided for @updateFailureNoDigest.
  ///
  /// In en, this message translates to:
  /// **'The release publishes no checksum for its file, so nothing can be checked before it is installed. Download it by hand.'**
  String get updateFailureNoDigest;

  /// No description provided for @updateFailureNotWritable.
  ///
  /// In en, this message translates to:
  /// **'The folder this app runs from cannot be written to. Download the new version by hand and unpack it over this folder.'**
  String get updateFailureNotWritable;

  /// No description provided for @updateFailureDownload.
  ///
  /// In en, this message translates to:
  /// **'The download did not finish. Check the network, then try again.'**
  String get updateFailureDownload;

  /// No description provided for @updateFailureChecksum.
  ///
  /// In en, this message translates to:
  /// **'What arrived is not what the release published, so it has been thrown away.'**
  String get updateFailureChecksum;

  /// No description provided for @updateFailureUnpack.
  ///
  /// In en, this message translates to:
  /// **'The download arrived but could not be unpacked. Try again, or download the new version by hand.'**
  String get updateFailureUnpack;

  /// No description provided for @updateFailureHandover.
  ///
  /// In en, this message translates to:
  /// **'A previous replacement did not finish. Download the new version by hand and unpack it over this folder.'**
  String get updateFailureHandover;

  /// No description provided for @updateFailurePermission.
  ///
  /// In en, this message translates to:
  /// **'This app is not yet allowed to install unknown apps. Allow it in Android Settings, then come back and press the button again.'**
  String get updateFailurePermission;

  /// No description provided for @updateFailureInstaller.
  ///
  /// In en, this message translates to:
  /// **'The system installer did not open. Try again, or open the download page and install the APK by hand.'**
  String get updateFailureInstaller;

  /// No description provided for @myCardTroubleshooting.
  ///
  /// In en, this message translates to:
  /// **'Troubleshooting'**
  String get myCardTroubleshooting;

  /// No description provided for @myCardTroubleshootingSummary.
  ///
  /// In en, this message translates to:
  /// **'Network diagnostics and common solutions'**
  String get myCardTroubleshootingSummary;

  /// No description provided for @shareByLinkEmpty.
  ///
  /// In en, this message translates to:
  /// **'No shared links yet. Click the button above to select files, or drop files here.'**
  String get shareByLinkEmpty;

  /// No description provided for @troubleshootingTitle.
  ///
  /// In en, this message translates to:
  /// **'Troubleshooting'**
  String get troubleshootingTitle;

  /// No description provided for @troubleshootingDiagnostics.
  ///
  /// In en, this message translates to:
  /// **'Diagnostics'**
  String get troubleshootingDiagnostics;

  /// No description provided for @troubleshootingNetworkCheck.
  ///
  /// In en, this message translates to:
  /// **'Network connection'**
  String get troubleshootingNetworkCheck;

  /// No description provided for @troubleshootingNetworkCheckDesc.
  ///
  /// In en, this message translates to:
  /// **'Check if your device is connected to the network'**
  String get troubleshootingNetworkCheckDesc;

  /// No description provided for @troubleshootingFirewallCheck.
  ///
  /// In en, this message translates to:
  /// **'Firewall settings'**
  String get troubleshootingFirewallCheck;

  /// No description provided for @troubleshootingFirewallCheckDesc.
  ///
  /// In en, this message translates to:
  /// **'Ensure the app is allowed through the firewall'**
  String get troubleshootingFirewallCheckDesc;

  /// No description provided for @troubleshootingPortCheck.
  ///
  /// In en, this message translates to:
  /// **'Port availability'**
  String get troubleshootingPortCheck;

  /// No description provided for @troubleshootingPortCheckDesc.
  ///
  /// In en, this message translates to:
  /// **'Verify required ports are not blocked'**
  String get troubleshootingPortCheckDesc;

  /// No description provided for @troubleshootingVpnCheck.
  ///
  /// In en, this message translates to:
  /// **'VPN interference'**
  String get troubleshootingVpnCheck;

  /// No description provided for @troubleshootingVpnCheckDesc.
  ///
  /// In en, this message translates to:
  /// **'Check if VPN is affecting local network discovery'**
  String get troubleshootingVpnCheckDesc;

  /// No description provided for @troubleshootingSolutions.
  ///
  /// In en, this message translates to:
  /// **'Common solutions'**
  String get troubleshootingSolutions;

  /// No description provided for @troubleshootingManualIp.
  ///
  /// In en, this message translates to:
  /// **'Manual IP connection'**
  String get troubleshootingManualIp;

  /// No description provided for @troubleshootingManualIpDesc.
  ///
  /// In en, this message translates to:
  /// **'Use the + button in the conversation list to manually enter an IP address'**
  String get troubleshootingManualIpDesc;

  /// No description provided for @troubleshootingFirewall.
  ///
  /// In en, this message translates to:
  /// **'Firewall configuration'**
  String get troubleshootingFirewall;

  /// No description provided for @troubleshootingFirewallDesc.
  ///
  /// In en, this message translates to:
  /// **'Allow the app in Windows Firewall settings'**
  String get troubleshootingFirewallDesc;

  /// No description provided for @troubleshootingRestart.
  ///
  /// In en, this message translates to:
  /// **'Restart the app'**
  String get troubleshootingRestart;

  /// No description provided for @troubleshootingRestartDesc.
  ///
  /// In en, this message translates to:
  /// **'Close and reopen the application'**
  String get troubleshootingRestartDesc;

  /// No description provided for @troubleshootingStatusOk.
  ///
  /// In en, this message translates to:
  /// **'OK'**
  String get troubleshootingStatusOk;

  /// No description provided for @troubleshootingStatusWarning.
  ///
  /// In en, this message translates to:
  /// **'Warning'**
  String get troubleshootingStatusWarning;

  /// No description provided for @troubleshootingStatusError.
  ///
  /// In en, this message translates to:
  /// **'Problem found'**
  String get troubleshootingStatusError;

  /// No description provided for @troubleshootingStatusUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Not applicable'**
  String get troubleshootingStatusUnsupported;

  /// No description provided for @troubleshootingChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get troubleshootingChecking;

  /// No description provided for @troubleshootingRecheck.
  ///
  /// In en, this message translates to:
  /// **'Re-check'**
  String get troubleshootingRecheck;

  /// No description provided for @troubleshootingNetworkOk.
  ///
  /// In en, this message translates to:
  /// **'{count} network interfaces available'**
  String troubleshootingNetworkOk(int count);

  /// No description provided for @troubleshootingNetworkNone.
  ///
  /// In en, this message translates to:
  /// **'No usable network interface'**
  String get troubleshootingNetworkNone;

  /// No description provided for @troubleshootingPortListening.
  ///
  /// In en, this message translates to:
  /// **'Session {session} · Pairing {pairing} · Discovery UDP {discovery} · Link TCP {link}'**
  String troubleshootingPortListening(
    String session,
    String pairing,
    String discovery,
    String link,
  );

  /// No description provided for @troubleshootingPortFallbackNote.
  ///
  /// In en, this message translates to:
  /// **'A fallback port still works through Discovery; a direct dial on the well-known port will not.'**
  String get troubleshootingPortFallbackNote;

  /// No description provided for @troubleshootingLinkPortFallback.
  ///
  /// In en, this message translates to:
  /// **'Link shares are on fallback TCP {port}; make sure the firewall allows it.'**
  String troubleshootingLinkPortFallback(String port);

  /// No description provided for @troubleshootingLinkPortIdle.
  ///
  /// In en, this message translates to:
  /// **'Link sharing has not started yet; the next share will try TCP {port}.'**
  String troubleshootingLinkPortIdle(String port);

  /// No description provided for @troubleshootingFirewallOpen.
  ///
  /// In en, this message translates to:
  /// **'Inbound rules allow this app on the required ports'**
  String get troubleshootingFirewallOpen;

  /// No description provided for @troubleshootingFirewallBlocked.
  ///
  /// In en, this message translates to:
  /// **'No inbound allow rule covers: {missing}'**
  String troubleshootingFirewallBlocked(String missing);

  /// No description provided for @troubleshootingFirewallUnknown.
  ///
  /// In en, this message translates to:
  /// **'Could not determine the firewall state'**
  String get troubleshootingFirewallUnknown;

  /// No description provided for @troubleshootingFirewallUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Only applies on Windows'**
  String get troubleshootingFirewallUnsupported;

  /// No description provided for @troubleshootingOpenFirewallPorts.
  ///
  /// In en, this message translates to:
  /// **'Open firewall ports'**
  String get troubleshootingOpenFirewallPorts;

  /// No description provided for @troubleshootingFirewallNotNeeded.
  ///
  /// In en, this message translates to:
  /// **'The required ports are not blocked'**
  String get troubleshootingFirewallNotNeeded;

  /// No description provided for @troubleshootingOpeningFirewall.
  ///
  /// In en, this message translates to:
  /// **'Waiting for administrator consent…'**
  String get troubleshootingOpeningFirewall;

  /// No description provided for @troubleshootingFirewallOpened.
  ///
  /// In en, this message translates to:
  /// **'Firewall rules added'**
  String get troubleshootingFirewallOpened;

  /// No description provided for @troubleshootingFirewallCancelled.
  ///
  /// In en, this message translates to:
  /// **'Cancelled'**
  String get troubleshootingFirewallCancelled;

  /// No description provided for @troubleshootingFirewallFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not add the rules — allow the ports manually'**
  String get troubleshootingFirewallFailed;

  /// No description provided for @firewallOfferTitle.
  ///
  /// In en, this message translates to:
  /// **'Windows Firewall is blocking connections'**
  String get firewallOfferTitle;

  /// No description provided for @firewallOfferBody.
  ///
  /// In en, this message translates to:
  /// **'No inbound allow rule covers: {missing}. Other devices will not be able to discover or reach this PC. Open the ports now? (One administrator consent is required.)'**
  String firewallOfferBody(String missing);

  /// No description provided for @firewallOfferAllow.
  ///
  /// In en, this message translates to:
  /// **'Allow incoming connections'**
  String get firewallOfferAllow;

  /// No description provided for @firewallOfferLater.
  ///
  /// In en, this message translates to:
  /// **'Not now'**
  String get firewallOfferLater;

  /// No description provided for @troubleshootingVpnNone.
  ///
  /// In en, this message translates to:
  /// **'No VPN or tunnel adapter detected'**
  String get troubleshootingVpnNone;

  /// No description provided for @troubleshootingVpnFound.
  ///
  /// In en, this message translates to:
  /// **'Possible VPN or tunnel adapters: {names}'**
  String troubleshootingVpnFound(String names);

  /// No description provided for @railUpdate.
  ///
  /// In en, this message translates to:
  /// **'Update'**
  String get railUpdate;

  /// No description provided for @railUpdateRunning.
  ///
  /// In en, this message translates to:
  /// **'Updating'**
  String get railUpdateRunning;

  /// No description provided for @railUpdatePercent.
  ///
  /// In en, this message translates to:
  /// **'{percent}%'**
  String railUpdatePercent(int percent);

  /// No description provided for @aliasHelper.
  ///
  /// In en, this message translates to:
  /// **'What other Devices show for this one'**
  String get aliasHelper;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @close.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get close;

  /// No description provided for @save.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get save;

  /// No description provided for @manualAddressTitle.
  ///
  /// In en, this message translates to:
  /// **'Reach a Device by address'**
  String get manualAddressTitle;

  /// No description provided for @fieldAddress.
  ///
  /// In en, this message translates to:
  /// **'Address'**
  String get fieldAddress;

  /// No description provided for @addressHelper.
  ///
  /// In en, this message translates to:
  /// **'For a Device Discovery cannot find'**
  String get addressHelper;

  /// No description provided for @fieldPort.
  ///
  /// In en, this message translates to:
  /// **'Port'**
  String get fieldPort;

  /// No description provided for @portIsANumber.
  ///
  /// In en, this message translates to:
  /// **'A port is a number.'**
  String get portIsANumber;

  /// No description provided for @manualAddressNote.
  ///
  /// In en, this message translates to:
  /// **'Nothing is known about this Device beforehand, so the Session is what proves it belongs in your Owner Group. A Device in a different group is refused.'**
  String get manualAddressNote;

  /// No description provided for @connectByAddress.
  ///
  /// In en, this message translates to:
  /// **'Connect by IP'**
  String get connectByAddress;

  /// No description provided for @connectByAddressTitle.
  ///
  /// In en, this message translates to:
  /// **'Connect by IP'**
  String get connectByAddressTitle;

  /// No description provided for @fieldIpAddress.
  ///
  /// In en, this message translates to:
  /// **'IP address'**
  String get fieldIpAddress;

  /// No description provided for @connectByAddressNote.
  ///
  /// In en, this message translates to:
  /// **'The address is probed first. A Device already in this group connects directly; any other Device is paired automatically before the Session opens.'**
  String get connectByAddressNote;

  /// No description provided for @openConversation.
  ///
  /// In en, this message translates to:
  /// **'Open conversation'**
  String get openConversation;

  /// No description provided for @conversationEmpty.
  ///
  /// In en, this message translates to:
  /// **'Nothing has been sent or received here yet. Text and images arrive straight away; a file waits for the other Device to accept it.'**
  String get conversationEmpty;

  /// No description provided for @messageHint.
  ///
  /// In en, this message translates to:
  /// **'Type a message'**
  String get messageHint;

  /// No description provided for @send.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get send;

  /// No description provided for @removeAttachment.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get removeAttachment;

  /// No description provided for @conversationListEmpty.
  ///
  /// In en, this message translates to:
  /// **'No conversations yet. A nearby Device running this app connects automatically and appears here when discovered.'**
  String get conversationListEmpty;

  /// No description provided for @searchConversations.
  ///
  /// In en, this message translates to:
  /// **'Search conversation content'**
  String get searchConversations;

  /// No description provided for @conversationSearchEmpty.
  ///
  /// In en, this message translates to:
  /// **'No conversation or message matches that search.'**
  String get conversationSearchEmpty;

  /// No description provided for @clearSearch.
  ///
  /// In en, this message translates to:
  /// **'Clear search'**
  String get clearSearch;

  /// No description provided for @clearConversation.
  ///
  /// In en, this message translates to:
  /// **'Clear chat history'**
  String get clearConversation;

  /// No description provided for @clearConversationConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Clear chat history?'**
  String get clearConversationConfirmTitle;

  /// No description provided for @clearConversationConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'The text, files and images in this conversation will be deleted from this device. This cannot be undone. Clipboard history is not affected.'**
  String get clearConversationConfirmBody;

  /// No description provided for @clearConversationConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get clearConversationConfirmAction;

  /// No description provided for @deleteConversation.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get deleteConversation;

  /// No description provided for @deleteConversationConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete conversation?'**
  String get deleteConversationConfirmTitle;

  /// No description provided for @deleteConversationConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'This forgets the Device and its pairing permissions, closes the connection and clears chat and clipboard history plus unsent drafts. Files you sent or received are kept, and the current system clipboard content stays. This cannot be undone.'**
  String get deleteConversationConfirmBody;

  /// No description provided for @editRemark.
  ///
  /// In en, this message translates to:
  /// **'Edit remark'**
  String get editRemark;

  /// No description provided for @remarkFieldLabel.
  ///
  /// In en, this message translates to:
  /// **'Remark'**
  String get remarkFieldLabel;

  /// No description provided for @remarkHelper.
  ///
  /// In en, this message translates to:
  /// **'Shown on this Device instead of the announced name or address. The other Device never sees it. Leave empty to clear.'**
  String get remarkHelper;

  /// No description provided for @conversationPickOne.
  ///
  /// In en, this message translates to:
  /// **'Pick a conversation on the left, or wait for a nearby Device to connect automatically.'**
  String get conversationPickOne;

  /// The unread count a conversation row prefixes its last message with. Bracketed rather than a bare number so that a preview beginning with digits cannot be read as a count.
  ///
  /// In en, this message translates to:
  /// **'[{count}]'**
  String conversationUnread(int count);

  /// No description provided for @sendFileTitle.
  ///
  /// In en, this message translates to:
  /// **'Send a file to {peer}'**
  String sendFileTitle(String peer);

  /// No description provided for @fieldPath.
  ///
  /// In en, this message translates to:
  /// **'Path'**
  String get fieldPath;

  /// No description provided for @pathHelper.
  ///
  /// In en, this message translates to:
  /// **'Copy a path, or type one'**
  String get pathHelper;

  /// No description provided for @noFileBrowserNote.
  ///
  /// In en, this message translates to:
  /// **'This build has no file browser: it ships no plugins, and a native dialog for each platform is its own change. A path is what it takes for now.'**
  String get noFileBrowserNote;

  /// No description provided for @noSuchFile.
  ///
  /// In en, this message translates to:
  /// **'There is no file at \"{path}\".'**
  String noSuchFile(String path);

  /// No description provided for @fieldFolder.
  ///
  /// In en, this message translates to:
  /// **'Folder'**
  String get fieldFolder;

  /// No description provided for @folderHelper.
  ///
  /// In en, this message translates to:
  /// **'Created if it does not exist'**
  String get folderHelper;

  /// No description provided for @folderRequired.
  ///
  /// In en, this message translates to:
  /// **'A folder is needed: a name from the peer must not be allowed to choose one.'**
  String get folderRequired;

  /// No description provided for @folderNote.
  ///
  /// In en, this message translates to:
  /// **'A name that arrives with the Transfer is untrusted: it can name a file inside this folder and nothing else.'**
  String get folderNote;

  /// No description provided for @acceptIntoFolder.
  ///
  /// In en, this message translates to:
  /// **'Accept into this folder'**
  String get acceptIntoFolder;

  /// No description provided for @browseFolder.
  ///
  /// In en, this message translates to:
  /// **'Choose a folder…'**
  String get browseFolder;

  /// No description provided for @changeIncomingFolder.
  ///
  /// In en, this message translates to:
  /// **'Change…'**
  String get changeIncomingFolder;

  /// No description provided for @incomingFolderHint.
  ///
  /// In en, this message translates to:
  /// **'Received files are saved here by default. You can still pick another folder for each one.'**
  String get incomingFolderHint;

  /// No description provided for @incomingFolderUnset.
  ///
  /// In en, this message translates to:
  /// **'You are asked where to save each file as it arrives.'**
  String get incomingFolderUnset;

  /// No description provided for @folderNotSaved.
  ///
  /// In en, this message translates to:
  /// **'Not saved — press Enter, or click away, to keep this folder.'**
  String get folderNotSaved;

  /// No description provided for @myPageTitle.
  ///
  /// In en, this message translates to:
  /// **'My'**
  String get myPageTitle;

  /// No description provided for @myCardDevices.
  ///
  /// In en, this message translates to:
  /// **'Devices'**
  String get myCardDevices;

  /// No description provided for @myCardDevicesSummary.
  ///
  /// In en, this message translates to:
  /// **'Known devices: {count}'**
  String myCardDevicesSummary(int count);

  /// No description provided for @myCardClipboard.
  ///
  /// In en, this message translates to:
  /// **'Clipboard'**
  String get myCardClipboard;

  /// No description provided for @myCardClipboardSummary.
  ///
  /// In en, this message translates to:
  /// **'Sync enabled'**
  String get myCardClipboardSummary;

  /// No description provided for @myCardClipboardSummaryDisabled.
  ///
  /// In en, this message translates to:
  /// **'Sync disabled'**
  String get myCardClipboardSummaryDisabled;

  /// No description provided for @myCardScreenshot.
  ///
  /// In en, this message translates to:
  /// **'Screenshot'**
  String get myCardScreenshot;

  /// No description provided for @myCardScreenshotSummaryEnabled.
  ///
  /// In en, this message translates to:
  /// **'On · global hotkey active'**
  String get myCardScreenshotSummaryEnabled;

  /// No description provided for @myCardScreenshotSummaryDisabled.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get myCardScreenshotSummaryDisabled;

  /// No description provided for @screenshotHotkeyUnavailable.
  ///
  /// In en, this message translates to:
  /// **'That shortcut is unavailable or already taken'**
  String get screenshotHotkeyUnavailable;

  /// No description provided for @myCardSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get myCardSettings;

  /// No description provided for @myCardSettingsSummary.
  ///
  /// In en, this message translates to:
  /// **'Receive folder configured'**
  String get myCardSettingsSummary;

  /// No description provided for @myCardSettingsSummaryUnset.
  ///
  /// In en, this message translates to:
  /// **'Receive folder not set'**
  String get myCardSettingsSummaryUnset;

  /// No description provided for @myCardAbout.
  ///
  /// In en, this message translates to:
  /// **'About'**
  String get myCardAbout;

  /// No description provided for @myCardAboutSummary.
  ///
  /// In en, this message translates to:
  /// **'Version {version}'**
  String myCardAboutSummary(String version);

  /// No description provided for @myCardAboutSummaryUpdate.
  ///
  /// In en, this message translates to:
  /// **'Version {version} · Update available'**
  String myCardAboutSummaryUpdate(String version);

  /// No description provided for @myCardFeedback.
  ///
  /// In en, this message translates to:
  /// **'Feedback or suggestions'**
  String get myCardFeedback;

  /// No description provided for @myCardFeedbackSummary.
  ///
  /// In en, this message translates to:
  /// **'QQ group'**
  String get myCardFeedbackSummary;

  /// No description provided for @myViewDetails.
  ///
  /// In en, this message translates to:
  /// **'View details'**
  String get myViewDetails;

  /// No description provided for @myCardDevTools.
  ///
  /// In en, this message translates to:
  /// **'Developer toolbox'**
  String get myCardDevTools;

  /// No description provided for @myCardDevToolsSummary.
  ///
  /// In en, this message translates to:
  /// **'Codecs, hashes, timestamps and other utilities'**
  String get myCardDevToolsSummary;

  /// No description provided for @devtoolsTitle.
  ///
  /// In en, this message translates to:
  /// **'Developer toolbox'**
  String get devtoolsTitle;

  /// No description provided for @devtoolsInput.
  ///
  /// In en, this message translates to:
  /// **'Input'**
  String get devtoolsInput;

  /// No description provided for @devtoolsOutput.
  ///
  /// In en, this message translates to:
  /// **'Output'**
  String get devtoolsOutput;

  /// No description provided for @devtoolsOutputEmpty.
  ///
  /// In en, this message translates to:
  /// **'Output appears here'**
  String get devtoolsOutputEmpty;

  /// No description provided for @devtoolsCopied.
  ///
  /// In en, this message translates to:
  /// **'Copied'**
  String get devtoolsCopied;

  /// No description provided for @devtoolsEncode.
  ///
  /// In en, this message translates to:
  /// **'Encode'**
  String get devtoolsEncode;

  /// No description provided for @devtoolsDecode.
  ///
  /// In en, this message translates to:
  /// **'Decode'**
  String get devtoolsDecode;

  /// No description provided for @devtoolsFormat.
  ///
  /// In en, this message translates to:
  /// **'Format'**
  String get devtoolsFormat;

  /// No description provided for @devtoolsMinify.
  ///
  /// In en, this message translates to:
  /// **'Minify'**
  String get devtoolsMinify;

  /// No description provided for @devtoolsGenerate.
  ///
  /// In en, this message translates to:
  /// **'Generate'**
  String get devtoolsGenerate;

  /// No description provided for @devtoolsToolBase64.
  ///
  /// In en, this message translates to:
  /// **'Base64'**
  String get devtoolsToolBase64;

  /// No description provided for @devtoolsToolUrl.
  ///
  /// In en, this message translates to:
  /// **'URL codec'**
  String get devtoolsToolUrl;

  /// No description provided for @devtoolsToolJson.
  ///
  /// In en, this message translates to:
  /// **'JSON'**
  String get devtoolsToolJson;

  /// No description provided for @devtoolsToolXml.
  ///
  /// In en, this message translates to:
  /// **'XML'**
  String get devtoolsToolXml;

  /// No description provided for @devtoolsToolHash.
  ///
  /// In en, this message translates to:
  /// **'Hash'**
  String get devtoolsToolHash;

  /// No description provided for @devtoolsToolUuid.
  ///
  /// In en, this message translates to:
  /// **'UUID'**
  String get devtoolsToolUuid;

  /// No description provided for @devtoolsToolTimestamp.
  ///
  /// In en, this message translates to:
  /// **'Timestamp'**
  String get devtoolsToolTimestamp;

  /// No description provided for @devtoolsToolCron.
  ///
  /// In en, this message translates to:
  /// **'Cron'**
  String get devtoolsToolCron;

  /// No description provided for @devtoolsToolColor.
  ///
  /// In en, this message translates to:
  /// **'Color'**
  String get devtoolsToolColor;

  /// No description provided for @devtoolsToolWordCount.
  ///
  /// In en, this message translates to:
  /// **'Word count'**
  String get devtoolsToolWordCount;

  /// No description provided for @devtoolsToolPassword.
  ///
  /// In en, this message translates to:
  /// **'Password'**
  String get devtoolsToolPassword;

  /// No description provided for @devtoolsToolRegex.
  ///
  /// In en, this message translates to:
  /// **'Regex'**
  String get devtoolsToolRegex;

  /// No description provided for @devtoolsToolDiff.
  ///
  /// In en, this message translates to:
  /// **'Diff'**
  String get devtoolsToolDiff;

  /// No description provided for @devtoolsToolQr.
  ///
  /// In en, this message translates to:
  /// **'QR code'**
  String get devtoolsToolQr;

  /// No description provided for @devtoolsToolHttp.
  ///
  /// In en, this message translates to:
  /// **'HTTP'**
  String get devtoolsToolHttp;

  /// No description provided for @devtoolsTimestampHint.
  ///
  /// In en, this message translates to:
  /// **'Unix timestamp or ISO 8601 time'**
  String get devtoolsTimestampHint;

  /// No description provided for @devtoolsTimestampUnixSeconds.
  ///
  /// In en, this message translates to:
  /// **'Unix seconds'**
  String get devtoolsTimestampUnixSeconds;

  /// No description provided for @devtoolsTimestampUnixMillis.
  ///
  /// In en, this message translates to:
  /// **'Unix milliseconds'**
  String get devtoolsTimestampUnixMillis;

  /// No description provided for @devtoolsTimestampIsoUtc.
  ///
  /// In en, this message translates to:
  /// **'ISO 8601 (UTC)'**
  String get devtoolsTimestampIsoUtc;

  /// No description provided for @devtoolsTimestampIsoLocal.
  ///
  /// In en, this message translates to:
  /// **'Local time'**
  String get devtoolsTimestampIsoLocal;

  /// No description provided for @devtoolsColorHint.
  ///
  /// In en, this message translates to:
  /// **'#RGB, #RRGGBB or rgb(r, g, b)'**
  String get devtoolsColorHint;

  /// No description provided for @devtoolsColorHex.
  ///
  /// In en, this message translates to:
  /// **'HEX'**
  String get devtoolsColorHex;

  /// No description provided for @devtoolsColorRgb.
  ///
  /// In en, this message translates to:
  /// **'RGB'**
  String get devtoolsColorRgb;

  /// No description provided for @devtoolsColorHsl.
  ///
  /// In en, this message translates to:
  /// **'HSL'**
  String get devtoolsColorHsl;

  /// No description provided for @devtoolsPasswordLength.
  ///
  /// In en, this message translates to:
  /// **'Length'**
  String get devtoolsPasswordLength;

  /// No description provided for @devtoolsPasswordUpper.
  ///
  /// In en, this message translates to:
  /// **'Uppercase'**
  String get devtoolsPasswordUpper;

  /// No description provided for @devtoolsPasswordLower.
  ///
  /// In en, this message translates to:
  /// **'Lowercase'**
  String get devtoolsPasswordLower;

  /// No description provided for @devtoolsPasswordDigits.
  ///
  /// In en, this message translates to:
  /// **'Digits'**
  String get devtoolsPasswordDigits;

  /// No description provided for @devtoolsPasswordSymbols.
  ///
  /// In en, this message translates to:
  /// **'Symbols'**
  String get devtoolsPasswordSymbols;

  /// No description provided for @devtoolsPasswordGenerate.
  ///
  /// In en, this message translates to:
  /// **'Generate'**
  String get devtoolsPasswordGenerate;

  /// No description provided for @devtoolsRegexPattern.
  ///
  /// In en, this message translates to:
  /// **'Pattern'**
  String get devtoolsRegexPattern;

  /// No description provided for @devtoolsRegexTestText.
  ///
  /// In en, this message translates to:
  /// **'Text to test'**
  String get devtoolsRegexTestText;

  /// No description provided for @devtoolsRegexCaseSensitive.
  ///
  /// In en, this message translates to:
  /// **'Case sensitive'**
  String get devtoolsRegexCaseSensitive;

  /// No description provided for @devtoolsRegexMultiLine.
  ///
  /// In en, this message translates to:
  /// **'Multi-line'**
  String get devtoolsRegexMultiLine;

  /// No description provided for @devtoolsRegexDotAll.
  ///
  /// In en, this message translates to:
  /// **'Dot matches newline'**
  String get devtoolsRegexDotAll;

  /// No description provided for @devtoolsRegexUnicode.
  ///
  /// In en, this message translates to:
  /// **'Unicode'**
  String get devtoolsRegexUnicode;

  /// No description provided for @devtoolsRegexMatchCount.
  ///
  /// In en, this message translates to:
  /// **'{count} matches'**
  String devtoolsRegexMatchCount(int count);

  /// No description provided for @devtoolsRegexNoMatches.
  ///
  /// In en, this message translates to:
  /// **'No matches'**
  String get devtoolsRegexNoMatches;

  /// No description provided for @devtoolsStatsCharacters.
  ///
  /// In en, this message translates to:
  /// **'Characters'**
  String get devtoolsStatsCharacters;

  /// No description provided for @devtoolsStatsNoWhitespace.
  ///
  /// In en, this message translates to:
  /// **'Characters (no spaces)'**
  String get devtoolsStatsNoWhitespace;

  /// No description provided for @devtoolsStatsWords.
  ///
  /// In en, this message translates to:
  /// **'Words'**
  String get devtoolsStatsWords;

  /// No description provided for @devtoolsStatsLines.
  ///
  /// In en, this message translates to:
  /// **'Lines'**
  String get devtoolsStatsLines;

  /// No description provided for @devtoolsStatsBytes.
  ///
  /// In en, this message translates to:
  /// **'Bytes (UTF-8)'**
  String get devtoolsStatsBytes;

  /// No description provided for @devtoolsQrHint.
  ///
  /// In en, this message translates to:
  /// **'Scan with a phone camera to open'**
  String get devtoolsQrHint;

  /// No description provided for @devtoolsQrTooLong.
  ///
  /// In en, this message translates to:
  /// **'Too long for a QR code — shorten the text'**
  String get devtoolsQrTooLong;

  /// No description provided for @devtoolsRegexTimedOut.
  ///
  /// In en, this message translates to:
  /// **'The pattern took too long — try a simpler one'**
  String get devtoolsRegexTimedOut;

  /// No description provided for @devtoolsRegexTruncated.
  ///
  /// In en, this message translates to:
  /// **'Only the first {kept} of {total} matches are kept — the copy button carries exactly these'**
  String devtoolsRegexTruncated(int kept, int total);

  /// No description provided for @devtoolsCopyFailed.
  ///
  /// In en, this message translates to:
  /// **'Copy failed'**
  String get devtoolsCopyFailed;

  /// No description provided for @devtoolsOutputTruncated.
  ///
  /// In en, this message translates to:
  /// **'Output truncated for display — copy for the full text'**
  String get devtoolsOutputTruncated;

  /// No description provided for @devtoolsErrorNotBase64.
  ///
  /// In en, this message translates to:
  /// **'Not valid Base64'**
  String get devtoolsErrorNotBase64;

  /// No description provided for @devtoolsErrorBadUrlEncoding.
  ///
  /// In en, this message translates to:
  /// **'Not valid URL encoding'**
  String get devtoolsErrorBadUrlEncoding;

  /// No description provided for @devtoolsErrorNotJson.
  ///
  /// In en, this message translates to:
  /// **'Not valid JSON'**
  String get devtoolsErrorNotJson;

  /// No description provided for @devtoolsErrorJsonTooComplex.
  ///
  /// In en, this message translates to:
  /// **'Valid JSON, but nested too deeply for this tool'**
  String get devtoolsErrorJsonTooComplex;

  /// No description provided for @devtoolsErrorBadPattern.
  ///
  /// In en, this message translates to:
  /// **'Invalid regular expression'**
  String get devtoolsErrorBadPattern;

  /// No description provided for @devtoolsErrorPasswordOptions.
  ///
  /// In en, this message translates to:
  /// **'These options cannot produce a password'**
  String get devtoolsErrorPasswordOptions;

  /// No description provided for @devtoolsErrorTimestamp.
  ///
  /// In en, this message translates to:
  /// **'Not a recognizable timestamp'**
  String get devtoolsErrorTimestamp;

  /// No description provided for @devtoolsErrorColor.
  ///
  /// In en, this message translates to:
  /// **'Not a recognizable colour'**
  String get devtoolsErrorColor;

  /// No description provided for @back.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get back;

  /// No description provided for @devtoolsQrSaved.
  ///
  /// In en, this message translates to:
  /// **'QR code saved'**
  String get devtoolsQrSaved;

  /// No description provided for @devtoolsQrSaveFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not save the QR code'**
  String get devtoolsQrSaveFailed;

  /// No description provided for @devtoolsErrorNotXml.
  ///
  /// In en, this message translates to:
  /// **'Not valid XML'**
  String get devtoolsErrorNotXml;

  /// No description provided for @devtoolsErrorXmlTooComplex.
  ///
  /// In en, this message translates to:
  /// **'Valid XML, but nested too deeply for this tool'**
  String get devtoolsErrorXmlTooComplex;

  /// No description provided for @devtoolsErrorBadCron.
  ///
  /// In en, this message translates to:
  /// **'Not a valid cron expression'**
  String get devtoolsErrorBadCron;

  /// No description provided for @devtoolsErrorDiffTooLarge.
  ///
  /// In en, this message translates to:
  /// **'Too much text to diff — each side is limited to 1500 lines'**
  String get devtoolsErrorDiffTooLarge;

  /// No description provided for @devtoolsErrorHttpFailed.
  ///
  /// In en, this message translates to:
  /// **'Request failed: {detail}'**
  String devtoolsErrorHttpFailed(String detail);

  /// No description provided for @devtoolsDiffBefore.
  ///
  /// In en, this message translates to:
  /// **'Before'**
  String get devtoolsDiffBefore;

  /// No description provided for @devtoolsDiffAfter.
  ///
  /// In en, this message translates to:
  /// **'After'**
  String get devtoolsDiffAfter;

  /// No description provided for @devtoolsCronExpression.
  ///
  /// In en, this message translates to:
  /// **'Cron expression'**
  String get devtoolsCronExpression;

  /// No description provided for @devtoolsCronNextRun.
  ///
  /// In en, this message translates to:
  /// **'Next run'**
  String get devtoolsCronNextRun;

  /// No description provided for @devtoolsCronNoRuns.
  ///
  /// In en, this message translates to:
  /// **'No runs in the next 10 years'**
  String get devtoolsCronNoRuns;

  /// No description provided for @devtoolsHttpUrl.
  ///
  /// In en, this message translates to:
  /// **'URL'**
  String get devtoolsHttpUrl;

  /// No description provided for @devtoolsHttpHeaders.
  ///
  /// In en, this message translates to:
  /// **'Headers — one per line, Name: value'**
  String get devtoolsHttpHeaders;

  /// No description provided for @devtoolsHttpBody.
  ///
  /// In en, this message translates to:
  /// **'Body'**
  String get devtoolsHttpBody;

  /// No description provided for @devtoolsHttpSend.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get devtoolsHttpSend;

  /// No description provided for @devtoolsHttpSending.
  ///
  /// In en, this message translates to:
  /// **'Sending…'**
  String get devtoolsHttpSending;

  /// No description provided for @devtoolsHttpTruncated.
  ///
  /// In en, this message translates to:
  /// **'response truncated at 5 MB'**
  String get devtoolsHttpTruncated;

  /// No description provided for @devtoolsHttpHeadersTruncated.
  ///
  /// In en, this message translates to:
  /// **'response headers truncated — only the first are shown'**
  String get devtoolsHttpHeadersTruncated;

  /// No description provided for @devtoolsHttpCharsetFallback.
  ///
  /// In en, this message translates to:
  /// **'response declared a charset this tool cannot decode — body shown as UTF-8, characters may look wrong'**
  String get devtoolsHttpCharsetFallback;

  /// No description provided for @devtoolsHttpResponse.
  ///
  /// In en, this message translates to:
  /// **'Response'**
  String get devtoolsHttpResponse;

  /// No description provided for @devtoolsHttpCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get devtoolsHttpCancel;

  /// No description provided for @devtoolsCopyAll.
  ///
  /// In en, this message translates to:
  /// **'Copy all'**
  String get devtoolsCopyAll;

  /// No description provided for @settingsBubbles.
  ///
  /// In en, this message translates to:
  /// **'Message bubbles'**
  String get settingsBubbles;

  /// No description provided for @bubbleSkinMine.
  ///
  /// In en, this message translates to:
  /// **'Bubbles I send'**
  String get bubbleSkinMine;

  /// No description provided for @bubbleSkinTheirs.
  ///
  /// In en, this message translates to:
  /// **'Bubbles I receive'**
  String get bubbleSkinTheirs;

  /// No description provided for @bubbleSkinCurrentDefault.
  ///
  /// In en, this message translates to:
  /// **'Theme colours'**
  String get bubbleSkinCurrentDefault;

  /// No description provided for @bubbleSkinPickerTitle.
  ///
  /// In en, this message translates to:
  /// **'Bubble skin'**
  String get bubbleSkinPickerTitle;

  /// No description provided for @bubbleSkinSampleMessage.
  ///
  /// In en, this message translates to:
  /// **'This is what a message looks like'**
  String get bubbleSkinSampleMessage;

  /// No description provided for @bubbleSkinSectionDefault.
  ///
  /// In en, this message translates to:
  /// **'Default'**
  String get bubbleSkinSectionDefault;

  /// No description provided for @bubbleSkinSectionGradients.
  ///
  /// In en, this message translates to:
  /// **'Gradients'**
  String get bubbleSkinSectionGradients;

  /// No description provided for @bubbleSkinSectionPictures.
  ///
  /// In en, this message translates to:
  /// **'Bundled pictures'**
  String get bubbleSkinSectionPictures;

  /// No description provided for @bubbleSkinCustomGradient.
  ///
  /// In en, this message translates to:
  /// **'Custom gradient'**
  String get bubbleSkinCustomGradient;

  /// No description provided for @bubbleSkinChoosePicture.
  ///
  /// In en, this message translates to:
  /// **'Choose a picture…'**
  String get bubbleSkinChoosePicture;

  /// No description provided for @bubbleSkinInkDark.
  ///
  /// In en, this message translates to:
  /// **'Dark text'**
  String get bubbleSkinInkDark;

  /// No description provided for @bubbleSkinInkLight.
  ///
  /// In en, this message translates to:
  /// **'Light text'**
  String get bubbleSkinInkLight;

  /// No description provided for @bubbleSkinScrimNone.
  ///
  /// In en, this message translates to:
  /// **'No dimming'**
  String get bubbleSkinScrimNone;

  /// No description provided for @bubbleSkinScrimLight.
  ///
  /// In en, this message translates to:
  /// **'Light dimming'**
  String get bubbleSkinScrimLight;

  /// No description provided for @bubbleSkinScrimHeavy.
  ///
  /// In en, this message translates to:
  /// **'Heavy dimming'**
  String get bubbleSkinScrimHeavy;

  /// No description provided for @bubbleSkinDirectionHorizontal.
  ///
  /// In en, this message translates to:
  /// **'Horizontal'**
  String get bubbleSkinDirectionHorizontal;

  /// No description provided for @bubbleSkinDirectionVertical.
  ///
  /// In en, this message translates to:
  /// **'Vertical'**
  String get bubbleSkinDirectionVertical;

  /// No description provided for @bubbleSkinDirectionDiagonal.
  ///
  /// In en, this message translates to:
  /// **'Diagonal'**
  String get bubbleSkinDirectionDiagonal;

  /// No description provided for @bubbleSkinAddColour.
  ///
  /// In en, this message translates to:
  /// **'Add colour'**
  String get bubbleSkinAddColour;

  /// No description provided for @bubbleSkinRemoveColour.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get bubbleSkinRemoveColour;

  /// No description provided for @bubbleSkinUseThis.
  ///
  /// In en, this message translates to:
  /// **'Use this skin'**
  String get bubbleSkinUseThis;

  /// No description provided for @bubbleSkinDone.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get bubbleSkinDone;

  /// No description provided for @bubbleSkinCustomLabel.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get bubbleSkinCustomLabel;

  /// No description provided for @bubbleSkinBadFormat.
  ///
  /// In en, this message translates to:
  /// **'That file cannot be a bubble picture — use PNG, JPG, WebP or BMP.'**
  String get bubbleSkinBadFormat;

  /// No description provided for @bubbleSkinImportFailed.
  ///
  /// In en, this message translates to:
  /// **'The picture could not be copied into the app\'s folder, so it was not saved.'**
  String get bubbleSkinImportFailed;

  /// No description provided for @bubbleSkinImageUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Picture unavailable'**
  String get bubbleSkinImageUnavailable;

  /// No description provided for @bubbleSkinImageRules.
  ///
  /// In en, this message translates to:
  /// **'The picture is cropped to fill the bubble, so keep the important part near the centre and leave margin around the edges — a bubble is short for a short message and tall for a long one. A width of 512 pixels or more keeps it sharp; anything over about 2 MB gains nothing. Busy backgrounds make the text hard to read — use the dimming options to keep it legible. PNG, JPG, WebP and BMP work; GIF does not. The app keeps its own copy, so moving or deleting the original changes nothing.'**
  String get bubbleSkinImageRules;

  /// No description provided for @bubbleSkinPresetBamboo.
  ///
  /// In en, this message translates to:
  /// **'Bamboo'**
  String get bubbleSkinPresetBamboo;

  /// No description provided for @bubbleSkinPresetAurora.
  ///
  /// In en, this message translates to:
  /// **'Morning mist'**
  String get bubbleSkinPresetAurora;

  /// No description provided for @bubbleSkinPresetSakura.
  ///
  /// In en, this message translates to:
  /// **'Sakura'**
  String get bubbleSkinPresetSakura;

  /// No description provided for @bubbleSkinPresetHoney.
  ///
  /// In en, this message translates to:
  /// **'Honey'**
  String get bubbleSkinPresetHoney;

  /// No description provided for @bubbleSkinPresetMeadow.
  ///
  /// In en, this message translates to:
  /// **'Meadow'**
  String get bubbleSkinPresetMeadow;

  /// No description provided for @bubbleSkinPresetDusk.
  ///
  /// In en, this message translates to:
  /// **'Dusk'**
  String get bubbleSkinPresetDusk;

  /// No description provided for @bubbleSkinPresetMint.
  ///
  /// In en, this message translates to:
  /// **'Mint'**
  String get bubbleSkinPresetMint;

  /// No description provided for @bubbleSkinPresetDuskPhoto.
  ///
  /// In en, this message translates to:
  /// **'Dusk photo'**
  String get bubbleSkinPresetDuskPhoto;

  /// No description provided for @bubbleSkinPresetOcean.
  ///
  /// In en, this message translates to:
  /// **'Ocean'**
  String get bubbleSkinPresetOcean;

  /// No description provided for @bubbleSkinPresetGraphite.
  ///
  /// In en, this message translates to:
  /// **'Graphite'**
  String get bubbleSkinPresetGraphite;

  /// No description provided for @bubbleSkinPresetApricot.
  ///
  /// In en, this message translates to:
  /// **'Apricot'**
  String get bubbleSkinPresetApricot;

  /// No description provided for @bubbleSkinPresetLilac.
  ///
  /// In en, this message translates to:
  /// **'Lilac'**
  String get bubbleSkinPresetLilac;

  /// No description provided for @aiLoadFailed.
  ///
  /// In en, this message translates to:
  /// **'The AI configuration could not be read'**
  String get aiLoadFailed;

  /// No description provided for @aiPageHint.
  ///
  /// In en, this message translates to:
  /// **'Providers and their keys stay on this Device and are never shared with the group. The gateway listens on this machine only unless switched to the LAN.'**
  String get aiPageHint;

  /// No description provided for @aiCopied.
  ///
  /// In en, this message translates to:
  /// **'Copied'**
  String get aiCopied;

  /// No description provided for @aiCopyFailed.
  ///
  /// In en, this message translates to:
  /// **'Copy failed — the clipboard refused the write'**
  String get aiCopyFailed;

  /// No description provided for @aiNavGateway.
  ///
  /// In en, this message translates to:
  /// **'Gateway'**
  String get aiNavGateway;

  /// No description provided for @aiSectionProviders.
  ///
  /// In en, this message translates to:
  /// **'Providers'**
  String get aiSectionProviders;

  /// No description provided for @aiAddProvider.
  ///
  /// In en, this message translates to:
  /// **'Add provider'**
  String get aiAddProvider;

  /// No description provided for @aiProviderCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom endpoint'**
  String get aiProviderCustom;

  /// No description provided for @aiProviderGroupCloud.
  ///
  /// In en, this message translates to:
  /// **'Cloud providers'**
  String get aiProviderGroupCloud;

  /// No description provided for @aiProviderGroupLocal.
  ///
  /// In en, this message translates to:
  /// **'Local runtimes'**
  String get aiProviderGroupLocal;

  /// No description provided for @aiProviderGroupCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get aiProviderGroupCustom;

  /// No description provided for @aiProviderName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get aiProviderName;

  /// No description provided for @aiProviderApiKey.
  ///
  /// In en, this message translates to:
  /// **'API key'**
  String get aiProviderApiKey;

  /// No description provided for @aiProviderApiKeyHint.
  ///
  /// In en, this message translates to:
  /// **'Stored encrypted on this Device; leave empty for local models'**
  String get aiProviderApiKeyHint;

  /// No description provided for @aiProviderProxy.
  ///
  /// In en, this message translates to:
  /// **'Proxy'**
  String get aiProviderProxy;

  /// No description provided for @aiProviderProxyHint.
  ///
  /// In en, this message translates to:
  /// **'HTTP proxy for this provider only, e.g. http://127.0.0.1:7890 — leave empty to connect directly'**
  String get aiProviderProxyHint;

  /// No description provided for @aiProviderModels.
  ///
  /// In en, this message translates to:
  /// **'Models'**
  String get aiProviderModels;

  /// No description provided for @aiProviderModelCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 model on} other{{count} models on}}'**
  String aiProviderModelCount(int count);

  /// No description provided for @aiKindPreset.
  ///
  /// In en, this message translates to:
  /// **'Preset'**
  String get aiKindPreset;

  /// No description provided for @aiKindCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get aiKindCustom;

  /// No description provided for @aiKindBuiltin.
  ///
  /// In en, this message translates to:
  /// **'Built-in free'**
  String get aiKindBuiltin;

  /// No description provided for @aiKindLocal.
  ///
  /// In en, this message translates to:
  /// **'Local'**
  String get aiKindLocal;

  /// No description provided for @aiEditProvider.
  ///
  /// In en, this message translates to:
  /// **'Provider'**
  String get aiEditProvider;

  /// No description provided for @aiEndpointHint.
  ///
  /// In en, this message translates to:
  /// **'Base URL, e.g. https://api.example.com/v1'**
  String get aiEndpointHint;

  /// No description provided for @aiFetchModels.
  ///
  /// In en, this message translates to:
  /// **'Fetch models'**
  String get aiFetchModels;

  /// No description provided for @aiFetchEmpty.
  ///
  /// In en, this message translates to:
  /// **'The provider reported no models'**
  String get aiFetchEmpty;

  /// No description provided for @aiFetchAdded.
  ///
  /// In en, this message translates to:
  /// **'Added {count} new model(s)'**
  String aiFetchAdded(int count);

  /// No description provided for @aiFetchNoFree.
  ///
  /// In en, this message translates to:
  /// **'No free models to add'**
  String get aiFetchNoFree;

  /// No description provided for @aiModelFree.
  ///
  /// In en, this message translates to:
  /// **'Free'**
  String get aiModelFree;

  /// No description provided for @aiTestConnection.
  ///
  /// In en, this message translates to:
  /// **'Test connection'**
  String get aiTestConnection;

  /// No description provided for @aiConnectionOk.
  ///
  /// In en, this message translates to:
  /// **'Connection OK — the provider reports {count} model(s)'**
  String aiConnectionOk(int count);

  /// No description provided for @aiProtocolOpenaiChat.
  ///
  /// In en, this message translates to:
  /// **'OpenAI Chat'**
  String get aiProtocolOpenaiChat;

  /// No description provided for @aiProtocolOpenaiResponses.
  ///
  /// In en, this message translates to:
  /// **'OpenAI Responses'**
  String get aiProtocolOpenaiResponses;

  /// No description provided for @aiProtocolAnthropic.
  ///
  /// In en, this message translates to:
  /// **'Anthropic Messages'**
  String get aiProtocolAnthropic;

  /// No description provided for @aiProtocolGemini.
  ///
  /// In en, this message translates to:
  /// **'Gemini'**
  String get aiProtocolGemini;

  /// No description provided for @aiSectionGroups.
  ///
  /// In en, this message translates to:
  /// **'Routing groups'**
  String get aiSectionGroups;

  /// No description provided for @aiAddGroup.
  ///
  /// In en, this message translates to:
  /// **'Add routing group'**
  String get aiAddGroup;

  /// No description provided for @aiEditGroup.
  ///
  /// In en, this message translates to:
  /// **'Routing group'**
  String get aiEditGroup;

  /// No description provided for @aiGroupName.
  ///
  /// In en, this message translates to:
  /// **'Name'**
  String get aiGroupName;

  /// No description provided for @aiGroupMembers.
  ///
  /// In en, this message translates to:
  /// **'Members, tried in order'**
  String get aiGroupMembers;

  /// No description provided for @aiGroupEmpty.
  ///
  /// In en, this message translates to:
  /// **'No members yet — add at least one model or group.'**
  String get aiGroupEmpty;

  /// No description provided for @aiGroupsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No routing groups yet.'**
  String get aiGroupsEmpty;

  /// No description provided for @aiGroupMemberCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 member} other{{count} members}}'**
  String aiGroupMemberCount(int count);

  /// No description provided for @aiAddMember.
  ///
  /// In en, this message translates to:
  /// **'Add member'**
  String get aiAddMember;

  /// No description provided for @aiMoveUp.
  ///
  /// In en, this message translates to:
  /// **'Move up'**
  String get aiMoveUp;

  /// No description provided for @aiMoveDown.
  ///
  /// In en, this message translates to:
  /// **'Move down'**
  String get aiMoveDown;

  /// No description provided for @aiGatewayTitle.
  ///
  /// In en, this message translates to:
  /// **'Local AI gateway'**
  String get aiGatewayTitle;

  /// No description provided for @aiGatewayOn.
  ///
  /// In en, this message translates to:
  /// **'OpenAI-compatible tools on this machine can use the enabled models'**
  String get aiGatewayOn;

  /// No description provided for @aiGatewayOff.
  ///
  /// In en, this message translates to:
  /// **'Local tools cannot reach the configured providers'**
  String get aiGatewayOff;

  /// No description provided for @aiGatewayEndpoint.
  ///
  /// In en, this message translates to:
  /// **'Endpoint'**
  String get aiGatewayEndpoint;

  /// No description provided for @aiGatewayKeys.
  ///
  /// In en, this message translates to:
  /// **'Gateway keys'**
  String get aiGatewayKeys;

  /// No description provided for @aiGatewayKeyAdd.
  ///
  /// In en, this message translates to:
  /// **'Add gateway key'**
  String get aiGatewayKeyAdd;

  /// No description provided for @aiGatewayKeyNameHint.
  ///
  /// In en, this message translates to:
  /// **'Key name (e.g. Laptop)'**
  String get aiGatewayKeyNameHint;

  /// No description provided for @aiGatewayKeySecretHint.
  ///
  /// In en, this message translates to:
  /// **'Custom key (optional)'**
  String get aiGatewayKeySecretHint;

  /// No description provided for @aiGatewayKeyCreate.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get aiGatewayKeyCreate;

  /// No description provided for @aiGatewayKeyCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get aiGatewayKeyCancel;

  /// No description provided for @aiGatewayKeyUsage.
  ///
  /// In en, this message translates to:
  /// **'{requests} requests · {tokens} tokens'**
  String aiGatewayKeyUsage(int requests, String tokens);

  /// No description provided for @aiGatewayKeyDuplicate.
  ///
  /// In en, this message translates to:
  /// **'That key already exists'**
  String get aiGatewayKeyDuplicate;

  /// No description provided for @aiGatewayKeyReveal.
  ///
  /// In en, this message translates to:
  /// **'Show key'**
  String get aiGatewayKeyReveal;

  /// No description provided for @aiGatewayKeyHide.
  ///
  /// In en, this message translates to:
  /// **'Hide key'**
  String get aiGatewayKeyHide;

  /// No description provided for @aiDeleteKeyTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete gateway key?'**
  String get aiDeleteKeyTitle;

  /// No description provided for @aiDeleteKeyBody.
  ///
  /// In en, this message translates to:
  /// **'Clients using this key lose access immediately. The last remaining key cannot be deleted.'**
  String get aiDeleteKeyBody;

  /// No description provided for @aiGatewayNotListening.
  ///
  /// In en, this message translates to:
  /// **'Configured, but not listening right now'**
  String get aiGatewayNotListening;

  /// No description provided for @aiGatewayNotListeningHint.
  ///
  /// In en, this message translates to:
  /// **'The gateway is enabled but did not bind — check that the port is free, then turn the gateway off and on again (or restart the app).'**
  String get aiGatewayNotListeningHint;

  /// No description provided for @aiGatewayHint.
  ///
  /// In en, this message translates to:
  /// **'Point an OpenAI-compatible client at this endpoint with a gateway key as its API key.'**
  String get aiGatewayHint;

  /// No description provided for @aiGatewayScope.
  ///
  /// In en, this message translates to:
  /// **'Listen on'**
  String get aiGatewayScope;

  /// No description provided for @aiGatewayScopeLoopback.
  ///
  /// In en, this message translates to:
  /// **'This device only'**
  String get aiGatewayScopeLoopback;

  /// No description provided for @aiGatewayScopeLan.
  ///
  /// In en, this message translates to:
  /// **'Local network'**
  String get aiGatewayScopeLan;

  /// No description provided for @aiGatewayLanEndpoint.
  ///
  /// In en, this message translates to:
  /// **'LAN endpoint'**
  String get aiGatewayLanEndpoint;

  /// No description provided for @aiGatewayLanHint.
  ///
  /// In en, this message translates to:
  /// **'LAN mode answers on every network interface over plain HTTP, so any device on the network that has the gateway key can use the configured providers. Keep the key private and only enable this on networks you trust.'**
  String get aiGatewayLanHint;

  /// No description provided for @aiGatewayLanConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Expose the gateway on the local network?'**
  String get aiGatewayLanConfirmTitle;

  /// No description provided for @aiGatewayLanConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'LAN mode binds to all interfaces and serves plain HTTP — the gateway key can be observed on the network. Only enable this on networks you trust.'**
  String get aiGatewayLanConfirmBody;

  /// No description provided for @aiGatewayLanConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Enable'**
  String get aiGatewayLanConfirmAction;

  /// No description provided for @aiGatewayKeysCorrupt.
  ///
  /// In en, this message translates to:
  /// **'The gateway key file is corrupted and could not be read — existing keys are unavailable until the file is repaired.'**
  String get aiGatewayKeysCorrupt;

  /// No description provided for @aiRoutingTitle.
  ///
  /// In en, this message translates to:
  /// **'Routing'**
  String get aiRoutingTitle;

  /// No description provided for @aiRoutingSource.
  ///
  /// In en, this message translates to:
  /// **'Agent'**
  String get aiRoutingSource;

  /// No description provided for @aiRoutingGateway.
  ///
  /// In en, this message translates to:
  /// **'Gateway'**
  String get aiRoutingGateway;

  /// No description provided for @aiRoutingCooling.
  ///
  /// In en, this message translates to:
  /// **'Cooling {seconds}s'**
  String aiRoutingCooling(int seconds);

  /// No description provided for @aiRoutingFailed.
  ///
  /// In en, this message translates to:
  /// **'Last request failed'**
  String get aiRoutingFailed;

  /// No description provided for @aiRoutingAnswering.
  ///
  /// In en, this message translates to:
  /// **'Answering…'**
  String get aiRoutingAnswering;

  /// No description provided for @aiRoutingLiveAnswering.
  ///
  /// In en, this message translates to:
  /// **'Answering… · {stats}'**
  String aiRoutingLiveAnswering(String stats);

  /// No description provided for @aiRoutingLiveTokens.
  ///
  /// In en, this message translates to:
  /// **'≈{tokens} tok'**
  String aiRoutingLiveTokens(String tokens);

  /// No description provided for @aiRoutingLiveRate.
  ///
  /// In en, this message translates to:
  /// **'≈{rate} tok/s'**
  String aiRoutingLiveRate(String rate);

  /// No description provided for @aiRoutingEmpty.
  ///
  /// In en, this message translates to:
  /// **'No providers yet.'**
  String get aiRoutingEmpty;

  /// No description provided for @aiRoutingMoreProviders.
  ///
  /// In en, this message translates to:
  /// **'{count} more providers active'**
  String aiRoutingMoreProviders(int count);

  /// No description provided for @aiRequestsTitle.
  ///
  /// In en, this message translates to:
  /// **'Requests'**
  String get aiRequestsTitle;

  /// No description provided for @aiRequestsWindow.
  ///
  /// In en, this message translates to:
  /// **'Last 7 days'**
  String get aiRequestsWindow;

  /// No description provided for @aiRequestsLive.
  ///
  /// In en, this message translates to:
  /// **'Live'**
  String get aiRequestsLive;

  /// No description provided for @aiRequestsLiveWindow.
  ///
  /// In en, this message translates to:
  /// **'Last 3 hours'**
  String get aiRequestsLiveWindow;

  /// No description provided for @aiRequestsAll.
  ///
  /// In en, this message translates to:
  /// **'All history'**
  String get aiRequestsAll;

  /// No description provided for @aiRequestsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No requests yet.'**
  String get aiRequestsEmpty;

  /// No description provided for @aiLogSeconds.
  ///
  /// In en, this message translates to:
  /// **'{value}s'**
  String aiLogSeconds(String value);

  /// No description provided for @aiLogMetrics.
  ///
  /// In en, this message translates to:
  /// **'{duration} · first token {ttft} · {tokens} tokens · {percent} cached · {speed} tok/s'**
  String aiLogMetrics(
    String duration,
    String ttft,
    String tokens,
    String percent,
    String speed,
  );

  /// No description provided for @aiLogInputUncached.
  ///
  /// In en, this message translates to:
  /// **'Input (uncached)'**
  String get aiLogInputUncached;

  /// No description provided for @aiLogOutput.
  ///
  /// In en, this message translates to:
  /// **'Output'**
  String get aiLogOutput;

  /// No description provided for @aiLogCacheRead.
  ///
  /// In en, this message translates to:
  /// **'Cache read'**
  String get aiLogCacheRead;

  /// No description provided for @aiLogCacheWrite.
  ///
  /// In en, this message translates to:
  /// **'Cache write'**
  String get aiLogCacheWrite;

  /// No description provided for @aiDeleteProviderTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete provider?'**
  String get aiDeleteProviderTitle;

  /// No description provided for @aiDeleteProviderBody.
  ///
  /// In en, this message translates to:
  /// **'The provider\'s key and models are removed, and every routing-group member pointing at it is dropped.'**
  String get aiDeleteProviderBody;

  /// No description provided for @aiDeleteGroupTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete routing group?'**
  String get aiDeleteGroupTitle;

  /// No description provided for @aiDeleteGroupBody.
  ///
  /// In en, this message translates to:
  /// **'The group disappears from /v1/models. Groups that list it as a member keep the reference but it will no longer resolve.'**
  String get aiDeleteGroupBody;

  /// No description provided for @kindGroup.
  ///
  /// In en, this message translates to:
  /// **'Group'**
  String get kindGroup;

  /// No description provided for @kindGroupCtl.
  ///
  /// In en, this message translates to:
  /// **'Group update'**
  String get kindGroupCtl;

  /// No description provided for @refusalGroupUnavailable.
  ///
  /// In en, this message translates to:
  /// **'That group is no longer available on this Device.'**
  String get refusalGroupUnavailable;

  /// No description provided for @newGroup.
  ///
  /// In en, this message translates to:
  /// **'New group'**
  String get newGroup;

  /// No description provided for @createGroupTitle.
  ///
  /// In en, this message translates to:
  /// **'Start a group chat'**
  String get createGroupTitle;

  /// No description provided for @fieldGroupName.
  ///
  /// In en, this message translates to:
  /// **'Group name'**
  String get fieldGroupName;

  /// No description provided for @groupNameHint.
  ///
  /// In en, this message translates to:
  /// **'Shown to every member'**
  String get groupNameHint;

  /// No description provided for @groupNameRequired.
  ///
  /// In en, this message translates to:
  /// **'Give the group a name.'**
  String get groupNameRequired;

  /// No description provided for @groupMembersField.
  ///
  /// In en, this message translates to:
  /// **'Members'**
  String get groupMembersField;

  /// No description provided for @groupMembersHint.
  ///
  /// In en, this message translates to:
  /// **'Devices in your Owner Group'**
  String get groupMembersHint;

  /// No description provided for @groupNoMembers.
  ///
  /// In en, this message translates to:
  /// **'Pick at least one other Device.'**
  String get groupNoMembers;

  /// No description provided for @groupNoCandidates.
  ///
  /// In en, this message translates to:
  /// **'No other Devices are in your Owner Group yet.'**
  String get groupNoCandidates;

  /// No description provided for @groupCreate.
  ///
  /// In en, this message translates to:
  /// **'Create'**
  String get groupCreate;

  /// No description provided for @groupMembersSummary.
  ///
  /// In en, this message translates to:
  /// **'{total, plural, =1{1 Device} other{{total} Devices}} · {online} online'**
  String groupMembersSummary(int total, int online);

  /// No description provided for @groupDissolvedBadge.
  ///
  /// In en, this message translates to:
  /// **'Dissolved'**
  String get groupDissolvedBadge;

  /// No description provided for @groupReadOnly.
  ///
  /// In en, this message translates to:
  /// **'This group was dissolved. Its history stays readable, but nothing more can be sent.'**
  String get groupReadOnly;

  /// No description provided for @groupRename.
  ///
  /// In en, this message translates to:
  /// **'Rename group'**
  String get groupRename;

  /// No description provided for @groupManageMembers.
  ///
  /// In en, this message translates to:
  /// **'Manage members'**
  String get groupManageMembers;

  /// No description provided for @groupAddMembers.
  ///
  /// In en, this message translates to:
  /// **'Add members'**
  String get groupAddMembers;

  /// No description provided for @groupRemoveMember.
  ///
  /// In en, this message translates to:
  /// **'Remove from group'**
  String get groupRemoveMember;

  /// No description provided for @groupDissolve.
  ///
  /// In en, this message translates to:
  /// **'Dissolve group'**
  String get groupDissolve;

  /// No description provided for @groupDissolveConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Dissolve this group?'**
  String get groupDissolveConfirmTitle;

  /// No description provided for @groupDissolveConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'The group ends for every member. Its history stays readable on each Device, and nothing more can be sent.'**
  String get groupDissolveConfirmBody;

  /// No description provided for @groupDissolveConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Dissolve'**
  String get groupDissolveConfirmAction;

  /// No description provided for @groupLeave.
  ///
  /// In en, this message translates to:
  /// **'Leave group'**
  String get groupLeave;

  /// No description provided for @groupLeaveConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Leave this group?'**
  String get groupLeaveConfirmTitle;

  /// No description provided for @groupLeaveConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'You stop receiving this group\'s messages and can no longer send to it. The creator can add you back.'**
  String get groupLeaveConfirmBody;

  /// No description provided for @groupLeaveConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Leave'**
  String get groupLeaveConfirmAction;

  /// No description provided for @deleteGroupConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete this group?'**
  String get deleteGroupConfirmTitle;

  /// No description provided for @deleteGroupConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'The group and its history are removed from this Device only. Other members keep theirs.'**
  String get deleteGroupConfirmBody;

  /// No description provided for @groupEventCreate.
  ///
  /// In en, this message translates to:
  /// **'Group created'**
  String get groupEventCreate;

  /// No description provided for @groupEventRename.
  ///
  /// In en, this message translates to:
  /// **'Group renamed'**
  String get groupEventRename;

  /// No description provided for @groupEventAdd.
  ///
  /// In en, this message translates to:
  /// **'{name} joined'**
  String groupEventAdd(String name);

  /// No description provided for @groupEventRemove.
  ///
  /// In en, this message translates to:
  /// **'{name} was removed'**
  String groupEventRemove(String name);

  /// No description provided for @groupEventDissolve.
  ///
  /// In en, this message translates to:
  /// **'Group dissolved'**
  String get groupEventDissolve;

  /// No description provided for @groupEventLeave.
  ///
  /// In en, this message translates to:
  /// **'{name} left'**
  String groupEventLeave(String name);

  /// No description provided for @sysQueueFull.
  ///
  /// In en, this message translates to:
  /// **'Some queued messages were dropped — too many were waiting to be sent.'**
  String get sysQueueFull;

  /// No description provided for @sysSendFailed.
  ///
  /// In en, this message translates to:
  /// **'A queued message could not be delivered.'**
  String get sysSendFailed;

  /// No description provided for @messageGroupQueued.
  ///
  /// In en, this message translates to:
  /// **'Queued'**
  String get messageGroupQueued;

  /// No description provided for @messageGroupQueuedHint.
  ///
  /// In en, this message translates to:
  /// **'Waiting for a member to come online'**
  String get messageGroupQueuedHint;

  /// No description provided for @groupOwedMembers.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Reaching 1 more member} other{Reaching {count} more members}}'**
  String groupOwedMembers(int count);

  /// No description provided for @mentionedYou.
  ///
  /// In en, this message translates to:
  /// **'Mentioned you'**
  String get mentionedYou;

  /// No description provided for @groupMembersTitle.
  ///
  /// In en, this message translates to:
  /// **'Members'**
  String get groupMembersTitle;

  /// No description provided for @groupMemberSelf.
  ///
  /// In en, this message translates to:
  /// **'this Device'**
  String get groupMemberSelf;

  /// No description provided for @groupMemberCreator.
  ///
  /// In en, this message translates to:
  /// **'Owner'**
  String get groupMemberCreator;

  /// No description provided for @groupMemberRemoveConfirm.
  ///
  /// In en, this message translates to:
  /// **'Remove {name} from the group?'**
  String groupMemberRemoveConfirm(String name);

  /// No description provided for @groupRemoveMemberTooltip.
  ///
  /// In en, this message translates to:
  /// **'Remove {name} from the group'**
  String groupRemoveMemberTooltip(String name);

  /// No description provided for @groupAddMemberTooltip.
  ///
  /// In en, this message translates to:
  /// **'Add {name} to the group'**
  String groupAddMemberTooltip(String name);

  /// No description provided for @aiPolishTooltip.
  ///
  /// In en, this message translates to:
  /// **'Polish with AI'**
  String get aiPolishTooltip;

  /// No description provided for @aiPolishNoRuntime.
  ///
  /// In en, this message translates to:
  /// **'AI is not configured on this Device'**
  String get aiPolishNoRuntime;

  /// No description provided for @aiPolishNoModel.
  ///
  /// In en, this message translates to:
  /// **'No AI model is available'**
  String get aiPolishNoModel;

  /// No description provided for @aiPolishFailed.
  ///
  /// In en, this message translates to:
  /// **'Polish failed: {error}'**
  String aiPolishFailed(String error);

  /// No description provided for @aiPolishPreviewTitle.
  ///
  /// In en, this message translates to:
  /// **'Polished draft'**
  String get aiPolishPreviewTitle;

  /// No description provided for @aiPolishReplace.
  ///
  /// In en, this message translates to:
  /// **'Replace'**
  String get aiPolishReplace;

  /// No description provided for @aiPolishDiscarded.
  ///
  /// In en, this message translates to:
  /// **'Polish result discarded — the conversation is no longer showing'**
  String get aiPolishDiscarded;

  /// No description provided for @aiSectionSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get aiSectionSettings;

  /// No description provided for @aiDefaultModel.
  ///
  /// In en, this message translates to:
  /// **'Default model'**
  String get aiDefaultModel;

  /// No description provided for @aiDefaultModelAuto.
  ///
  /// In en, this message translates to:
  /// **'Automatic'**
  String get aiDefaultModelAuto;

  /// No description provided for @aiDefaultModelHint.
  ///
  /// In en, this message translates to:
  /// **'The model built-in AI features use, such as polishing a message draft. Automatic prefers a routing group, then the first available model.'**
  String get aiDefaultModelHint;

  /// No description provided for @aiPolishPromptTitle.
  ///
  /// In en, this message translates to:
  /// **'Polish prompt'**
  String get aiPolishPromptTitle;

  /// No description provided for @aiPolishPromptHint.
  ///
  /// In en, this message translates to:
  /// **'System prompt sent with every polish request. Leave empty to use the built-in one.'**
  String get aiPolishPromptHint;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
