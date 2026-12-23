import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../app/app.dart';
import '../core/core.dart';
import '../core/link_transfer/link_transfer.dart';
import 'feedback.dart';
import 'labels.dart';
import 'presence.dart';
import 'l10n/generated/app_localizations.dart';
import 'pickers.dart';
import 'seams.dart';
import 'top_toast.dart';
import 'widgets.dart';

/// The dialogs the surfaces open.
///
/// Each one is a step of a flow that talks to a peer — receiving a connection,
/// comparing six digits, typing an address — so each is a `StatefulWidget` with
/// its own error line rather than a `showDialog` with a closure: a flow that
/// waits for another Device to answer has to show what it is waiting for, and
/// where the answer went wrong, in the dialog itself.

/// Asks for a new Alias and applies it.
Future<void> showRenameDialog(
  BuildContext context,
  LocalTransferController controller,
) => showDialog<void>(
  context: context,
  builder: (_) => _RenameDialog(controller: controller),
);

/// Asks for the Remark [peer] is shown under on this Device.
///
/// [initial] is the Remark already in force, so the field opens on it rather
/// than on a blank that would read as "no remark". An empty answer clears the
/// Remark — [LocalTransferController.setPeerRemark] treats blank as removal.
Future<void> showPeerRemarkDialog(
  BuildContext context,
  LocalTransferController controller, {
  required Fingerprint peer,
  String? initial,
}) => showDialog<void>(
  context: context,
  builder: (_) =>
      _PeerRemarkDialog(controller: controller, peer: peer, initial: initial),
);

/// Asks for the address of a Device Discovery could not find.
Future<void> showManualAddressDialog(
  BuildContext context,
  LocalTransferController controller,
) => showDialog<void>(
  context: context,
  builder: (_) => _ManualAddressDialog(controller: controller),
);

/// Asks for the IP address of a Device to connect to, pairing if needed.
Future<void> showConnectByAddressDialog(
  BuildContext context,
  LocalTransferController controller,
) => showDialog<void>(
  context: context,
  builder: (_) => _ConnectByAddressDialog(controller: controller),
);

/// Asks for the path of a file to send to [name], the Device at [to].
///
/// An address rather than a [PeerView] because a conversation is opened with a
/// Fingerprint and outlives the peer list: a Device that is still connected but
/// no longer being announced is something a user can send to, and the dialog
/// has no business refusing on the grounds that a list somewhere forgot it.
Future<void> showSendFileDialog(
  BuildContext context,
  LocalTransferController controller, {
  required Fingerprint to,
  required String name,
}) => showDialog<void>(
  context: context,
  builder: (_) => _SendFileDialog(controller: controller, to: to, name: name),
);

/// Starts a group chat: a name and the Devices that will be in it.
///
/// The candidates are every Device in the Owner Group except this one — the
/// same roster [LocalTransferController.createGroup] draws from, offered here
/// so that the choice is visible before the group exists rather than refused
/// after it does.
Future<void> showCreateGroupDialog(
  BuildContext context,
  LocalTransferController controller,
) => showDialog<void>(
  context: context,
  builder: (_) => _CreateGroupDialog(controller: controller),
);

/// Asks for a new name for [group]. Creator only — the menu only offers it
/// then, and the controller refuses it otherwise.
Future<void> showGroupRenameDialog(
  BuildContext context,
  LocalTransferController controller, {
  required GroupView group,
}) => showDialog<void>(
  context: context,
  builder: (_) => _GroupRenameDialog(controller: controller, group: group),
);

/// The group's roster, with the creator's add and remove actions on it.
///
/// A member sees who is in the group and nothing more; the creator additionally
/// gets the remove mark on every member but itself and the roster of Devices
/// that could still be added.
Future<void> showGroupMembersDialog(
  BuildContext context,
  LocalTransferController controller, {
  required GroupView group,
  List<String> localAddresses = const [],
}) => showDialog<void>(
  context: context,
  builder: (_) => _GroupMembersDialog(
    controller: controller,
    group: group,
    localAddresses: localAddresses,
  ),
);

