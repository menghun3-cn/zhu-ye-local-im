# Agent Note: Drop the OpenCode Zen built-in seed

Status: implemented

English | [中文](2026-12-10-drop-opencode-zen-builtin.zh.md)

## Problem

First run seeded two public providers — OpenCode Zen and Kilo — so a
fresh install could reach a model with zero configuration. Zen's
anonymous free tier degraded after shipping: requests started failing
with upstream 429/403 responses, so the zero-config path mostly
delivered red nodes on the routing page. Kilo covers the same
"no signup, shared credential" role and still answers, so the second
seed bought nothing but a reliably failing default.

## Decision

`aiBuiltinProviders` (`lib/core/ai/builtin_providers.dart`) no longer
lists `opencode-zen`; Kilo is the only seeded provider. Nothing else
changes: `AiConfig.builtinsSeeded` still guarantees a once-only seed,
and existing installs keep whatever `providers.json` already holds —
no migration deletes a user's copy of the provider, its endpoint
overrides, or its key. Zen-shaped catalogue parsing stays in the
protocol codecs: a user can still add `https://opencode.ai/zen` by
hand as a custom provider, and listings from it still decode.

Extends [the routing-page note](../feature/2026-11-24-ai-routing-visual.md),
which owns the seeding mechanism this narrows.

## Consequences

- Fresh installs seed exactly one provider (`kilo`); the provider
  editor, routing canvas, and gateway are unchanged.
- Upgrades preserve an existing `opencode-zen` entry — the seed flag
  already flipped, and "seeded once" still means a deleted or edited
  entry is never resurrected or overwritten. A user who wants Zen gone
  deletes it like any other provider.
- Zen's codec quirks (`limit.context`, `cost.text.*.price`, its
  Anthropic-shaped listing without prices) remain supported code paths
  for hand-added providers; they are no longer exercised by a seeded
  default.

## Alternatives considered

- **Keep seeding Zen and let the routing page show its failures.**
  Rejected: the honest-failure argument justified keeping a flaky
  upstream visible, but a *default* that reliably fails teaches new
  users the feature is broken. Users who want Zen can still add it.
- **Migrate existing installs by deleting `opencode-zen` from
  `providers.json`.** Rejected: the entry may carry user edits — a
  repointed endpoint, a personal key, disabled models. Deleting it
  would silently destroy configuration the "seeded once" contract
  promises to leave alone.
- **Remove the Zen-shaped parsing from the codecs too.** Rejected:
  the codecs serve any OpenAI/Anthropic-compatible endpoint a user
  types, and Zen's listing shape is a real variant of those APIs. The
  seed was the product decision; the codec support is protocol
  coverage.
