# Agent Note: the developer toolbox lives under My, with its logic in core

Status: implemented

English | [中文](2026-12-01-developer-toolbox.zh.md)

## Problem

Developers using the app on a LAN needed the small utilities they reach for
constantly — Base64, hashes, timestamps, a password generator — and every
one of them meant opening a browser tab to a website that phones home, or
keeping a separate tool installed for what is essentially `dart:convert` and
a regex. The product already had a natural home for low-frequency surfaces:
the My page's card list. What it did not have was a place for tools that
share one shape — text in, transformed text out — without each becoming its
own top-level page.

## Decision

A 「开发者工具箱」 card on the My page opens `DevtoolsPage`, a sub-page in
the same `_SubPage` mechanism the other cards use. Inside it the toolbox
keeps its own one-level navigation: the tool list, then the open tool behind
a narrower back header. Because the toolbox navigates in-page rather than
through routes, the system back button needs a `PopScope` — but it cannot
live inside `DevtoolsPage`: the shell keeps every surface alive in an
`IndexedStack`, and a `PopScope` at that depth would hold the route's back
button on *every* tab, so a hidden toolbox would eat presses meant for the
visible surface. The scope therefore sits on the My page, the level that
owns all of its sub-pages, and `MyPage.isVisible` — fed by the shell's
selected index — closes the gate while the page is offstage. One scope
steps the button through every level — open tool → tool list → card list —
with the toolbox's open index lifted into `MyPage` (`openToolIndex` /
`onOpenToolIndexChanged`) so the scope can reach it; while a tool is open
the outer `SubPageHeader` steps aside, so exactly one back arrow is ever on
screen.

The toolbox ships in batches. This change lands the framework plus the tools
that need nothing beyond the Dart SDK and dependencies already in
`pubspec.yaml`: Base64, URL component codec, JSON format/minify, MD5/SHA
hashes (`crypto`, already a dependency), UUID v4 (`Random.secure`),
timestamp conversion, HEX/RGB/HSL colour conversion, word count, password
generation, regex testing, and QR generation (`qr_flutter`, already a
dependency for link-share codes). Deferred to later batches: XML formatting
(needs the `xml` package), Cron parsing, text diff, AES/DES/3DES (needs a
crypto dependency decision), and the HTTP request tester (needs a policy
decision about what a LAN tool may reach).