/// Asks where a Transfer should land.
///
/// Returns the path, or null when the user backed out. The default comes from
/// the platform — Downloads on Windows, the app's own directory on Android —
/// and is editable, because a Device that only ever wrote to one folder would
/// be a Device that cannot file anything.
Future<String?> askForDirectory(
  BuildContext context, {
  required String title,
  String? initial,
  String? confirmLabel,
}) => showDialog<String>(
  context: context,
  builder: (_) => _DirectoryDialog(
    title: title,
    initial: initial ?? '',
    // Resolved inside the dialog rather than defaulted here: a default argument
    // cannot be a lookup, and the string has to come from the language on
    // screen.
    confirmLabel: confirmLabel,
  ),
);

// -------------------------------------------------------------------- pieces

/// A failure, where the flow happened.
///
/// [failure] is either an exception the layers below raised — described at
/// render time, so the sentence is in the language the window is showing — or a
/// sentence this dialog made up about its own fields, which is text already.
class _ErrorLine extends StatelessWidget {
  const _ErrorLine(this.failure);

  final Object? failure;

  @override
  Widget build(BuildContext context) {
    final failure = this.failure;
    if (failure == null) return const SizedBox.shrink();
    final message = failure is String
        ? failure
        : describeFailure(failure, AppLocalizations.of(context));
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      // A live region: the failure appears without the user moving focus,
      // and a screen reader should announce it when it does.
      child: Semantics(
        liveRegion: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.error_outline,
              size: 18,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(message)),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ rename

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.controller});

  final LocalTransferController controller;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final TextEditingController _alias = TextEditingController(
    text: widget.controller.self.alias,
  );
  Object? _failure;
  bool _busy = false;

  @override
  void dispose() {
    _alias.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await widget.controller.rename(_alias.text);
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failure = error;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.renameThisDevice),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _alias,
            autofocus: true,
            decoration: InputDecoration(
              labelText: l10n.factAlias,
              helperText: l10n.aliasHelper,
            ),
            onSubmitted: (_) {
              if (!_busy) unawaited(_save());
            },
          ),
          _ErrorLine(_failure),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : () => unawaited(_save()),
          child: Text(l10n.save),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ remark

/// The Remark editor: one field, saved straight into the profile.
///
/// There is no busy state and no error line because there is nothing to wait
/// for — a Remark is local profile data, not a negotiation with the peer —
/// and nothing the field can hold is refused: whatever is typed is sanitised
/// by the same rules an announced name gets, and blank clears.
class _PeerRemarkDialog extends StatefulWidget {
  const _PeerRemarkDialog({
    required this.controller,
    required this.peer,
    required this.initial,
  });

  final LocalTransferController controller;
  final Fingerprint peer;
  final String? initial;

  @override
  State<_PeerRemarkDialog> createState() => _PeerRemarkDialogState();
}

class _PeerRemarkDialogState extends State<_PeerRemarkDialog> {
  late final TextEditingController _remark = TextEditingController(
    text: widget.initial ?? '',
  );

  @override
  void dispose() {
    _remark.dispose();
    super.dispose();
  }

  void _save() {
    widget.controller.setPeerRemark(widget.peer, _remark.text);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.editRemark),
      content: TextField(
        controller: _remark,
        autofocus: true,
        decoration: InputDecoration(
          labelText: l10n.remarkFieldLabel,
          // `helperText` ellipsizes soft wraps unless `helperMaxLines` is
          // set; this sentence is long enough to need real wrapping, so it
          // goes through `helper`, a widget that wraps without a line cap.
          helper: Text(
            l10n.remarkHelper,
            style: Theme.of(context).inputDecorationTheme.helperStyle,
          ),
        ),
        onSubmitted: (_) => _save(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(onPressed: _save, child: Text(l10n.save)),
      ],
    );
  }
}

// ----------------------------------------------------------- manual address

class _ManualAddressDialog extends StatefulWidget {
  const _ManualAddressDialog({required this.controller});

  final LocalTransferController controller;

  @override
  State<_ManualAddressDialog> createState() => _ManualAddressDialogState();
}

class _ManualAddressDialogState extends State<_ManualAddressDialog> {
  final TextEditingController _address = TextEditingController();
  late final TextEditingController _port = TextEditingController(
    text: '$defaultSessionPort',
  );
  Object? _failure;
  bool _busy = false;

