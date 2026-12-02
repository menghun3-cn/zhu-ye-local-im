import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/core.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../wechat/theme.dart';
import '../../widgets.dart';
import 'tool_scaffold.dart';

/// Character, word, line and byte counts for whatever is typed.
class WordCountTool extends StatefulWidget {
  /// Creates the tool.
  const WordCountTool({super.key});

  @override
  State<WordCountTool> createState() => _WordCountToolState();
}

class _WordCountToolState extends State<WordCountTool> {
  final _controller = TextEditingController();
  TextStats _stats = analyzeText('');

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        DevToolInput(
          label: l10n.devtoolsInput,
          controller: _controller,
          minLines: 6,
          maxLines: 14,
          onChanged: (text) => setState(() => _stats = analyzeText(text)),
        ),
        const SizedBox(height: WeChat.sectionGap),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(WeChat.cardPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: IconButton(
                    icon: const Icon(Icons.copy_outlined, size: 18),
                    tooltip: l10n.copySelection,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => copyDevToolText(context, _statsText(l10n)),
                  ),
                ),
                FactLine(l10n.devtoolsStatsCharacters, '${_stats.characters}'),
                FactLine(
                  l10n.devtoolsStatsNoWhitespace,
                  '${_stats.charactersNoWhitespace}',
                ),
                FactLine(l10n.devtoolsStatsWords, '${_stats.words}'),
                FactLine(l10n.devtoolsStatsLines, '${_stats.lines}'),
                FactLine(l10n.devtoolsStatsBytes, '${_stats.bytes}'),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// The five counts as copyable text, one labelled line each.
  String _statsText(AppLocalizations l10n) =>
      '${l10n.devtoolsStatsCharacters}: ${_stats.characters}\n'
      '${l10n.devtoolsStatsNoWhitespace}: ${_stats.charactersNoWhitespace}\n'
      '${l10n.devtoolsStatsWords}: ${_stats.words}\n'
      '${l10n.devtoolsStatsLines}: ${_stats.lines}\n'
      '${l10n.devtoolsStatsBytes}: ${_stats.bytes}';
}

/// A regular-expression tester: pattern on top, text below, matches listed.
class RegexTool extends StatefulWidget {
  /// Creates the tool.
  const RegexTool({super.key});

  @override
  State<RegexTool> createState() => _RegexToolState();
}

/// The inputs of one regex scan, captured so a queued rescan uses the
/// values at the moment it was requested — not whatever the fields hold
/// later.
class _RegexArgs {
  const _RegexArgs({
    required this.pattern,
    required this.text,
    required this.caseSensitive,
    required this.multiLine,
    required this.dotAll,
    required this.unicode,
  });

  final String pattern;
  final String text;
  final bool caseSensitive;
  final bool multiLine;
  final bool dotAll;
  final bool unicode;
}

class _RegexToolState extends State<RegexTool> {
  final _patternController = TextEditingController();
  final _textController = TextEditingController();
  bool _caseSensitive = true;
  bool _multiLine = false;
  bool _dotAll = false;
  bool _unicode = false;
  RegexScan? _scanResult;
  String? _error;

  /// One scan in flight at a time. Every keystroke used to spawn its own
  /// isolate, and enough concurrent scans starve the main isolate's timers
  /// — the very mechanism that kills runaway patterns. While a scan runs,
  /// edits are coalesced into [_queued] and only the newest runs next.
  bool _scanning = false;
  _RegexArgs? _queued;

  /// How many matches the result card renders, and how much of each.
  ///
  /// `regexScan` keeps up to `regexScanMaxKeep` matches and a single match
  /// can be as long as the whole input — rendering all of them as unbounded
  /// `SelectableText`s is what made a 500-match result take seconds to lay
  /// out. These caps bound only what is *shown*: the copy button still
  /// carries every kept match in full.
  static const int _displayMaxMatches = 100;
  static const int _displayMatchChars = 500;

  @override
  void dispose() {
    _patternController.dispose();
    _textController.dispose();
    super.dispose();
  }

  void _recompute() {
    final pattern = _patternController.text;
    final args = _RegexArgs(
      pattern: pattern,
      text: _textController.text,
      caseSensitive: _caseSensitive,
      multiLine: _multiLine,
      dotAll: _dotAll,
      unicode: _unicode,
    );
    if (pattern.isEmpty) {
      _queued = null;
      setState(() {
        _scanResult = null;
        _error = null;
      });
      return;
    }
    if (_scanning) {
      _queued = args;
      return;
    }
    unawaited(_scan(args));
  }

  /// Whether the fields still hold exactly what [args] captured — pattern,
  /// flags and test text all count, because any of them changing queues a
  /// rescan that supersedes this one's answer.
  bool _argsCurrent(_RegexArgs args) =>
      _patternController.text == args.pattern &&
      _textController.text == args.text &&
      _caseSensitive == args.caseSensitive &&
      _multiLine == args.multiLine &&
      _dotAll == args.dotAll &&
      _unicode == args.unicode;

