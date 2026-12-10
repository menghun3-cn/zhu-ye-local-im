import 'package:flutter/material.dart';

import '../app/app.dart';
import '../core/core.dart';
import 'l10n/generated/app_localizations.dart';
import 'update_check.dart';
import 'update_install.dart';

/// How the application's words and pictures are chosen.
///
/// Every function here is a pure mapping from a fact in `lib/core` to
/// something a screen shows, deliberately kept out of the widgets: a page that
/// wrote its own switch for [TransferState] would be a second place to change
/// when a state is added, and would drift.
///
/// The pictures come from Material and the words from [AppLocalizations], and
/// the split is the same either way — a fact in, something to draw out.
/// Nothing here is a widget, so nothing here takes a `BuildContext`: the caller
/// looks the strings up once and hands them in, which is also what keeps a
/// sentence from being assembled in two places.

/// The icon for a Payload's kind.
IconData iconForKind(PayloadKind kind) => switch (kind) {
  PayloadKind.text => Icons.notes,
  PayloadKind.file => Icons.description_outlined,
  PayloadKind.image => Icons.image_outlined,
  PayloadKind.clipboard => Icons.content_paste,
  PayloadKind.emoji => Icons.emoji_emotions_outlined,
  PayloadKind.group => Icons.group_outlined,
  PayloadKind.groupCtl => Icons.admin_panel_settings_outlined,
};

/// A short name for a Payload's kind.
String labelForKind(PayloadKind kind, AppLocalizations l10n) => switch (kind) {
  PayloadKind.text => l10n.kindText,
  PayloadKind.file => l10n.kindFiles,
  PayloadKind.image => l10n.kindImages,
  PayloadKind.clipboard => l10n.kindClipboard,
  PayloadKind.emoji => l10n.kindEmoji,
  PayloadKind.group => l10n.kindGroup,
  PayloadKind.groupCtl => l10n.kindGroupCtl,
};

/// Where a Transfer has got to, in a word.
String labelForState(TransferState state, AppLocalizations l10n) =>
    switch (state) {
      TransferState.awaitingDecision => l10n.stateAwaitingDecision,
      TransferState.transferring => l10n.stateTransferring,
      TransferState.verifying => l10n.stateVerifying,
      TransferState.completed => l10n.stateCompleted,
      TransferState.rejected => l10n.stateRejected,
      TransferState.cancelled => l10n.stateCancelled,
      TransferState.withdrawn => l10n.stateWithdrawn,
      TransferState.failed => l10n.stateFailed,
    };

/// The icon for a Transfer's state.
IconData iconForState(TransferState state) => switch (state) {
  TransferState.awaitingDecision => Icons.help_outline,
  TransferState.transferring => Icons.sync,
  TransferState.verifying => Icons.rule,
  TransferState.completed => Icons.check_circle_outline,
  TransferState.rejected => Icons.block,
  TransferState.cancelled => Icons.cancel_outlined,
  TransferState.withdrawn => Icons.undo,
  TransferState.failed => Icons.error_outline,
};

/// The icon for a Device's platform.
///
/// [DevicePlatform.other] is drawn as a question mark rather than as one of the
/// two the product supports, because that is what it means: a Device whose
/// clipboard behaviour this version cannot promise anything about.
IconData iconForPlatform(DevicePlatform? platform) => switch (platform) {
  DevicePlatform.windows => Icons.desktop_windows_outlined,
  DevicePlatform.android => Icons.smartphone_outlined,
  DevicePlatform.other || null => Icons.devices_other_outlined,
};

/// The icon for a conversation row.
///
/// A conversation is a place messages accumulate, not a Device, so the row is
/// drawn the way the Conversations destination is drawn rather than with the
/// peer's platform: the platform icon in a list of conversations reads as
/// "which app is this", which is not what the list is about. The platform is
/// still a fact worth having — the Devices surface and the peer's own card
/// carry it.
IconData iconForConversation() => Icons.forum_outlined;

/// How a peer's location reads, or why it has none.
///
/// A peer this Device holds a Session with reads as its address even when it
/// advertises no Session port: the connection is the stronger fact, and a line
/// saying "not accepting connections" beside a peer that is demonstrably
/// connected would contradict itself.
String describePeerAddress(PeerView peer, AppLocalizations l10n) {
  final address = peer.address;
  if (address == null) return l10n.neverSeen;
  final port = peer.sessionPort;
  if (port == null) {
    return peer.isConnected ? address : l10n.peerNotAccepting(address);
  }
  return '$address:$port';
}