  @override
  void dispose() {
    _address.dispose();
    _port.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final port = int.tryParse(_port.text.trim());
    if (port == null) {
      setState(() => _failure = AppLocalizations.of(context).portIsANumber);
      return;
    }
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await widget.controller.connectTo(
        address: _address.text.trim(),
        port: port,
      );
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failure = error;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.manualAddressTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _address,
            autofocus: true,
            decoration: InputDecoration(
              labelText: l10n.fieldAddress,
              helperText: l10n.addressHelper,
            ),
          ),
          TextField(
            controller: _port,
            decoration: InputDecoration(labelText: l10n.fieldPort),
            keyboardType: TextInputType.number,
            onSubmitted: (_) {
              if (!_busy) unawaited(_connect());
            },
          ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(l10n.manualAddressNote),
          ),
          _ErrorLine(_failure),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : () => unawaited(_connect()),
          child: Text(l10n.connect),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------- connect by IP

class _ConnectByAddressDialog extends StatefulWidget {
  const _ConnectByAddressDialog({required this.controller});

  final LocalTransferController controller;

  @override
  State<_ConnectByAddressDialog> createState() =>
      _ConnectByAddressDialogState();
}

class _ConnectByAddressDialogState extends State<_ConnectByAddressDialog> {
  final TextEditingController _address = TextEditingController();
  Object? _failure;
  bool _busy = false;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await widget.controller.connectByAddress(address: _address.text);
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failure = error;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.connectByAddressTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _address,
            autofocus: true,
            decoration: InputDecoration(
              labelText: l10n.fieldIpAddress,
              helperText: l10n.addressHelper,
            ),
            keyboardType: TextInputType.url,
            onSubmitted: (_) {
              if (!_busy) unawaited(_connect());
            },
          ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(l10n.connectByAddressNote),
          ),
          _ErrorLine(_failure),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : () => unawaited(_connect()),
          child: Text(l10n.connect),
        ),
      ],
    );
  }
}

// -------------------------------------------------------- firewall offer

/// Offers to open the firewall ports once, at startup, when they are blocked.
///
/// Called by the shell after the first frame. The probe runs first and only a
/// [FirewallState.blocked] verdict opens the dialog: an open or inapplicable
/// answer settles the check without a word, and an unanswerable one is left
/// unsettled so the next launch asks again. Platforms without a firewall to
/// ask about, and Devices whose profile says the offer already ran, return
/// before anything is probed.
Future<void> offerFirewallIfBlocked(
  BuildContext context,
  LocalTransferController controller,
) async {
  if (controller.self.platform != DevicePlatform.windows ||
      controller.firewallCheckDone) {
    return;
  }
  final report = await probeHostFirewall(
    platform: controller.self.platform,
    programPath: Platform.resolvedExecutable,
    // The same answer the troubleshooting page gives: the bound port while
    // the server runs — a dynamic fallback is the port the links name — and
    // the preferred one while it has not started.
    linkPort: LinkTransfer.instance.port ?? defaultLinkTransferPort,
  );
  if (!context.mounted) return;
  switch (report.state) {
    case FirewallState.blocked:
      await showDialog<void>(
        context: context,
        builder: (_) => _FirewallOfferDialog(
          controller: controller,
          missing: report.missing,
        ),
      );
    case FirewallState.open:
    case FirewallState.unsupported:
      await controller.markFirewallCheckDone();
    case FirewallState.unknown:
      // Could not answer: the profile stays unsettled so the next launch
      // probes again rather than the offer never being made.
      break;
  }
}

/// The one-time offer itself.
///
/// 「暂不」 and a completed 「允许」 both settle the check — the offer is once
/// per install, and a user who wants it later still has the troubleshooting
/// page. The outcome of the UAC half is reported as a toast after the dialog
/// closes, the same words the troubleshooting page uses for the same results.
class _FirewallOfferDialog extends StatefulWidget {
  const _FirewallOfferDialog({required this.controller, required this.missing});

  final LocalTransferController controller;

  /// The ports no covering inbound allow rule was found for, spelled
  /// `TCP 47655` — shown so the user knows what is being let in.
  final List<String> missing;

  @override
  State<_FirewallOfferDialog> createState() => _FirewallOfferDialogState();
}

class _FirewallOfferDialogState extends State<_FirewallOfferDialog> {
  bool _busy = false;

