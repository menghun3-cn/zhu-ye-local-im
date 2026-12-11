# Agent Note: The group member list marks the owner and shows addresses

Status: implemented

## Problem

The group member dialog listed every member by name alone. Two facts a reader
naturally wants were missing: which member created the group (the owner whose
seat alone may rename, change membership, or dissolve), and where each member
is reachable on the LAN — the address a direct conversation with that Device
would use.

## Decision

`GroupView` gains a `creator` field, populated from `GroupRecord.creator` in
the controller's `groups` getter, so the member dialog can compare each roster
entry against it without re-reading records. The dialog's member row appends a
localized `groupMemberCreator` label ("Owner" / "群主") beside the existing
"this Device" marker, and gains a subtitle with the member's address: the
`PeerView.address` of last contact for other members, and the platform-reported
`localAddresses` for this Device, which has no PeerView of its own. The address
list is threaded from `PlatformSeams` through `HomeShell` → `ConversationsPage`
→ `_PaneHeader` → `GroupConversationMenuButton` → `showGroupMembersDialog`.

## Alternatives considered

**A separate owner badge widget.** Rejected: the row already concatenates
"this Device" into the title text; a second badge style for one word would
cost more visual machinery than the fact is worth, and the subtitle slot was
free for the address.

**Resolve the creator inside the dialog from `GroupRecord`.** Rejected: the
dialog only holds a `GroupView`; reaching into controller internals for the
record would duplicate the mapping the `groups` getter already performs.

**Show every address a member was seen at.** Rejected: `PeerView` collapses
discovery to the single `address` used for the Session; listing historical
addresses would need a new view field for a marginal gain.

## Consequences

- The roster is self-describing: owner, self, and reachability are visible in
  one glance, in both locales.
- Members never seen by this Device (or whose PeerView lacks an address) show
  no subtitle rather than a placeholder.
- `localAddresses` defaults to an empty list at every hop, so callers that do
  not wire it (tests, other surfaces) degrade to hiding only this Device's
  address.