/// The heading of a conversation with [peer].
///
/// A Remark leads whenever the user set one: it is the name this Device's
/// owner gave the peer, and it is the answer to "which contact is this" that
/// an address — or an Alias the peer chose for itself — cannot give. Without
/// one, the address is the fact that tells machines apart on the local
/// network, so it leads whenever Discovery has placed the peer. The name
/// remains the fallback for a Device that has never been seen, because there
/// is then no address to show.
String describePeerTitle(PeerView peer) {
  if (peer.hasRemark) return peer.remark!;
  final address = peer.address;
  return address == null || address.isEmpty ? peer.displayName : address;
}

/// The supporting line under [describePeerTitle], or null when there is
/// nothing left to say.
///
/// The title already carries the address and the header's first line carries
/// the presence, so this line carries only the Session detail neither of them
/// says: the listening port, and "never seen" for a peer Discovery has not
/// placed. Reachability is deliberately not repeated here — "离线" beside an
/// offline mark and a "不接受连接" beside a peer that is simply away both read
/// as claims about the peer rather than about this instant, and the presence
/// mark is the one place that claim is allowed to live.
String? describePeerConnection(PeerView peer, AppLocalizations l10n) {
  final address = peer.address;
  if (address == null || address.isEmpty) {
    // A peer this Device is talking to right now is not "never seen" even if
    // the Session named no address: the connection is the stronger fact.
    return peer.isConnected ? null : l10n.neverSeen;
  }
  final port = peer.sessionPort;
  return port == null ? null : l10n.onPort(port);
}

/// Everything known about a peer, as one line under its name.
///
/// Assembled here rather than in the card that shows it: the list is a reading
/// of [PeerView], and turning that reading into words is what this file is for.
///
/// Two rules keep the line from contradicting itself. The "last seen" clause is
/// only added when there is an address to pair it with — without one it would
/// read "never seen · last seen never", the same fact said twice and the second
/// time as a contradiction. And a connected peer is never described as unseen:
/// its address is normally known, since the Session was opened to it, but it is
/// read off the transport and one that reports none would otherwise put "never
/// seen" on a Device this one is talking to right now.
String describePeerFacts(PeerView peer, AppLocalizations l10n) {
  final connected = peer.isConnected;
  final facts = <String>[
    // The placeholder the sanitiser substitutes is not a name: a peer whose
    // only alias is "Unnamed device" has not announced one, and says so here.
    if (!peer.hasRealAlias) l10n.peerNameNotAnnounced,
    // The address — unless this card is already *titled* with it. A peer that
    // announced no name is named by its address, and printing the same string
    // twice on one card is the definition of noise; what that fact was also
    // carrying is the Session port, and a port is a fact about the peer rather
    // than a repeat of its name.
    if (peer.address != null && peer.displayName != peer.address)
      describePeerAddress(peer, l10n)
    else if (peer.address != null && peer.sessionPort != null)
      l10n.onPort(peer.sessionPort!)
    else if (peer.address == null && !connected)
      l10n.neverSeen,
    if (peer.isConnecting)
      l10n.connectingAutomatically
    else if (connected)
      l10n.sessionOpen
    else if (peer.address != null)
      l10n.lastSeen(describeLastSeen(peer.lastSeen, l10n)),
    if (!peer.isInGroup) l10n.notInOwnerGroup,
    if (peer.isFavorite) l10n.trusted,
  ];
  return facts.join(' · ');
}

/// When something was last heard from, as a person reads it.
String describeLastSeen(DateTime? when, AppLocalizations l10n) {
  if (when == null) return l10n.timeNever;
  final elapsed = DateTime.now().toUtc().difference(when.toUtc());
  if (elapsed.isNegative || elapsed.inSeconds < 30) return l10n.timeJustNow;
  if (elapsed.inMinutes < 2) return l10n.timeAMinuteAgo;
  if (elapsed.inHours < 1) return l10n.timeMinutesAgo(elapsed.inMinutes);
  if (elapsed.inHours < 2) return l10n.timeAnHourAgo;
  if (elapsed.inDays < 1) return l10n.timeHoursAgo(elapsed.inHours);
  if (elapsed.inDays < 2) return l10n.timeYesterday;
  return l10n.timeDaysAgo(elapsed.inDays);
}

