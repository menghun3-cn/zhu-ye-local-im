# Agent Note: toolbox batch two — XML, cron, diff and the HTTP tester

Status: implemented

English | [中文](2026-12-01-developer-toolbox-batch2.zh.md)

## Problem

Batch one of the developer toolbox shipped the framework and the tools that
needed nothing beyond the Dart SDK and existing dependencies. Four requested
tools remained: XML formatting, cron parsing, text diff and the HTTP request
tester. Each carried a small decision of its own — which XML parser, how much
cron dialect to accept, how to bound a quadratic diff, and what a LAN tool is
allowed to reach — and each decision is cheaper to record now than to
reverse-engineer from the code later.

## Decision

The four tools land in `lib/core/devtools/` as separate files, keeping the
batch-one rule that every transformation is plain Dart exported through
`core.dart` and covered by `dart test` without a widget tree.

**XML** promotes `xml` from a transitive dependency (`flutter_svg`) to a
direct one. Parsing is the package's; the pretty printer is ours, because
the package serializes compactly and offers no indentation pass. Its one
judgement call: an element whose significant children are text-only stays
inline, an element with element children breaks onto lines, and mixed
content keeps the compact form because its whitespace is content rather
than layout. Whitespace-only text nodes between elements are dropped — they
are the formatting being replaced.

**Cron** implements the standard five-field dialect — lists, ranges, steps,
JAN–DEC / SUN–SAT names — with cron's own day rule kept intact: when both
day-of-month and day-of-week are restricted a day matches when *either*
does, so the two fields stay separate all the way to the matcher instead of
being merged. "Restricted" is semantic, not textual: a field whose parsed
set covers its whole domain — `*`, but also `*/1`, `1-31`, `0-7` — counts
as unrestricted, because `0 0 */1 * MON` matching every day under the
either-match rule would fire daily instead of on Mondays only. Checking
the string for `*` was the same class of mistake as the hand-rolled XML
lexer that guessed at syntax: approximate the grammar, get the semantics
wrong. `nextRuns` jumps field-by-field rather than minute-by-minute,
so `0 0 29 2 *` answers in milliseconds. A schedule that can never fire —
`0 0 31 2 *`, February 31st — is bounded two ways: a search horizon and a
raw iteration guard; past either it returns what it found, which for an
impossible schedule is an empty list the UI reports as "no runs". The
horizon is `max(10, count × 8)` years, not a fixed ten: the longest
legitimate gap between two runs is eight years (the 2096→2104 leap-year
skip), so five requested runs of a leap-day schedule span eighteen years
and a fixed window silently returned only three.

**Diff** is the classic dynamic-programming LCS over lines. It is quadratic,
which is why `maxLinesPerSide` (1500) refuses larger inputs with a
`DiffTooLargeException` instead of hanging — the table is capped at about
4.5 MB of `Uint16`. Lines split on `\n` with `\r` stripped, so CRLF files
diff the same as LF ones. The line *count* cap does not bound line
*length*: a single-line megabyte file would hand one `Text` widget a
million characters, so each rendered row clips at 500 characters with an
ellipsis — the copy button still carries every line in full.

**HTTP** is one explicit, user-initiated request through `dart:io`'s
`HttpClient` — the same client family the app's link-transfer code already
trusts. There is no proxy discovery, no cookie jar, no retry: a tester that
quietly replayed would be testing something other than what the user sent.
The security posture is the product's existing one — the app is a LAN tool
its owner runs deliberately, and an HTTP tester that could only reach
RFC-1918 addresses would fail at the exact job it exists for (hitting a
public API while developing). The tool sends only what the form shows:
method, URL, headers, body, one button. URLs are restricted to http(s);
anything else is rejected before a socket opens. The request body is encoded
before connecting — `HttpClientRequest.write` would encode with the request's
Latin-1 default and silently mangle non-ASCII — honouring the charset the
caller declared in Content-Type: UTF-8 when they did not pick one (which is
what the auto-added `text/plain; charset=utf-8` claims), ISO-8859-1 when
they did, and a `FormatException` for a charset `dart:convert` cannot
encode, because UTF-8 bytes under `charset=gbk` would be a request that
lies about its own encoding. Response bodies decode under the charset the
response's own Content-Type declares — UTF-8 by default, ISO-8859-1 when
asked, anything `dart:convert` cannot decode falling back to UTF-8 with
malformed sequences replaced, so a binary or foreign-charset body shows as
mojibake rather than failing the request; `charsetHonored` reports that
fallback so the UI can label the mojibake instead of passing it off as
the response. Redirects follow `HttpClient` semantics capped at
`maxRedirects` = 5, and the exchange is cancellable: an
`HttpCancelToken` force-closes the client mid-flight and the send button
becomes a cancel, because a tester stuck on a 30-second timeout should
not have to wait it out. The kept body is capped at
5 MB and reading *stops* there — draining the remainder of a 24 MB
response just to discard it cost seconds — and the response header list
is capped at 100 entries × 20 values each with `headersTruncated` saying
so, because a broken server can otherwise hand the UI thousands of
`FactLine`s. On screen the
body goes through `DevToolOutput` like every other tool result: the same
4,000-character render budget (`devToolDisplayText`), the same copy button
that still carries the whole received text — a bare `SelectableText` used to
leave the truncated remainder unreachable — and the 5 MB wire cap reported
separately, since no copy can recover bytes that never arrived.