Every transformation lives in `lib/core/devtools/devtools.dart` as plain
Dart, exported through `core.dart`, so `dart test` covers it without a
widget tree — the same split the rest of the app keeps. The UI side is one
shared scaffold (`tool_scaffold.dart`: labelled input card, labelled
selectable-and-copyable output card, error line, copy-to-clipboard with the
app's top toast) and one file per tool group. Tools that transform text
recompute after a 250 ms typing debounce and show parse errors inline rather
than on a button press — the debounce exists because a transform costs tens
of milliseconds on a megabyte of text and must not run once per keystroke.
Parse failures are reported in the user's language with a per-tool message
("not valid JSON", "invalid regular expression") rather than the raw Dart
exception text, which is English-only. The output card renders at most 4,000
characters and points at the copy button past that — a single-line 256 KiB
Base64 result is ~350k characters, more than `SelectableText` can lay out in
any reasonable time, and the copy button still copies the whole string.
Generators (UUID) run on an explicit button because live regeneration would
change the answer under the user's cursor; the password tool regenerates on
an option change for the opposite reason — a password made under the old
settings must not sit next to the new ones as if it were theirs.

The regex tool is the one place a tool input can make the engine work
arbitrarily hard: `(a+)+$` on thirty-one characters is seconds of CPU, and
`RegExp` offers no way to interrupt a running match. `regexScan` therefore
runs the match on a spawned isolate, waits with a five-second deadline, and
`Isolate.kill`s it — `Isolate.run(...).timeout(...)` would abandon the
result while the isolate kept burning CPU, which is the trap this design
avoids. Per-scan deadlines are not enough on their own: the timer that
enforces them lives on the main isolate, so a burst of concurrent scans
starves the very timers meant to bound them (measured: sixteen concurrent
ReDoS scans froze the app for minutes). Concurrency is therefore capped —
the UI runs a single scan at a time and merges intermediate inputs into one
queued rerun, while `regexScan` itself admits at most half the cores'
worth of isolates; a scan that cannot start within its deadline fails as
`TimeoutException` instead of spawning late. Queue wait, isolate spawn and
the scan itself draw from one `Stopwatch`-measured deadline — two sequential
`timeout` calls would silently double it. The same scan counts every
match but keeps only the first 500, so a million-match pattern cannot flood
the widget tree; the header still reports the true total. The result card
renders at most 100 matches of 500 characters each — every kept match is
still copied in full — because five hundred unbounded `SelectableText`s
were measured taking seconds to lay out. All four `RegExp`
flags the engine offers — case sensitivity, `multiLine`, `dotAll`,
`unicode` — are exposed as chips and forwarded into the isolate.

The JSON tools guard two failure shapes the decoder does not survive
politely. Nesting is pre-scanned to `jsonMaxDepth` (512) before decoding,
because `jsonDecode` and the encoder both recurse per level and a few
thousand brackets overflow the isolate's stack — a crash, not a
`FormatException`. `jsonFormat` additionally refuses integer literals beyond
int64 and non-finite or underflowing doubles, since decode/encode would
silently rewrite them (`9223372036854775808` would come back as
`...6000.0`, and `1e999` escapes as `JsonUnsupportedObjectError`).
`jsonMinify` instead strips whitespace without decoding for output, so every
literal — big integers included — survives byte for byte; it still decodes
once for validation, and only `FormatException` reaches the caller.
Guard rejections throw `DevtoolsTooComplexException`, a `FormatException`
subtype, so the tool can say "valid JSON, but too deeply nested or with a
number it cannot represent" instead of the misleading "not JSON" — the
same distinction the XML tool's depth cap makes.

Two details worth recording. The timestamp parser decides the Unix unit by
*magnitude* — below 10^10 seconds (ten digits reaches the year 2286, while
an eleven-digit value read as seconds lands in 5138 and as milliseconds is
a plausible 1973), below 10^14 milliseconds, else divided down — not by
digit count, because leading zeros must not change the answer; negative
values floor rather than truncate toward zero, matching `DateTime`'s own
pre-epoch convention. Base64 decode strips interior whitespace before
decoding, because pasted Base64 routinely arrives wrapped at 64 columns.
And QR generation renders through `QrImageView` on a
white container — a QR code is only scannable against a light quiet zone,
so the card stays white in both themes rather than following the page.
Its save button rasterizes the painted widget through a `RepaintBoundary`
(quiet zone included) into a PNG the user picks a location for, which is
what a desktop window needs to "take the code away". Result cards —
timestamp, word count, regex matches — carry a copy button that puts the
labelled multi-line text on the clipboard rather than the bare on-screen
value.

## Alternatives considered

**A top-level navigation tab instead of a My-page card.** Rejected: the
toolbox is a low-frequency surface, and the main navigation is for the
product's actual job — conversations, transfers, devices. A tab would spend
a permanent slot on something opened a few times a month.

**One PR for all nineteen tools.** Rejected: half the list needs new
dependencies (`xml`, a DES-capable crypto package, a QR scanner) and at
least one needs a security decision (the HTTP tester can reach arbitrary
hosts from a LAN tool). Landing the framework and the zero-dependency tools
first keeps each later batch a small review.

**Implementing the tools inside `lib/ui` only.** Rejected: the transformations
are exactly the kind of logic `dart test` exists for, and the repo's rule
that Flutter stays inside `lib/ui` would have made them untestable on the
one gate that always runs.

**Browser-style tabs inside the toolbox.** Rejected for now: a list plus a
back header matches every other sub-page in the app, and tabs would need a
second navigation concept the toolbox does not yet earn.

## Consequences

The My page gains one card; nothing else in the navigation changes. Nineteen
tools are promised by the request but eleven ship here — the remaining eight
are tracked as follow-up batches rather than silently absent, which is also
why the card summary says "codecs, hashes, timestamps and other utilities"
rather than promising the full list. Each tool is a small self-contained
widget, so a later batch adds a registry entry and a file, not a redesign.
The password generator guarantees one character per enabled set; the regex
tool exposes Dart's `RegExp` flags (its syntax differs from JavaScript's in
edge cases, acceptable for a developer tool that says what it is). The colour
tool parses `hsl()`/`hsla()` in addition to hex and `rgb()`/`rgba()` so its
own HSL output feeds back in; an alpha below 1 is refused rather than
silently dropped, because `RgbColor` has no alpha channel and reporting the
opaque colour would lie about what was typed. All tools
are offline except none — even the deferred HTTP tester is the only one that
would ever touch the network.

One consequence worth stating plainly: copying a generated password goes
through the system clipboard like every other copy in the app, which means
it is mirrored to whitelisted peers while clipboard sharing is on. That is
the product's contract — the clipboard *is* the sync surface — not a leak
the toolbox introduced, and suppressing it for this one tool would make the
toolbox the only place a copy silently stayed home. The copy path still
earns its keep: a refused write reports failure rather than claiming
success, the same rule the AI page's copy follows.
