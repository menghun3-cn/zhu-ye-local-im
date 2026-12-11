import 'package:flutter/material.dart';

import '../app/app.dart';
import '../core/core.dart';
import 'controller_scope.dart';
import 'dialogs.dart';
import 'feedback.dart';
import 'l10n/generated/app_localizations.dart';
import 'widgets.dart';

/// The three-dot menu shared by the compact conversation header and the
/// full-window conversation route.
///
/// Trust is offered only while the peer is still known. Clearing is always
/// offered: it is a fact about this Device's own history, and it does not need
/// the other Device to be on the network.
class ConversationMenuButton extends StatelessWidget {
  const ConversationMenuButton({
    super.key,
    required this.peer,
    this.color,
    this.iconSize = 24,
  });

  final Fingerprint peer;
  final Color? color;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final controller = ControllerScope.of(context);
    final known = _peerOf(controller);
    return PopupMenuButton<_ConversationAction>(
      icon: Icon(Icons.more_horiz, size: iconSize, color: color),
      onSelected: (action) => _choose(context, controller, known, action),
      itemBuilder: (context) {
        final l10n = AppLocalizations.of(context);
        return [
          if (known != null)
            PopupMenuItem(
              value: _ConversationAction.toggleFavorite,
              child: Text(
                known.isFavorite ? l10n.stopTrustingDevice : l10n.trustDevice,
              ),
            ),
          PopupMenuItem(
            value: _ConversationAction.editRemark,
            child: Text(l10n.editRemark),
          ),
          PopupMenuItem(
            value: _ConversationAction.clearConversation,
            child: Text(l10n.clearConversation),
          ),
        ];
      },
    );
  }

  PeerView? _peerOf(LocalTransferController controller) {
    for (final candidate in controller.peers) {
      if (candidate.fingerprint == peer) return candidate;
    }
    return null;
  }

  Future<void> _choose(
    BuildContext context,
    LocalTransferController controller,
    PeerView? known,
    _ConversationAction action,
  ) async {
    switch (action) {
      case _ConversationAction.toggleFavorite:
        if (known != null) {
          controller.setFavorite(peer, value: !known.isFavorite);
        }
        return;
      case _ConversationAction.editRemark:
        // Offered for every peer, known to the peer list or not: a Remark is
        // keyed by Fingerprint and needs nothing the other Device says.
        await showPeerRemarkDialog(
          context,
          controller,
          peer: peer,
          initial: known?.remark,
        );
        return;
      case _ConversationAction.clearConversation:
        final l10n = AppLocalizations.of(context);
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(l10n.clearConversationConfirmTitle),
            content: Text(l10n.clearConversationConfirmBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: destructiveFilledStyle(dialogContext),
                child: Text(l10n.clearConversationConfirmAction),
              ),
            ],
          ),
        );
        if (confirmed == true) {
          await controller.clearConversation(peer);
        }
        return;
    }
  }
}

enum _ConversationAction { toggleFavorite, editRemark, clearConversation }

/// The three-dot menu a group conversation's header offers.
///
/// The peer menu's group counterpart: trust and remark are facts about a
/// Device and have no meaning for a group, while the management actions —
/// rename, members, dissolve — belong to the creator alone, exactly as the
/// controller enforces them. Clearing and deleting are always offered: they
/// are facts about this Device's own copy of the conversation.
class GroupConversationMenuButton extends StatelessWidget {
  const GroupConversationMenuButton({
    super.key,
    required this.groupId,
    this.color,
    this.iconSize = 24,
    this.localAddresses = const [],
  });

  /// The group this menu manages.
  final String groupId;
  final Color? color;
  final double iconSize;

  /// This Device's own addresses, shown beside its name in the member list.
  final List<String> localAddresses;

