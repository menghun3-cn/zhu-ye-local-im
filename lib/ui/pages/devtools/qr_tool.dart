import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../wechat/theme.dart';
import '../../widgets.dart';
import 'tool_scaffold.dart';

/// The most bytes a version-40 QR code carries in binary mode; past it
/// [QrImageView] has no version left and fails while painting.
const int _qrByteLimit = 2953;

/// A QR code for whatever text is typed.
///
/// Generation only —scanning needs a camera and a decoder dependency, and
/// a desktop window has no camera story worth the plugin weight. The image
/// itself is [QrImageView], which renders to a [Picture] and so copies and
/// screenshots like any other widget.
class QrTool extends StatefulWidget {
  /// Creates the tool.
  const QrTool({super.key});

  @override
  State<QrTool> createState() => _QrToolState();
}

class _QrToolState extends State<QrTool> {
  final _controller = TextEditingController();
  String _text = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = WeChatColors.of(context);
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        DevToolInput(
          label: l10n.devtoolsInput,
          controller: _controller,
          onChanged: (text) => setState(() => _text = text),
        ),
        if (_text.trim().isNotEmpty) ...[
          const SizedBox(height: WeChat.sectionGap),
          if (utf8.encode(_text).length > _qrByteLimit)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(WeChat.cardPadding),
                child: HintText(l10n.devtoolsQrTooLong),
              ),
            )
          else
            Card(
              child: Padding(
                padding: const EdgeInsets.all(WeChat.cardPadding),
                child: Column(
                  children: [
                    Center(
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(
                            WeChat.controlRadius,
                          ),
                        ),
                        child: QrImageView(
                          data: _text,
                          version: QrVersions.auto,
                          size: 200,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.devtoolsQrHint,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: WeChat.fontSizeMeta,
                        color: colors.secondaryText,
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