  Future<void> _decline() async {
    await widget.controller.markFirewallCheckDone();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _allow() async {
    final l10n = AppLocalizations.of(context);
    // Taken before the awaits, for the same reason `guarded` takes it: the
    // dialog may be gone by the time the elevated half answers.
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    setState(() => _busy = true);
    final result = await openFirewallPorts(
      platform: widget.controller.self.platform,
      programPath: Platform.resolvedExecutable,
      // Only the bound port, like the troubleshooting page: the script always
      // writes the preferred 47657 too.
      linkPort: LinkTransfer.instance.port,
    );
    await widget.controller.markFirewallCheckDone();
    if (!mounted) return;
    Navigator.of(context).pop();
    if (overlay == null || result == FirewallOpenResult.unsupported) return;
    await TopToast.showIn(overlay, switch (result) {
      FirewallOpenResult.opened => l10n.troubleshootingFirewallOpened,
      FirewallOpenResult.cancelled => l10n.troubleshootingFirewallCancelled,
      _ => l10n.troubleshootingFirewallFailed,
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.firewallOfferTitle),
      content: Text(l10n.firewallOfferBody(widget.missing.join(', '))),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => unawaited(_decline()),
          child: Text(l10n.firewallOfferLater),
        ),
        FilledButton(
          onPressed: _busy ? null : () => unawaited(_allow()),
          child: Text(
            _busy
                ? l10n.troubleshootingOpeningFirewall
                : l10n.firewallOfferAllow,
          ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ sending

/// Asks for the path of a file, then offers it to [to].
///
/// A path rather than a picker: this build ships no plugins, and a native file
/// dialog per platform is a different piece of work — so the field says so
/// instead of looking like a Browse button that does nothing.
class _SendFileDialog extends StatefulWidget {
  const _SendFileDialog({
    required this.controller,
    required this.to,
    required this.name,
  });

  final LocalTransferController controller;

  /// The Device the file is for.
  final Fingerprint to;

  /// What to call that Device in the title.
  final String name;

  @override
  State<_SendFileDialog> createState() => _SendFileDialogState();
}

class _SendFileDialogState extends State<_SendFileDialog> {
  final TextEditingController _path = TextEditingController();
  Object? _failure;
  bool _busy = false;

  @override
  void dispose() {
    _path.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final l10n = AppLocalizations.of(context);
    final path = _path.text.trim();
    final file = File(path);
    if (path.isEmpty || !file.existsSync()) {
      setState(() => _failure = l10n.noSuchFile(path));
      return;
    }
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await widget.controller.sendFile(file, to: widget.to);
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failure = error;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.sendFileTitle(widget.name)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _path,
            autofocus: true,
            decoration: InputDecoration(
              labelText: l10n.fieldPath,
              helperText: l10n.pathHelper,
            ),
            onSubmitted: (_) {
              if (!_busy) unawaited(_send());
            },
          ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            // Said plainly because the alternative — an empty field with no
            // explanation — reads as a broken Browse button.
            child: Text(l10n.noFileBrowserNote),
          ),
          _ErrorLine(_failure),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : () => unawaited(_send()),
          child: Text(l10n.send),
        ),
      ],
    );
  }
}

// -------------------------------------------------------------- destination

class _DirectoryDialog extends StatefulWidget {
  const _DirectoryDialog({
    required this.title,
    required this.initial,
    required this.confirmLabel,
  });

  final String title;
  final String initial;

  /// What the confirm button says, or null to use the standard wording.
  final String? confirmLabel;

  @override
  State<_DirectoryDialog> createState() => _DirectoryDialogState();
}

class _DirectoryDialogState extends State<_DirectoryDialog> {
  late final TextEditingController _path = TextEditingController(
    text: widget.initial,
  );
  Object? _failure;

  @override
  void dispose() {
    _path.dispose();
    super.dispose();
  }

  /// Opens the platform's own folder chooser and puts what it returned in the
  /// field.
  ///
  /// The field stays editable: the chooser cannot reach a network share the
  /// user has not mounted, and a destination that could only be set by
  /// clicking would be one that cannot be set at all for those. So this is an
  /// addition to typing, not a replacement for it.
  Future<void> _browse() async {
    final chosen = await PickerResolution.picker.directory();
    if (!mounted || chosen == null) return;
    _path.text = chosen;
  }

