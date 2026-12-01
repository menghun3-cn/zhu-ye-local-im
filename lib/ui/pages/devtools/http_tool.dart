import 'package:flutter/material.dart';

import '../../../core/core.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../wechat/theme.dart';
import '../../widgets.dart';
import 'tool_scaffold.dart';

/// The HTTP request tester: method, URL, headers, body — one explicit send.
class HttpTool extends StatefulWidget {
  /// Creates the tool.
  const HttpTool({super.key});

  @override
  State<HttpTool> createState() => _HttpToolState();
}

class _HttpToolState extends State<HttpTool> {
  static const _methods = [
    'GET',
    'POST',
    'PUT',
    'PATCH',
    'DELETE',
    'HEAD',
    'OPTIONS',
  ];

  final _urlController = TextEditingController();
  final _headersController = TextEditingController();
  final _bodyController = TextEditingController();
  String _method = 'GET';
  bool _sending = false;
  HttpToolResult? _result;
  String? _error;

  @override
  void dispose() {
    _urlController.dispose();
    _headersController.dispose();
    _bodyController.dispose();
    super.dispose();
  }

  /// `Name: value` per line; a line without a colon is skipped rather than
  /// failing the whole request, because a half-typed header is normal.
  Map<String, String> _parseHeaders() {
    final headers = <String, String>{};
    for (final line in _headersController.text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final colon = trimmed.indexOf(':');
      if (colon <= 0) continue;
      headers[trimmed.substring(0, colon).trim()] = trimmed
          .substring(colon + 1)
          .trim();
    }
    return headers;
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final result = await httpRequest(
        method: _method,
        url: _urlController.text,
        headers: _parseHeaders(),
        body: _bodyController.text.isEmpty ? null : _bodyController.text,
      );
      if (!mounted) return;
      setState(() => _result = result);
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _result = null;
        // Socket errors are platform strings with no localization; the
        // localized prefix keeps the UI language consistent while the
        // detail (refused, timed out, …) stays readable for debugging.
        _error = AppLocalizations.of(context)
            .devtoolsErrorHttpFailed(e.toString());
      });
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// The truncation notes appended under the displayed body head: the 5 MB
  /// wire cap and/or the on-screen display cap, whichever applied.
  String _bodyNote(HttpToolResult result, AppLocalizations l10n) {
    final notes = [
      if (result.bodyTruncated) l10n.devtoolsHttpTruncated,
      if (result.body.length > DevToolOutput.maxDisplayChars)
        l10n.devtoolsBodyTruncated,
    ];
    return notes.isEmpty ? '' : '\n… ${notes.join(' · ')}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = WeChatColors.of(context);
    final result = _result;
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 140,
              child: DropdownButtonFormField<String>(
                initialValue: _method,
                decoration: const InputDecoration(isDense: true),
                items: [
                  for (final method in _methods)
                    DropdownMenuItem(value: method, child: Text(method)),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _method = value);
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: DevToolInput(
                label: l10n.devtoolsHttpUrl,
                controller: _urlController,
                hint: 'https://example.com/api',
                minLines: 1,
                maxLines: 2,
              ),
            ),
          ],
        ),
        const SizedBox(height: WeChat.sectionGap),
        DevToolInput(
          label: l10n.devtoolsHttpHeaders,
          controller: _headersController,
          hint: 'Accept: application/json',
          minLines: 2,
          maxLines: 5,
        ),
        const SizedBox(height: WeChat.sectionGap),
        DevToolInput(
          label: l10n.devtoolsHttpBody,
          controller: _bodyController,
          minLines: 2,
          maxLines: 6,
        ),
        const SizedBox(height: WeChat.sectionGap),
        FilledButton.tonalIcon(
          onPressed: _sending ? null : _send,
          icon: _sending
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.send_outlined, size: 18),
          label: Text(
            _sending ? l10n.devtoolsHttpSending : l10n.devtoolsHttpSend,
          ),
        ),
        if (_error != null) DevToolError(_error!),
        if (result != null) ...[
          const SizedBox(height: WeChat.sectionGap),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(WeChat.cardPadding),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${result.statusCode} ${result.reasonPhrase} · '
                    '${result.elapsed.inMilliseconds} ms · ${result.url}',
                    style: TextStyle(
                      fontSize: WeChat.fontSizeMeta,
                      fontWeight: FontWeight.w600,
                      color: result.statusCode >= 400
                          ? colors.danger
                          : colors.bubbleText,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final header in result.headers)
                    FactLine(header.name, header.values.join(', ')),
                  if (result.headers.isNotEmpty) const SizedBox(height: 8),
                  SelectableText(
                    // The body gets the same render budget every other tool
                    // output gets — a 5 MB response is ~5M characters, far
                    // past what a text renderer can lay out.
                    devToolDisplayText(result.body) + _bodyNote(result, l10n),
                    style: TextStyle(
                      fontSize: WeChat.fontSizeMeta,
                      fontFamily: 'monospace',
                      color: colors.bubbleText,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}