/// How long a Transfer has taken, as a person reads it — or null when there is
/// nothing honest to say yet.
///
/// Three cases, and the differences between them are the whole point. A
/// Transfer that is still moving gets a *running* count measured to [now]
/// ("已用 12 秒"), because a finished number for something unfinished would be a
/// lie. One that has settled gets the interval it actually took ("用时 3 分
/// 12 秒"). And one that never started — still waiting for an answer, or
/// refused before a byte moved — gets nothing at all: "用时 0 秒" printed
/// under a question nobody ever answered is worse than a blank.
///
/// [now] is handed in rather than read here so a test can pin it, and so this
/// stays a pure mapping like everything else in this file.
String? describeTransferDuration(
  TransferView view,
  DateTime now,
  AppLocalizations l10n,
) {
  final (interval, running) = switch (view.state) {
    TransferState.awaitingDecision || TransferState.rejected => (null, false),
    TransferState.transferring ||
    TransferState.verifying => (now.toUtc().difference(view.at.toUtc()), true),
    TransferState.completed ||
    TransferState.failed ||
    TransferState.cancelled ||
    TransferState.withdrawn => (
      view.settledAt?.toUtc().difference(view.at.toUtc()),
      false,
    ),
  };
  // A settled Transfer with no end stamped is one this run never watched finish
  // — the app was restarted while it was in flight — and measuring it to `now`
  // would report the application's uptime as the Transfer's duration.
  if (interval == null || interval.isNegative) return null;
  return running
      ? l10n.transferElapsed(_describeInterval(interval, l10n))
      : l10n.transferTook(_describeInterval(interval, l10n));
}

/// A span of time in the largest two units it needs.
///
/// Seconds under a minute, then minutes and seconds, then hours and minutes:
/// a duration is read to answer "was that quick or slow", and the smaller unit
/// stops mattering as soon as the larger one is big enough to answer it.
String _describeInterval(Duration interval, AppLocalizations l10n) {
  if (interval.inHours >= 1) {
    return l10n.durationHours(interval.inHours, interval.inMinutes % 60);
  }
  if (interval.inMinutes >= 1) {
    return l10n.durationMinutes(interval.inMinutes, interval.inSeconds % 60);
  }
  return l10n.durationSeconds(interval.inSeconds);
}

/// What this Device can do with a clipboard, as a pair of facts.
String describeClipboardFacts(
  ClipboardCapability capability,
  AppLocalizations l10n,
) {
  final yes = l10n.yes;
  final no = l10n.no;
  return [
    l10n.clipboardCanOriginate(capability.canOriginate ? yes : no),
    l10n.clipboardCanApply(capability.canApply ? yes : no),
  ].join(' · ');
}

/// The label for how the clipboard is being treated.
String labelForClipboardMode(ClipboardMode mode, AppLocalizations l10n) =>
    switch (mode) {
      ClipboardMode.off => l10n.clipboardModeOff,
      ClipboardMode.stage => l10n.clipboardModeStage,
      ClipboardMode.mirror => l10n.clipboardModeMirror,
    };

/// What each clipboard mode means, in one line.
String describeClipboardMode(ClipboardMode mode, AppLocalizations l10n) =>
    switch (mode) {
      ClipboardMode.off => l10n.clipboardModeOffMeans,
      ClipboardMode.stage => l10n.clipboardModeStageMeans,
      ClipboardMode.mirror => l10n.clipboardModeMirrorMeans,
    };

/// What to call [fingerprint] inside a group conversation.
///
/// The same name [PeerView.displayName] would give — a Remark first, then the
/// announced name, then the address — resolved through the peer list, with
/// the Fingerprint's short form as the floor for a member the list no longer
/// knows. Used for a message's author, an event's subject and the member
/// roster, so the three cannot disagree about what a Device is called.
String describeGroupMember(
  Fingerprint fingerprint,
  LocalTransferController controller,
) {
  for (final peer in controller.peers) {
    if (peer.fingerprint == fingerprint) return peer.displayName;
  }
  return fingerprint.short();
}

/// The one line a group management record says in the conversation, or null
/// when [view] is not a group system message.
///
/// A `groupCtl` record's text is either a `sys:` marker the controller wrote
/// for itself — a queue that overflowed, a send that never landed — or a
/// [GroupOp] JSON the wire carried. Both decode here rather than in the
/// bubble, so a malformed record draws nothing rather than raw JSON.
String? describeGroupSystemMessage(
  TransferView view,
  LocalTransferController controller,
  AppLocalizations l10n,
) {
  if (view.group == null || view.kind != PayloadKind.groupCtl) return null;
  final text = view.text;
  if (text == null) return null;
  if (text.startsWith('sys:')) {
    return switch (text) {
      'sys:queueFull' => l10n.sysQueueFull,
      'sys:sendFailed' => l10n.sysSendFailed,
      _ => null,
    };
  }
  final op = GroupOp.tryDecode(text);
  if (op == null) return null;
  return switch (op.event.kind) {
    GroupEventKind.create => l10n.groupEventCreate,
    GroupEventKind.rename => l10n.groupEventRename,
    GroupEventKind.add => l10n.groupEventAdd(
      _describeEventSubjects(op.event, op.actor, controller),
    ),
    GroupEventKind.remove => l10n.groupEventRemove(
      describeGroupMember(op.event.member ?? op.actor, controller),
    ),
    GroupEventKind.dissolve => l10n.groupEventDissolve,
    GroupEventKind.leave => l10n.groupEventLeave(
      describeGroupMember(op.event.member ?? op.actor, controller),
    ),
  };
}