  void _accept() {
    final path = _path.text.trim();
    if (path.isEmpty) {
      setState(() => _failure = AppLocalizations.of(context).folderRequired);
      return;
    }
    Navigator.of(context).pop(path);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _path,
            autofocus: true,
            decoration: InputDecoration(
              labelText: l10n.fieldFolder,
              helperText: l10n.folderHelper,
            ),
            onSubmitted: (_) => _accept(),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => unawaited(_browse()),
              icon: const Icon(Icons.folder_open_outlined, size: 18),
              label: Text(l10n.browseFolder),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(l10n.folderNote),
          ),
          _ErrorLine(_failure),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _accept,
          child: Text(widget.confirmLabel ?? l10n.acceptIntoFolder),
        ),
      ],
    );
  }
}

// -------------------------------------------------------------------- groups

/// Every Device in the Owner Group except this one, as a [PeerView] list.
///
/// The roster a group is picked from and a member is added from — the same
/// membership rule the controller applies, surfaced so a dialog can show it.
List<PeerView> _groupCandidates(
  LocalTransferController controller,
  GroupView? exclude,
) {
  final self = controller.self.fingerprint;
  return [
    for (final peer in controller.peers)
      if (peer.isInGroup &&
          peer.fingerprint != self &&
          !(exclude?.members.contains(peer.fingerprint) ?? false))
        peer,
  ];
}

class _CreateGroupDialog extends StatefulWidget {
  const _CreateGroupDialog({required this.controller});

  final LocalTransferController controller;

  @override
  State<_CreateGroupDialog> createState() => _CreateGroupDialogState();
}

class _CreateGroupDialogState extends State<_CreateGroupDialog> {
  final TextEditingController _name = TextEditingController();
  final Set<Fingerprint> _members = {};
  Object? _failure;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final l10n = AppLocalizations.of(context);
    if (_name.text.trim().isEmpty) {
      setState(() => _failure = l10n.groupNameRequired);
      return;
    }
    if (_members.isEmpty) {
      setState(() => _failure = l10n.groupNoMembers);
      return;
    }
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await widget.controller.createGroup(name: _name.text, members: _members);
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failure = error;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final candidates = _groupCandidates(widget.controller, null);
    return AlertDialog(
      title: Text(l10n.createGroupTitle),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              decoration: InputDecoration(
                labelText: l10n.fieldGroupName,
                helperText: l10n.groupNameHint,
              ),
              onSubmitted: (_) {
                if (!_busy) unawaited(_create());
              },
            ),
            const SizedBox(height: 12),
            Text(
              l10n.groupMembersField,
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 4),
            Text(
              l10n.groupMembersHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            if (candidates.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(l10n.groupNoCandidates),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final peer in candidates)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(peer.displayName),
                        // An online member needs no footnote; an offline
                        // one says when it was last seen, the same reading
                        // the conversation list gives it.
                        subtitle: peer.presence == PeerPresence.online
                            ? null
                            : Text(labelForPeerPresence(peer, l10n)),
                        value: _members.contains(peer.fingerprint),
                        onChanged: _busy
                            ? null
                            : (checked) => setState(() {
                                if (checked ?? false) {
                                  _members.add(peer.fingerprint);
                                } else {
                                  _members.remove(peer.fingerprint);
                                }
                              }),
                      ),
                  ],
                ),
              ),
            _ErrorLine(_failure),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy || candidates.isEmpty
              ? null
              : () => unawaited(_create()),
          child: Text(l10n.groupCreate),
        ),
      ],
    );
  }
}

class _GroupRenameDialog extends StatefulWidget {
  const _GroupRenameDialog({required this.controller, required this.group});

  final LocalTransferController controller;
  final GroupView group;

  @override
  State<_GroupRenameDialog> createState() => _GroupRenameDialogState();
}

class _GroupRenameDialogState extends State<_GroupRenameDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.group.name,
  );
  Object? _failure;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    if (_name.text.trim().isEmpty) {
      setState(() => _failure = l10n.groupNameRequired);
      return;
    }
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await widget.controller.renameGroup(widget.group.id, _name.text);
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failure = error;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.groupRename),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            decoration: InputDecoration(
              labelText: l10n.fieldGroupName,
              helperText: l10n.groupNameHint,
            ),
            onSubmitted: (_) {
              if (!_busy) unawaited(_save());
            },
          ),
          _ErrorLine(_failure),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : () => unawaited(_save()),
          child: Text(l10n.save),
        ),
      ],
    );
  }
}

class _GroupMembersDialog extends StatefulWidget {
  const _GroupMembersDialog({
    required this.controller,
    required this.group,
    this.localAddresses = const [],
  });

  final LocalTransferController controller;
  final GroupView group;

