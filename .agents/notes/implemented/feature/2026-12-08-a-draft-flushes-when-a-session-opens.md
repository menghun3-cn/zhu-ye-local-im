# Agent Note: a draft flushes itself when a Session opens

Status: implemented

English | [中文](2026-12-08-a-draft-flushes-when-a-session-opens.zh.md)

## Problem

[The draft note](2026-11-12-an-offline-send-waits-as-a-draft.md) left one
manual step in an otherwise automatic road: a message queued while the
peer had no Session waited for a tap on the resend marker. The Session
sweep reconnects on its own within seconds, so the common case — a peer
that was briefly away — asked the user to press 重发 for a message the
app could already have carried the moment the link returned. Everything
needed to deliver was kept; only the trigger was missing.

## Decision

**Session adoption is the trigger.** `_adopt` is the one place every road
that opens a Session ends — the sweep's redial, a pairing that just
committed, a connect by hand, an incoming dial — so it now calls
`_flushUnsent(peer)`. The flush walks `_unsent` for that peer oldest-first
and routes each draft through `_deliverUnsent`, the same doors
`resendMessage` takes. A draft that still cannot go — its file has moved,
the Session died mid-pass — stays queued exactly as a failed manual resend
leaves it: for the next Session, or for the next tap.

**The queue itself is the written order.** `_unsent` is kept sorted by
`UnsentMessage.at` — the moment the send was attempted — through
`_insertUnsent`, which every entrance uses: a fresh queue, a history
reload (so a file an older build appended failed resends to the tail
still reads back in order), and nothing else. A resend that fails puts
its draft back in the slot it left rather than appending, because a retry
is not a re-write and must not pass the older drafts the flush delivers
first. Written order is therefore a property of the list, not of the
order one particular pass happened to see.

**Draft deliveries take turns per peer.** `_inSendTurn` chains a flush
and a manual resend behind `_sendTurns[peer]`, so a Session blinking up
while the user taps 重发 cannot carry the same draft twice or let a later
draft pass an earlier one still in flight. The chain keeps a settled copy
of each turn, so one refused send does not poison the sends queued behind
it, while the caller still gets the real result. `resendMessage` treats
a draft that is no longer queued as nothing to do rather than an error:
the flush or an earlier resend already carried it, or it was deleted,
and a stale bubble must not turn that into a failure the user never
caused. It is now simply the manual road, taken for what the automatic
pass could not deliver.

Sends that are not drafts — the composer, a forward — do not join the
turn queue. They are asked for *now*, and their offers order against the
flush's by call order like any other send; what the queue exists to
protect is the older debt, which only drafts carry.

## Alternatives considered

**Poll on a timer instead of the Session event.** Rejected: the Session
is the exact condition a draft waits for, and `_adopt` is the one place
that knows it happened. A timer would either fire into a still-absent
Session or delay a delivery the link could already carry.

**Flush on the peer's presence beacon rather than its Session.**
Rejected: a beacon announces that a Device is around, not that it can
take an offer. Only an established Session carries a Transfer, so
presence would fire the flush into the same refusal that queued the
draft.

**Serialize every send per peer, drafts included.** Rejected for this
change: fresh sends are already ordered by their callers awaiting each
other, and the queue exists for the two roads that can owe the same
draft — the flush and the tap — not for sends that were never queued.

**Drop a draft whose file is gone.** Rejected: it is the user's message,
and "the file moved" is not the same as "never sent". The draft stays
queued and marked, which is also what keeps the manual resend reachable.

## Consequences

**Bought.** An offline message now arrives on its own once the peer is
back — no tap, no toast — including after a restart, because persisted
drafts flush on the Session that follows. Drafts owed to one peer keep
their written order, the send turn keeps a draft from being carried
twice within a run, and the resend marker remains as the honest fallback
for what the automatic pass could not deliver. Two honest limits: a
crash in the window between a draft's delivery and the history write at
the end of the pass can redeliver it after restart — the same exposure
a manual resend always had — and "at most once" is a property of the
send turn, not of the disk.

**Cost.** `_adopt` gained a side effect: every Session establishment
schedules a pass over that peer's drafts, which is cheap when none are
owed. A draft whose file is gone retries once per Session establishment
and fails the same way each time — bounded, quiet, and still one tap away
from a real answer. The pass checks a draft is still queued before its
send begins; a draft deleted while its own send is already in flight is
still carried, because an offer handed to the engine cannot be recalled —
deletion stops what has not started, not what has.

**Testing.** `test/app/app_controller_test.dart`'s `unsent messages`
group pins it against real paired Devices: delivery without a resend,
written order across two file drafts — including after a failed manual
resend, which must not jump a draft behind its elder — exactly-once when
a manual resend races the flush, a restored draft flushing on the Session
that follows a restart, and a missing file staying queued until restored
and resent by hand.