/// The names an event's subjects resolve to, joined for a one-line label.
///
/// An add of several Devices names them all; anything else names at most
/// one, with the operation's actor as the fallback the wire always had.
String _describeEventSubjects(
  GroupEvent event,
  Fingerprint actor,
  LocalTransferController controller,
) {
  final subjects = event.subjects;
  if (subjects.isEmpty) return describeGroupMember(actor, controller);
  return [
    for (final subject in subjects) describeGroupMember(subject, controller),
  ].join(', ');
}

/// A refusal from the app layer, as a sentence the user reads.
///
/// The reason travels up as an [AppRefusal] rather than as text — see its doc —
/// so this is where the two halves meet: the name says which sentence, and
/// [detail] is the Fingerprint or number that goes in it.
String describeRefusal(
  AppRefusal refusal,
  String? detail,
  AppLocalizations l10n,
) {
  final subject = detail ?? '';
  return switch (refusal) {
    AppRefusal.sessionAlreadyOpen => l10n.refusalSessionAlreadyOpen(subject),
    AppRefusal.peerAddressUnknown => l10n.refusalPeerAddressUnknown(subject),
    AppRefusal.noAddressGiven => l10n.refusalNoAddressGiven,
    AppRefusal.portNotAPort => l10n.refusalPortNotAPort(subject),
    AppRefusal.offerAlreadyAnswered => l10n.refusalOfferAlreadyAnswered,
    AppRefusal.noPeerConnected => l10n.refusalNoPeerConnected,
    AppRefusal.noSessionOpen => l10n.refusalNoSessionOpen(subject),
    AppRefusal.severalPeersConnected => l10n.refusalSeveralPeersConnected,
    AppRefusal.notPaired => l10n.refusalNotPaired,
    AppRefusal.noFreeFileName => l10n.refusalNoFreeFileName(subject),
    AppRefusal.invalidAddress => l10n.refusalInvalidAddress,
    AppRefusal.deviceNotReachable => l10n.refusalDeviceNotReachable(subject),
    AppRefusal.emptyFolder => l10n.refusalEmptyFolder,
    AppRefusal.tooManyFiles => l10n.refusalTooManyFiles(subject),
    AppRefusal.filesTooLarge => l10n.refusalFilesTooLarge,
    AppRefusal.fileTooLarge => l10n.refusalFileTooLarge(subject),
    AppRefusal.localFileMissing => l10n.refusalLocalFileMissing(subject),
    AppRefusal.groupUnavailable => l10n.refusalGroupUnavailable,
  };
}

/// What a look for a newer build came back with, as a sentence.
///
/// The outcome crosses the seam as a name — see [UpdateOutcome] — so this is
/// where the name turns into words, exactly as [describeRefusal] does for the
/// app layer's refusals.
String describeUpdateCheck(UpdateCheck check, AppLocalizations l10n) =>
    switch (check.outcome) {
      UpdateOutcome.upToDate => l10n.aboutUpToDate,
      UpdateOutcome.available => l10n.aboutUpdateAvailable(check.version ?? ''),
      UpdateOutcome.noRelease => l10n.aboutNoRelease,
      UpdateOutcome.unreachable => l10n.aboutUnreachable,
    };

/// Why an update did not happen, as a sentence.
///
/// A name rather than text on the way in — see [UpdateInstallFailure] — for the
/// same reason [describeUpdateCheck] takes a name, and every failure keeps a
/// sentence of its own: "the download did not arrive" and "this folder cannot be
/// written to" are different things to do about, and a shared "the update
/// failed" would leave the user with nothing to act on.
String describeUpdateInstallFailure(
  UpdateInstallFailure failure,
  AppLocalizations l10n,
) => switch (failure) {
  UpdateInstallFailure.unsupported => l10n.updateFailureUnsupported,
  UpdateInstallFailure.noAsset => l10n.updateFailureNoAsset,
  UpdateInstallFailure.noDigest => l10n.updateFailureNoDigest,
  UpdateInstallFailure.notWritable => l10n.updateFailureNotWritable,
  UpdateInstallFailure.download => l10n.updateFailureDownload,
  UpdateInstallFailure.checksum => l10n.updateFailureChecksum,
  UpdateInstallFailure.unpack => l10n.updateFailureUnpack,
  UpdateInstallFailure.handover => l10n.updateFailureHandover,
  UpdateInstallFailure.permission => l10n.updateFailurePermission,
  UpdateInstallFailure.installer => l10n.updateFailureInstaller,
};
