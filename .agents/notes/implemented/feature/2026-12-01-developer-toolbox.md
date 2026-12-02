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
screen. One refinement: while the soft keyboard is up (`viewInsets.bottom
> 0`), the first back press only unfocuses — dismissing the keyboard is the
platform's convention, and stepping a navigation level mid-typing would
steal the press and strand the input.

The toolbox ships in batches. This change lands the framework plus the tools
that need nothing beyond the Dart SDK and dependencies already in
`pubspec.yaml`: Base64, URL component codec, JSON format/minify, MD5/SHA
hashes (`crypto`, already a dependency), UUID v4 (`Random.secure`),
timestamp conversion, HEX/RGB/HSL colour conversion, word count, password
generation, regex testing, and QR generation (`qr_flutter`, already a
dependency for link-share codes). XML formatting, Cron parsing, text diff
and the HTTP request tester shipped in batch two — see
[2026-12-01-developer-toolbox-batch2.md](2026-12-01-developer-toolbox-batch2.md).
AES/DES/3DES remains deferred pending a crypto dependency decision.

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
`TimeoutException` instead of spawning late, and the spawn itself draws
from the same deadline — a spawn that lands after we gave up is killed
rather than left running an unbounded scan. Slots are handed to waiters
atomically: release completes the next waiter *without* decrementing, so
the count never dips and a new caller cannot slip in and take a promised
slot (the decrement-then-complete order used to admit slots+1 at once).
Queue wait, isolate spawn and the scan itself draw from one
`Stopwatch`-measured deadline — two sequential `timeout` calls would
silently double it. The same scan counts every match but keeps only the
first 500, so a million-match pattern cannot flood the widget tree; the
header still reports the true total. The result card is a `DevToolOutput`
like every other tool's — the same 4000-character display budget and the
same copy-the-full-text channel — because five hundred unbounded
`SelectableText`s were measured taking seconds to lay out, and a bespoke
list let the shown text, the truncation hint and the copied text drift
apart. The kept/total hint names exactly what the copy carries. All four
`RegExp` flags the engine offers — case sensitivity, `multiLine`,
`dotAll`, `unicode` — are exposed as chips and forwarded into the isolate.

Both JSON tools are lossless: they strip or re-indent the *text* rather
than decode and re-encode it, because that round trip is lossy —
`9223372036854775807.0` comes back as `9223372036854776000.0`, and
`1e999` does not survive at all. `jsonMinify` removes insignificant
whitespace; `jsonFormat` re-indents in a single iterative pass that
copies every literal byte for byte (empty containers stay inline, string
escapes are never decoded). Both still run `jsonDecode` once for
validation, and both pre-scan nesting to `jsonMaxDepth` (512) because the
validator's own recursion overflows the stack on a few thousand brackets
— a crash, not a `FormatException`. Guard rejections throw
`DevtoolsTooComplexException`, a `FormatException` subtype, so the tool
can say "valid JSON, but nested too deeply" instead of the misleading
"not JSON" — the same distinction the XML tool's depth cap makes. There
is deliberately no number pre-scan: the printers never interpret
literals, so there is nothing a number could break — and a hand-rolled
lexer once mistook `1+2` for an out-of-range number and mislabeled valid
syntax as "too complex".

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
timestamp and word count — carry a copy button that puts the labelled
multi-line text on the clipboard rather than the bare on-screen value;
every other tool's result is a `DevToolOutput`, whose copy button always
carries exactly the text it displays a bounded head of. The hash tool's
`hashAll` runs inside `Isolate.run`: hashing a megabyte under every
algorithm costs hundreds of milliseconds, which on the UI isolate is a
visible stutter per debounced pause, and a request counter keeps a slow
worker from overwriting fresher input's digests. FilterChip's selected
state needed an explicit `selectedColor` (`brandSoft`) — the theme left
it unset, so selected and unselected chips rendered identically.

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
tools are promised by the request; fifteen have shipped across two batches —
the remaining AES/DES/3DES set is tracked as a follow-up rather than silently
absent, which is also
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
are offline except the HTTP tester, the one tool that touches the network —
its reach decision is recorded in the batch-two note.

One consequence worth stating plainly: copying a generated password goes
through the system clipboard like every other copy in the app, which means
it is mirrored to whitelisted peers while clipboard sharing is on. That is
the product's contract — the clipboard *is* the sync surface — not a leak
the toolbox introduced, and suppressing it for this one tool would make the
toolbox the only place a copy silently stayed home. The copy path still
earns its keep: a refused write reports failure rather than claiming
success, the same rule the AI page's copy follows.
