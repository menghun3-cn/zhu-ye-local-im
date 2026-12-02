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
  HttpCancelToken? _cancelToken;
  HttpToolResult? _result;
  String? _error;

  @override
  void dispose() {
    _cancelToken?.cancel();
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
    final token = HttpCancelToken();
    setState(() {
      _sending = true;
      _cancelToken = token;
      _error = null;
    });
    try {
      final result = await httpRequest(
        method: _method,
        url: _urlController.text,
        headers: _parseHeaders(),
        body: _bodyController.text.isEmpty ? null : _bodyController.text,
        cancel: token,
      );
      if (!mounted) return;
      setState(() => _result = result);
    } on Object catch (e) {
      if (!mounted) return;
      // A cancelled exchange surfaces as a transport error; it is not a
      // failure worth an error line — the user asked for it.
      if (token.isCancelled) return;
      setState(() {
        _result = null;
        // Socket errors are platform strings with no localization; the
        // localized prefix keeps the UI language consistent while the
        // detail (refused, timed out, …) stays readable for debugging.
        _error = AppLocalizations.of(context)
            .devtoolsErrorHttpFailed(e.toString());
      });
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _cancelToken = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = WeChatColors.of(context);
    final result = _result;
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        // Below ~400 px the method dropdown and the URL field cannot share
        // a row without starving the URL of width, so they stack instead.
        LayoutBuilder(
          builder: (context, constraints) {
            final methodField = SizedBox(
              width: constraints.maxWidth < 400 ? double.infinity : 140,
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
            );
            final urlField = DevToolInput(
              label: l10n.devtoolsHttpUrl,
              controller: _urlController,
              hint: 'https://example.com/api',
              minLines: 1,
              maxLines: 2,
            );
            if (constraints.maxWidth < 400) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [methodField, const SizedBox(height: 12), urlField],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                methodField,
                const SizedBox(width: 12),
                Expanded(child: urlField),
              ],
            );
          },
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
          onPressed: _sending ? _cancelToken?.cancel : _send,
          icon: _sending
              ? const Icon(Icons.close, size: 18)
              : const Icon(Icons.send_outlined, size: 18),
          label: Text(
            _sending ? l10n.devtoolsHttpCancel : l10n.devtoolsHttpSend,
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
                  Row(
                    children: [
                      if (result.statusCode >= 400) ...[
                        Icon(
                          Icons.error_outline,
                          size: 16,
                          color: colors.danger,
                        ),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Text(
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
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final header in result.headers)
                    FactLine(header.name, header.values.join(', ')),
                  if (result.headersTruncated)
                    HintText(l10n.devtoolsHttpHeadersTruncated),
                  if (!result.charsetHonored)
                    HintText(l10n.devtoolsHttpCharsetFallback),
                ],
              ),
            ),
          ),
          // The wire cap is a fact about what arrived, not about what is
          // shown — it stays visible even when the display cap hides the
          // rest, because "the body itself was cut at 5 MB" is not something
          // the copy button can recover.
          if (result.bodyTruncated)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: HintText(l10n.devtoolsHttpTruncated),
            ),
          // The body goes through DevToolOutput like every other tool's
          // result: the render budget keeps a 5 MB response from freezing
          // the page, and the copy button is the way to take the whole text
          // — a bare SelectableText offered neither.
          DevToolOutput(
            label: l10n.devtoolsHttpResponse,
            text: result.body,
            emptyHint: l10n.devtoolsOutputEmpty,
          ),
        ],
      ],
    );
  }
}
