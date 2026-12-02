import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../top_toast.dart';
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
/// screenshots like any other widget; the save button turns it into a PNG
/// file for the cases where "look at the screen" is not enough.
class QrTool extends StatefulWidget {
  /// Creates the tool.
  const QrTool({super.key});

  @override
  State<QrTool> createState() => _QrToolState();
}

class _QrToolState extends State<QrTool> {
  final _controller = TextEditingController();
  final _qrKey = GlobalKey();
  String _text = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Rasterizes the painted QR — quiet zone included — and writes it to
  /// wherever the user picks. A cancelled dialog is not an error and gets
  /// no toast; a failed write gets the failure one.
  Future<void> _saveQr() async {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final l10n = AppLocalizations.of(context);
    var message = '';
    try {
      final boundary =
          _qrKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) throw StateError('QR raster produced no bytes');
        final location = await getSaveLocation(suggestedName: 'qrcode.png');
        if (location == null) return;
        await File(location.path).writeAsBytes(data.buffer.asUint8List());
        message = l10n.devtoolsQrSaved;
      } finally {
        image.dispose();
      }
    } on Object {
      message = l10n.devtoolsQrSaveFailed;
    }
    if (message.isNotEmpty && overlay != null) {
      await TopToast.showIn(overlay, message);
    }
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
                      child: RepaintBoundary(
                        key: _qrKey,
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
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.devtoolsQrHint,
                            style: TextStyle(
                              fontSize: WeChat.fontSizeMeta,
                              color: colors.secondaryText,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.save_alt_outlined, size: 18),
                          tooltip: l10n.save,
                          visualDensity: VisualDensity.compact,
                          onPressed: _saveQr,
                        ),
                      ],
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
