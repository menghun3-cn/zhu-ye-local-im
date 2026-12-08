# Agent Note: Group chat as a named subset of the Owner Group

Status: implemented

## Problem

The app had only one conversation shape: a Session between two Devices. Users asked for group chat — several Devices in one conversation, with @-mentions and delivery to members that are offline when the message is sent. The trust question dominated the design: this app's only trust boundary is the Owner Group (devices that paired on the LAN or tailnet), and there is no cross-owner invitation machinery. A "group" had to be defined inside that boundary or not at all.

## Decision

A group is a **named subset of the Owner Group roster**. No new trust machinery: every member can already hold a Session with every other member, so a group message is a fan-out of ordinary Transfers — one per reachable member — each carrying a `GroupChatEnvelope` (group id, sender-minted message id, inner `PayloadKind`, inline body, mentions) inside a `PayloadKind.group` Transfer. Management operations (create, rename, add, remove, dissolve) travel as `PayloadKind.groupCtl` Transfers whose body is a `GroupOp`: a full resulting-state snapshot with a creator-incremented `seq`, so every member converges by applying only newer snapshots. Both kinds are gated by a handshake capability flag (`PeerHandshake.groups`, wire key `gc`), the same pattern `keepAlive` uses, so older builds never misdecode them. The flag is also sealed: `SessionConfirmMessage` carries `keepAlive`/`groups`, and `_confirm`/`_awaitConfirm` fail the handshake when the sealed flags disagree with what the peer announced in Hello — a middlebox cannot silently downgrade `gc` to false. Peers too old to send flags are accepted, keeping the rollout one-directional.

**Creator-only management.** The creator alone may create, rename, add, remove and dissolve; members chat and @-mention. The rule is enforced twice: the management APIs refuse non-creators, and `_applyGroupOp` drops any operation whose actor is not the recorded creator. The single exception is `leaveGroup`: any non-creator member may announce its own departure, and receivers accept it only when the op's actor is the authenticated peer and the roster is exactly the old one minus that actor (`_isMemberLeaveOp`).

**Member boundary on the wire.** An inbound group offer is accepted only when the sender is still in the roster and the recipient is too; `mentions` are intersected with the roster and re-verified against the text, `groupId` must be the 32-hex id this build mints, and rosters, envelopes and pending entries all reject shapes past `kMaxGroupMembers` (64). Operation actors are cross-checked against the Session-authenticated peer, so a member cannot forge the creator.

**History and identity.** Group messages persist as ordinary `MessageRecord`s keyed by `groupMessageHandle(group, author, messageId)`; `TransferView.peer` is the *author* for group messages and `TransferView.group` names the conversation. Unread counts, read marks, last-conversation and clear/delete all moved to string conversation keys (`peer.hex` or `g:<groupId>` via `groupConversationKey`).

**Offline outbox.** A member with no capable Session — or whose send's `TransferOutcome` comes back anything but `TransferCompleted` — gets a `GroupPendingMessage` instead of a bare Transfer; `_flushGroupOutbox` delivers owed entries when a Session is adopted, and the 2-second reconnect sweep retries flushes so a transient send failure does not wait for a reconnect that may never come. `TransferRejected` is terminal and does not requeue. Bounds: 100 distinct messages per group, 7-day TTL, 10 flush attempts; overflow and exhausted sends leave a `sys:` system line in the group conversation, and a queued view reports `groupOwed` — the number of member copies still undelivered — so a partial fan-out stays visible. New members see only messages after they join; dissolved groups keep read-only history; removed members learn their removal because `_broadcastGroupOp` also notifies the *previous* roster, and `groupCtl` outbox entries are exempt from the membership/dissolved prune rules that would otherwise silence the correction itself. Clearing a group's conversation deletes only chat entries — pending `groupCtl` corrections survive.

**@-mentions** are typed `@alias` in the composer and resolved by `mentionsInGroupText` against each member's announced names; the envelope carries the resolved Fingerprints, and receivers mark `mentionsMe`. Matching is whole-token: `isMentionNameChar`/`mentionTokenRanges` treat ASCII word characters plus CJK ideographs, kana and hangul as name characters, so `@小明。` and `@Alice` match while `mail@alice` and `@小明你好` do not — the same functions drive the composer's resolution and the bubble's highlighting.

## Alternatives considered

- **A dedicated relay/multicast transport.** One Device relays group traffic to the others. Rejected: a single point of failure and forwarding semantics for a LAN app whose Sessions are already cheap; fan-out over existing Sessions reuses offer/accept/verified/digest unchanged.
- **Cross-owner groups with invite/admission protocol.** Rejected for v1: the app has no cross-owner trust at all — pairing *is* Owner Group membership — so strangers cannot hold Sessions. Building invitation, admission and kick-out would be a new trust protocol, not a feature.
- **Pseudo-group (multi-select send).** Rejected: receivers still see private chats, with no shared history, membership or management semantics.
- **Per-member mutable roster log.** Rejected in favour of `GroupOp` full snapshots: a versioned log needs merge rules for concurrent edits; a seq-gated snapshot converges by replacement and cannot disagree.
- **Anyone-can-manage.** Considered mid-design and rejected by the user: creator-only keeps one authority for membership and name, matching how the Owner Group itself treats its roster.

## Consequences

- Group messages cost one Transfer per member per message; file/image fan-out opens one source per member (`ChunkedFileByteSource` per engine), so large files to large groups are N× bandwidth — acceptable on LAN, noted for future work.
- A removed or dissolved member's correction depends on the `groupCtl` outbox exemption; the codec and the convergence tests pin the behaviour.
- Wire compatibility is one-directional: new builds understand `group`/`groupCtl`, gated by `PeerHandshake.groups` (`gc`). A member on an older build advertises no capability, so the sender treats it as unreachable — its copies queue in the outbox and eventually drop with a `sys:` notice rather than being misdecoded. Mixed-version groups therefore deliver only to capable members.
- `MessageRecord`, `StoredConversation` and the outbox gained `group`/`mentions` fields; the store format is extended, not migrated — pre-group installs decode with the fields absent.

## Testing

- `test/group/group_codec_test.dart`: envelope/op/pending-message round-trips and malformed-input rejection (bad group ids, oversized rosters, leave events), mention-token boundary cases across latin/CJK, conversation-key helpers.
- `test/app/app_controller_test.dart` `group chat` group: three-Device convergence, fan-out with mention marking and the sender's single collapsed copy, creator-only enforcement through rename/remove/dissolve, member leave convergence, and the offline-queue → reconnect flush path over real loopback Sessions.