  /// This Device's own addresses, shown beside its name in the roster.
  final List<String> localAddresses;

  @override
  State<_GroupMembersDialog> createState() => _GroupMembersDialogState();
}

class _GroupMembersDialogState extends State<_GroupMembersDialog> {
  bool _busy = false;
  Object? _failure;

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await action();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failure = error;
        });
        return;
      }
    }
    // A successful change is also a rebuild: the roster on screen is the
    // controller's current record of the group, not the snapshot the dialog
    // was opened with.
    if (mounted) setState(() => _busy = false);
  }

  /// The address a member was last seen at. This Device has no PeerView of
  /// its own, so its row reads the platform-reported local addresses instead.
  String? _addressOf(Fingerprint member) {
    if (member == widget.controller.self.fingerprint) {
      final addresses = widget.localAddresses;
      return addresses.isEmpty ? null : addresses.join(' · ');
    }
    for (final peer in widget.controller.peers) {
      if (peer.fingerprint == member) return peer.address;
    }
    return null;
  }

  Widget _memberTile(
    Fingerprint member,
    GroupView group,
    Fingerprint self,
    AppLocalizations l10n,
  ) {
    var label = describeGroupMember(member, widget.controller);
    if (member == self) label = '$label · ${l10n.groupMemberSelf}';
    if (member == group.creator) label = '$label · ${l10n.groupMemberCreator}';
    final address = _addressOf(member);
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text(label),
      subtitle: address == null ? null : Text(address),
      trailing: group.isCreator && !group.dissolved && member != self
          ? IconButton(
              tooltip: l10n.groupRemoveMemberTooltip(
                describeGroupMember(member, widget.controller),
              ),
              icon: const Icon(Icons.person_remove_outlined),
              onPressed: _busy
                  ? null
                  : () => unawaited(
                      _remove(
                        member,
                        describeGroupMember(member, widget.controller),
                      ),
                    ),
            )
          : null,
    );
  }

  Future<void> _remove(Fingerprint member, String name) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.groupRemoveMember),
        content: Text(l10n.groupMemberRemoveConfirm(name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: destructiveFilledStyle(dialogContext),
            child: Text(l10n.groupRemoveMember),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(
      () => widget.controller.removeGroupMember(widget.group.id, member),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // The dialog lives in the Navigator's overlay, outside the
    // ControllerScope subtree — so the controller's `changes` stream is
    // subscribed here directly: a management operation landing from another
    // member rebuilds the roster instead of leaving the snapshot stale.
    return StreamBuilder<void>(
      stream: widget.controller.changes,
      builder: (context, _) => _buildDialog(context, l10n),
    );
  }

  Widget _buildDialog(BuildContext context, AppLocalizations l10n) {
    final controller = widget.controller;
    // The snapshot the dialog was opened with goes stale the moment a
    // management operation lands — a member added or removed changes the
    // record, and this Device's current view of it is the controller's.
    var group = widget.group;
    for (final candidate in controller.groups) {
      if (candidate.id == group.id) {
        group = candidate;
        break;
      }
    }
    final manageable = group.isCreator && !group.dissolved;
    final self = controller.self.fingerprint;
    final members = group.members.toList()
      ..sort((a, b) {
        if (a == self) return -1;
        if (b == self) return 1;
        return describeGroupMember(a, controller).toLowerCase().compareTo(
          describeGroupMember(b, controller).toLowerCase(),
        );
      });
    final candidates = _groupCandidates(controller, group);
    return AlertDialog(
      title: Text(l10n.groupMembersTitle),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final member in members)
                    _memberTile(member, group, self, l10n),
                ],
              ),
            ),
            if (manageable && candidates.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                l10n.groupAddMembers,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final peer in candidates)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(peer.displayName),
                        subtitle: peer.presence == PeerPresence.online
                            ? null
                            : Text(labelForPeerPresence(peer, l10n)),
                        trailing: IconButton(
                          tooltip: l10n.groupAddMemberTooltip(peer.displayName),
                          icon: const Icon(Icons.person_add_alt_outlined),
                          onPressed: _busy
                              ? null
                              : () => unawaited(
                                  _run(
                                    () => widget.controller.addGroupMembers(
                                      widget.group.id,
                                      {peer.fingerprint},
                                    ),
                                  ),
                                ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            _ErrorLine(_failure),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.close),
        ),
      ],
    );
  }
}