  @override
  Widget build(BuildContext context) {
    final controller = ControllerScope.of(context);
    final group = _groupOf(controller);
    return PopupMenuButton<_GroupAction>(
      icon: Icon(Icons.more_horiz, size: iconSize, color: color),
      onSelected: (action) => _choose(context, controller, group, action),
      itemBuilder: (context) {
        final l10n = AppLocalizations.of(context);
        final manageable = group != null && group.isCreator && !group.dissolved;
        // Leaving is the member's own exit: the creator's is dissolving,
        // which is why the two never appear together.
        final canLeave = group != null && !group.isCreator && !group.dissolved;
        return [
          if (manageable) ...[
            PopupMenuItem(
              value: _GroupAction.rename,
              child: Text(l10n.groupRename),
            ),
            PopupMenuItem(
              value: _GroupAction.manageMembers,
              child: Text(l10n.groupManageMembers),
            ),
            PopupMenuItem(
              value: _GroupAction.dissolve,
              child: Text(l10n.groupDissolve),
            ),
          ] else if (group != null && !group.dissolved)
            // The roster is a fact every member may see; only the actions
            // on it are the creator's.
            PopupMenuItem(
              value: _GroupAction.manageMembers,
              child: Text(l10n.groupMembersTitle),
            ),
          if (canLeave)
            PopupMenuItem(
              value: _GroupAction.leave,
              child: Text(l10n.groupLeave),
            ),
          PopupMenuItem(
            value: _GroupAction.clearConversation,
            child: Text(l10n.clearConversation),
          ),
          PopupMenuItem(
            value: _GroupAction.delete,
            child: Text(l10n.deleteConversation),
          ),
        ];
      },
    );
  }

  GroupView? _groupOf(LocalTransferController controller) {
    for (final group in controller.groups) {
      if (group.id == groupId) return group;
    }
    return null;
  }

  Future<void> _choose(
    BuildContext context,
    LocalTransferController controller,
    GroupView? group,
    _GroupAction action,
  ) async {
    final l10n = AppLocalizations.of(context);
    switch (action) {
      case _GroupAction.rename:
        if (group == null) return;
        await showGroupRenameDialog(context, controller, group: group);
        return;
      case _GroupAction.manageMembers:
        if (group == null) return;
        await showGroupMembersDialog(
          context,
          controller,
          group: group,
          localAddresses: localAddresses,
        );
        return;
      case _GroupAction.dissolve:
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(l10n.groupDissolveConfirmTitle),
            content: Text(l10n.groupDissolveConfirmBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: destructiveFilledStyle(dialogContext),
                child: Text(l10n.groupDissolveConfirmAction),
              ),
            ],
          ),
        );
        if (confirmed == true && context.mounted) {
          await guarded(context, () => controller.dissolveGroup(groupId));
        }
        return;
      case _GroupAction.leave:
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(l10n.groupLeaveConfirmTitle),
            content: Text(l10n.groupLeaveConfirmBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: destructiveFilledStyle(dialogContext),
                child: Text(l10n.groupLeaveConfirmAction),
              ),
            ],
          ),
        );
        if (confirmed == true && context.mounted) {
          await guarded(context, () => controller.leaveGroup(groupId));
        }
        return;
      case _GroupAction.clearConversation:
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(l10n.clearConversationConfirmTitle),
            content: Text(l10n.clearConversationConfirmBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: destructiveFilledStyle(dialogContext),
                child: Text(l10n.clearConversationConfirmAction),
              ),
            ],
          ),
        );
        if (confirmed == true && context.mounted) {
          await guarded(
            context,
            () => controller.clearGroupConversation(groupId),
          );
        }
        return;
      case _GroupAction.delete:
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(l10n.deleteGroupConfirmTitle),
            content: Text(l10n.deleteGroupConfirmBody),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: destructiveFilledStyle(dialogContext),
                child: Text(l10n.deleteConversation),
              ),
            ],
          ),
        );
        if (confirmed == true && context.mounted) {
          await guarded(
            context,
            () => controller.deleteGroupConversation(groupId),
          );
        }
        return;
    }
  }
}

enum _GroupAction {
  rename,
  manageMembers,
  dissolve,
  leave,
  clearConversation,
  delete,
}
