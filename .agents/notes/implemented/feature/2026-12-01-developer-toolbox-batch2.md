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
being merged. `nextRuns` jumps field-by-field rather than minute-by-minute,
so `0 0 29 2 *` answers in milliseconds. A schedule that can never fire —
`0 0 31 2 *`, February 31st — is bounded two ways: a ten-year search horizon
(must exceed the eight-year leap-year gap, the longest legitimate wait) and
a raw iteration guard; past either it returns what it found, which for an
impossible schedule is an empty list the UI reports as "no runs".

**Diff** is the classic dynamic-programming LCS over lines. It is quadratic,
which is why `maxLinesPerSide` (1500) refuses larger inputs with a
`DiffTooLargeException` instead of hanging — the table is capped at about
4.5 MB of `Uint16`. Lines split on `\n` with `\r` stripped, so CRLF files
diff the same as LF ones.

**HTTP** is one explicit, user-initiated request through `dart:io`'s
`HttpClient` — the same client family the app's link-transfer code already
trusts. There is no proxy discovery, no cookie jar, no retry: a tester that
quietly replayed would be testing something other than what the user sent.
The security posture is the product's existing one — the app is a LAN tool
its owner runs deliberately, and an HTTP tester that could only reach
RFC-1918 addresses would fail at the exact job it exists for (hitting a
public API while developing). The tool sends only what the form shows:
method, URL, headers, body, one button. URLs are restricted to http(s);
anything else is rejected before a socket opens. The request body is written
as UTF-8 bytes — `HttpClientRequest.write` would encode with the request's
Latin-1 default and silently mangle non-ASCII — with a `text/plain;
charset=utf-8` content type added only when the caller did not supply one.
Response bodies decode as UTF-8
with malformed sequences replaced, so a binary response shows as mojibake
rather than failing the request, and the kept body is capped at 5 MB so a
request for a large file cannot grow memory without bound. On screen the
body gets the same 4,000-character render budget every other tool output
gets (`devToolDisplayText`), because `SelectableText` layout is quadratic
in line length and a 5 MB body would freeze the page for minutes.

The XML depth guard sits at *parse* time, not print time: `XmlDocument.parse`
and `toXmlString` both recurse per level, so a pre-parse scan
(`maxXmlDepth` = 500) refuses pathological nesting with a `FormatException`
before the parser's own stack can overflow. The pretty printer's
`maxFormatDepth` = 200 then only decides how deep the *indent* goes —
deeper subtrees serialize compactly rather than recursing further.

The tool grid is a `Wrap` of fixed-width cards, not a `GridView` with an
aspect ratio: cell height derived from width is a guess that overflows on
narrow windows and large text scales, while `Wrap` lets each card be as
tall as its content needs. And because the toolbox navigates in-page rather
than through routes, a `PopScope` turns the system back button into "one
level up" — tool to list, list to the My page's cards — instead of leaving
the app and losing every typed input.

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

## Consequences

The toolbox now covers fifteen of the nineteen requested tools; AES/DES/3DES
is the only remainder and stays deferred on the crypto dependency decision.
`xml` becomes a direct dependency — it was already in the lock file via
`flutter_svg`, so the promotion changes `pubspec.yaml`, not the resolved
tree. The HTTP tool is the toolbox's only network surface; everything else
remains offline. New UI strings are bilingual like the rest of the app, and
the new core files add nineteen tests to `dart test`.