The XML depth guard measures the *parsed tree*, not the source text.
`XmlDocument.parse` is iterative and survives depths that would kill any
recursive walk, while `toXmlString` — the serializer both tools end in —
recurses once per level and is where the stack actually runs out. A
hand-rolled lexer was the wrong layer twice over: it could be fooled by
legal markup (a DOCTYPE's quoted `>` and entity values drove the count
negative, and 33 KB of valid XML reached the serializer), and it rejected
documents the parser accepts. The gate is now `_elementDepth`: an explicit
stack over the parsed `XmlElement`s, capped at `maxXmlDepth` = 500, throwing
`DevtoolsTooComplexException` so the UI says "valid XML, nested too
deeply" rather than "not XML". The pretty printer's `maxFormatDepth` = 200
then only decides how deep the *indent* goes — deeper subtrees serialize
compactly rather than recursing further.

The tool grid is a `GridView` with `mainAxisExtent`, not an aspect ratio
and not a `Wrap` of fixed-width cards: `childAspectRatio` derived height
from width and overflowed every narrow column, while fixed-width `Wrap`
cards collapsed to a single column with half the row left empty below
376 px. `SliverGridDelegateWithMaxCrossAxisExtent` keeps the column count
adaptive and `mainAxisExtent` — scaled by the text scale — keeps the cell
honest at any font size. The system back button is covered by the My
page's `PopScope` described in the batch-one note: this batch's tools
inherit it rather than adding a second scope inside the `IndexedStack`.

## Alternatives considered

**`encrypt`/`pointycastle` for AES/DES/3DES — still deferred.** `cryptography`
covers AES-GCM only; DES and 3DES exist nowhere in the current dependency
tree. `pointycastle` is the usual answer but is a large, old dependency for
a toolbox feature, and adding a symmetric-cipher surface deserves its own
decision rather than riding inside a UI batch. AES/DES/3DES stays on the
deferred list.

**Merge day-of-month and day-of-week into one day set for cron.** Rejected:
it silently changes semantics. Cron's either-match rule is surprising but it
is what every cron implementation does, and a developer testing an expression
against this tool expects the standard answer.

**Myers diff or a line-hash approach for the diff tool.** Rejected for now:
LCS is obviously correct, the 1500-line cap bounds the quadratic cost, and
the inputs a developer pastes are snippets, not files. If the cap proves
annoying in practice the algorithm can be revisited without changing the
`diffLines` contract.

**Restrict the HTTP tester to private/LAN addresses.** Rejected: it would
defeat the tool's purpose — the most common use is poking a public API or a
docs endpoint while developing. The request is explicit and user-initiated,
which is the same trust level as the app's own transfer server.

## Threat model

The HTTP tester's threat model is deliberately thin because the tool's
purpose *is* arbitrary outbound HTTP. What is trusted and what is not:

- **The user is the authorizer.** Every request is typed into a form and
  sent by an explicit button press; nothing in the app constructs URLs,
  attaches credentials, or replays a request on the user's behalf. There
  is no ambient authority to abuse — no cookies, no auth headers the tool
  adds itself, no stored state between sends.
- **Redirects stay inside the same client semantics.** `HttpClient`
  follows redirects and re-requests whatever `Location` says; the only
  bound the tool adds is `maxRedirects` = 5 so a redirect loop cannot run
  forever. A redirect can point anywhere http(s) can reach — including
  RFC-1918 or link-local addresses — and that is accepted rather than
  filtered: the developer using this tool is on the network they are
  testing, and "is this address private?" is not a question the tool can
  answer better than the user can. This is the same SSRF posture the
  app's own LAN transfer code already takes.
- **What is *not* trusted:** response size (5 MB body cap, 100×20 header
  cap), response time (30 s timeout, now cancellable), and declared
  charsets (only UTF-8 and ISO-8859-1 are honoured; anything else is
  decoded as UTF-8 *and labelled* via `charsetHonored` so mojibake is
  never presented as faithful output).
- **Known residual:** `169.254.169.254`-style metadata endpoints and
  internal services are reachable by design — blocking them would break
  the tool's actual job of poking at whatever the developer points it at.
  The mitigation is that the tool is manual, single-shot, and visible: it
  cannot be driven by remote input, so the only "attacker" is the user
  typing a URL.

## Consequences

The toolbox now covers fifteen of the nineteen requested tools; AES/DES/3DES
is the only remainder and stays deferred on the crypto dependency decision.
`xml` becomes a direct dependency — it was already in the lock file via
`flutter_svg`, so the promotion changes `pubspec.yaml`, not the resolved
tree. The HTTP tool is the toolbox's only network surface; everything else
remains offline. New UI strings are bilingual like the rest of the app, and
the new core files add nineteen tests to `dart test`.