  /// Runs one guarded scan; only the newest queued input may write its
  /// result back.
  Future<void> _scan(_RegexArgs args) async {
    _scanning = true;
    try {
      final result = await regexScan(
        args.pattern,
        args.text,
        caseSensitive: args.caseSensitive,
        multiLine: args.multiLine,
        dotAll: args.dotAll,
        unicode: args.unicode,
      );
      // A pattern or flag edit during the scan queues a newer run; this
      // answer is already stale, and an emptied pattern must stay cleared.
      if (!mounted || !_argsCurrent(args)) return;
      setState(() {
        _scanResult = result;
        _error = null;
      });
    } on FormatException {
      if (!mounted || !_argsCurrent(args)) return;
      setState(() {
        _scanResult = null;
        _error = AppLocalizations.of(context).devtoolsErrorBadPattern;
      });
    } on TimeoutException {
      if (!mounted || !_argsCurrent(args)) return;
      setState(() {
        _scanResult = null;
        _error = AppLocalizations.of(context).devtoolsRegexTimedOut;
      });
    } finally {
      _scanning = false;
      final queued = _queued;
      _queued = null;
      if (queued != null && mounted) unawaited(_scan(queued));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scan = _scanResult;
    // The matches are formatted once per build: the list below renders a
    // bounded head of them, and the copy button still needs the full set.
    final formattedMatches = scan == null
        ? const <String>[]
        : [for (final match in scan.matches) _formatMatch(match)];
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        DevToolInput(
          label: l10n.devtoolsRegexPattern,
          controller: _patternController,
          minLines: 1,
          maxLines: 3,
          onChanged: (_) => _recompute(),
        ),
        const SizedBox(height: WeChat.sectionGap),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilterChip(
              label: Text(l10n.devtoolsRegexCaseSensitive),
              selected: _caseSensitive,
              onSelected: (value) {
                setState(() => _caseSensitive = value);
                _recompute();
              },
            ),
            FilterChip(
              label: Text(l10n.devtoolsRegexMultiLine),
              selected: _multiLine,
              onSelected: (value) {
                setState(() => _multiLine = value);
                _recompute();
              },
            ),
            FilterChip(
              label: Text(l10n.devtoolsRegexDotAll),
              selected: _dotAll,
              onSelected: (value) {
                setState(() => _dotAll = value);
                _recompute();
              },
            ),
            FilterChip(
              label: Text(l10n.devtoolsRegexUnicode),
              selected: _unicode,
              onSelected: (value) {
                setState(() => _unicode = value);
                _recompute();
              },
            ),
          ],
        ),
        const SizedBox(height: WeChat.sectionGap),
        DevToolInput(
          label: l10n.devtoolsRegexTestText,
          controller: _textController,
          minLines: 4,
          maxLines: 10,
          onChanged: (_) => _recompute(),
        ),
        if (_error != null) DevToolError(_error!),
        if (scan != null) ...[
          const SizedBox(height: WeChat.sectionGap),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(WeChat.cardPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.devtoolsRegexMatchCount(scan.total),
                          style: TextStyle(
                            fontSize: WeChat.fontSizeMeta,
                            fontWeight: FontWeight.w600,
                            color: WeChatColors.of(context).secondaryText,
                          ),
                        ),
                      ),
                      if (scan.matches.isNotEmpty)
                        IconButton(
                          icon: const Icon(Icons.copy_outlined, size: 18),
                          tooltip: l10n.copySelection,
                          visualDensity: VisualDensity.compact,
                          onPressed: () => copyDevToolText(
                            context,
                            formattedMatches.join('\n'),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (scan.matches.isEmpty)
                    HintText(l10n.devtoolsRegexNoMatches)
                  else ...[
                    if (scan.truncated)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: HintText(l10n.devtoolsRegexTruncated),
                      ),
                    for (final text in formattedMatches.take(
                      _displayMaxMatches,
                    ))
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: SelectableText(
                          // Each match gets the same display budget a tool
                          // output gets — a `.*` match can be as long as the
                          // input, and five hundred of those laid out at
                          // once is what froze the page.
                          devToolDisplayText(
                            text,
                            maxChars: _displayMatchChars,
                          ),
                          style: TextStyle(
                            fontSize: WeChat.fontSizeInput,
                            color: WeChatColors.of(context).bubbleText,
                          ),
                        ),
                      ),
                    if (formattedMatches.length > _displayMaxMatches ||
                        formattedMatches.any(
                          (text) => text.length > _displayMatchChars,
                        ))
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: HintText(l10n.devtoolsOutputTruncated),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  String _formatMatch(RegexMatch match) {
    if (match.groups.isEmpty) return match.text;
    final groups = match.groups
        .asMap()
        .entries
        .map((e) {
          final value = e.value ?? '—';
          return '${e.key + 1}:$value';
        })
        .join('  ');
    return '${match.text}\n  $groups';
  }
}
