# Agent Note: AI polish in the composer, on a configurable default model

Status: implemented

English | [中文](2026-12-10-ai-polish-in-the-composer.zh.md)

## Problem

The AI stack — providers, routing groups, the local gateway — had no consumer
inside the app: it only served external OpenAI-compatible tools through
`/v1/chat/completions`. The first in-app use is polishing the message draft
before it is sent, and two decisions had to be made. Which model answers,
when the gateway exposes every enabled `provider/model` plus every
`group/<id>` and a per-message picker is configuration masquerading as
composition? And what happens to the answer, when a rewrite applied
silently is a rewrite the user undoes by retyping?

## Decision

A `ComposerTool` (the `auto_awesome` glyph, matching the AI tab) sits in the
composer's tool row immediately right of the folder tool.
`ConversationView` owns the whole flow: `AiRuntime.polishText(source)` sends
the draft through `AiRouter.chat`, non-streamed, under a system prompt that
demands the polished text and nothing else — the built-in
`aiPolishSystemPrompt` unless `AiConfig.polishPrompt` carries a custom one,
edited on the same 设置 tab; the reply is shown in an
`AlertDialog` as selectable text, and only 替换 writes it back into the
message controller with the caret at the end. Every failure is a top toast —
`AiNoModelException` (nothing exposed) and `AiRequestException` get distinct
sentences — and the draft is untouched on any of them. From the tap until
the preview dialog closes the composer is frozen: the tool greys out, the
field goes read-only (the claimed paste and line-break chords check the
same flag, because a read-only `TextField` does not stop them writing the
controller), the send rests (a send would clear the box the 替换 is about
to fill), and drops are refused. On an empty box the tool is disabled
outright — the rewrite replaces the whole draft, so edits made during the
wait would be silently overwritten. A draft holding staged attachments is
disabled the same way since
[attachments sit inside the composer text](2026-12-11-attachments-sit-inside-the-composer-text.md):
a rewrite has no honest way to say where a file sat inside the text, so the
tool rests and `_polishDraft` refuses outright. A reply that arrives after the user
switched tabs or covered the route is discarded with a toast rather than
popped over the wrong surface (the `Visibility.of`/`isCurrentOf` pair the
`DropTarget` already uses), and the write-back itself re-checks that the
box still holds the snapshot it polished.

Which model answers lives in `AiConfig.defaultModel` — a `provider/model` or
`group/<id>` reference, absent meaning automatic — edited on a new fifth
`AiPage` tab, 设置, whose dropdown lists `exposedModelRefs()` plus 自动.
`aiPolishModelRef` resolves it: the configured reference wins while it still
resolves (a disabled or deleted model falls back rather than failing every
polish), automatic prefers the first `group/` — a group is the
configuration's own failover answer — then the first exposed provider
model, then null. `AiRuntime` reaches the composer by explicit parameter
threading (`HomeShell` → `ConversationsPage`/`MyPage` → `ConversationView`,
`ConversationPage`), the same road `defaultIncomingDirectory` already takes.

## Alternatives considered

**Replace the draft directly, no preview.** Rejected by the requester: the
model's rewrite is a proposal, and an unasked edit is one the user has to
undo by retyping. The dialog also makes the polish copyable before it is
committed.

**A per-message model picker.** Rejected: which model serves a feature is
configuration, not composition; a persisted default plus automatic fallback
answers it once.

**Trying every exposed reference until one answers.** Rejected: slow, and
each failed attempt may still bill; routing groups already encode the
failover the user configured, which is what automatic prefers.

**An `InheritedWidget` scope for `AiRuntime`.** Rejected: the codebase passes
seams explicitly, and a scope above the shell would not reach pushed routes
like `ConversationPage` anyway — the parameter chain is the honest road.

**Hiding the button when AI is absent or greyed with no recourse.** Rejected:
`ComposerTool`'s disabled state cannot be tapped, so "greyed plus a hint"
cannot both hold; the shipped shape keeps the tool live and lets the tap
announce the missing configuration as a toast.

## Consequences

- `providers.json` gains optional `defaultModel` and `polishPrompt`; absent
  or empty means automatic / built-in default, and a stale value falls back
  rather than failing the feature.
- `AiPage` is five tabs; `_settingsPane` is the first consumer-side
  configuration — the four above it configure the upstreams.
- The built-in polish prompt asks for same-language output; it is the
  feature's default contract, pinned by `test/ai/text_polish_test.dart`.
  A custom `polishPrompt` replaces it wholesale — the "output only the
  polished text" guarantee then belongs to whoever wrote the prompt.
- In-app chat and smart replies remain absent by design — this note covers
  the first consumer only.

## Testing

`test/ai/text_polish_test.dart` covers reference resolution — group
preference, the configured default, stale and unparseable fallbacks, the
empty case — and the request contract against a fake transport: the system
prompt and draft shape, the trimmed reply, and the no-model and empty-reply
errors. `test_flutter/ui/composer_polish_test.dart` pins the tool's states
and the frozen-draft contract: with `inputEnabled` false neither the send
button nor Enter asks `onSend`, and the field is read-only.
