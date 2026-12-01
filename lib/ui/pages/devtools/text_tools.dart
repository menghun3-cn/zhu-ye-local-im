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
              children: [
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
}

/// A regular-expression tester: pattern on top, text below, matches listed.
class RegexTool extends StatefulWidget {
  /// Creates the tool.
  const RegexTool({super.key});

  @override
  State<RegexTool> createState() => _RegexToolState();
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

  /// Which scan the state belongs to. A keystroke during a slow scan starts
  /// a new one, and only the newest may write its result — an old isolate's
  /// late answer must not overwrite fresher input.
  int _run = 0;

  @override
  void dispose() {
    _patternController.dispose();
    _textController.dispose();
    super.dispose();
  }

  void _recompute() {
    final pattern = _patternController.text;
    final run = ++_run;
    if (pattern.isEmpty) {
      setState(() {
        _scanResult = null;
        _error = null;
      });
      return;
    }
    unawaited(
      _scan(
        pattern,
        _textController.text,
        _caseSensitive,
        _multiLine,
        _dotAll,
        _unicode,
        run,
      ),
    );
  }

  /// Runs one guarded scan; [run] identifies it so a stale answer cannot
  /// overwrite a newer one.
  Future<void> _scan(
    String pattern,
    String text,
    bool caseSensitive,
    bool multiLine,
    bool dotAll,
    bool unicode,
    int run,
  ) async {
    try {
      final result = await regexScan(
        pattern,
        text,
        caseSensitive: caseSensitive,
        multiLine: multiLine,
        dotAll: dotAll,
        unicode: unicode,
      );
      if (!mounted || run != _run) return;
      setState(() {
        _scanResult = result;
        _error = null;
      });
    } on FormatException {
      if (!mounted || run != _run) return;
      setState(() {
        _scanResult = null;
        _error = AppLocalizations.of(context).devtoolsErrorBadPattern;
      });
    } on TimeoutException {
      if (!mounted || run != _run) return;
      setState(() {
        _scanResult = null;
        _error = AppLocalizations.of(context).devtoolsRegexTimedOut;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scan = _scanResult;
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
                  Text(
                    l10n.devtoolsRegexMatchCount(scan.total),
                    style: TextStyle(
                      fontSize: WeChat.fontSizeMeta,
                      fontWeight: FontWeight.w600,
                      color: WeChatColors.of(context).secondaryText,
                    ),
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
                    for (final match in scan.matches)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: SelectableText(
                          _formatMatch(match),
                          style: TextStyle(
                            fontSize: WeChat.fontSizeInput,
                            color: WeChatColors.of(context).bubbleText,
                          ),
                        ),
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
