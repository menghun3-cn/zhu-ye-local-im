import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../top_toast.dart';
import '../../wechat/theme.dart';
import '../../widgets.dart';

/// The pieces every developer-toolbox tool is built from.
///
/// A tool is almost always the same shape —a labelled input, a labelled
/// output, and a way to copy the result —so the shape lives here once
/// rather than eleven slightly different times. What differs between tools
/// is only the transformation between the two, which is why the widgets
/// below take strings and callbacks and nothing else.

/// A labelled multiline input, styled as a card like the rest of the page.
class DevToolInput extends StatefulWidget {
  /// Shows [label] over a text field holding [controller]'s text.
  const DevToolInput({
    super.key,
    required this.label,
    required this.controller,
    this.hint,
    this.minLines = 3,
    this.maxLines = 8,
    this.onChanged,
  });

  /// What the field is for, e.g. "Input".
  final String label;

  /// The field's text.
  final TextEditingController controller;

  /// Placeholder shown while the field is empty.
  final String? hint;

  /// Smallest height in lines.
  final int minLines;

  /// Height at which the field stops growing and scrolls.
  final int maxLines;

  /// Called on every edit, after a short debounce — live tools recompute
  /// their output here, and a transform that costs tens of milliseconds on a
  /// megabyte of text must not run once per keystroke.
  final ValueChanged<String>? onChanged;

  @override
  State<DevToolInput> createState() => _DevToolInputState();
}

class _DevToolInputState extends State<DevToolInput> {
  /// How long typing must pause before [DevToolInput.onChanged] fires.
  static const _debounce = Duration(milliseconds: 250);

  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _onChanged(String text) {
    final callback = widget.onChanged;
    if (callback == null) return;
    _timer?.cancel();
    _timer = Timer(_debounce, () => callback(text));
  }

  @override
  Widget build(BuildContext context) {
    final colors = WeChatColors.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(WeChat.cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.label,
              style: TextStyle(
                fontSize: WeChat.fontSizeMeta,
                fontWeight: FontWeight.w600,
                color: colors.secondaryText,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: widget.controller,
              minLines: widget.minLines,
              maxLines: widget.maxLines,
              onChanged: _onChanged,
              style: TextStyle(
                fontSize: WeChat.fontSizeInput,
                color: colors.bubbleText,
              ),
              decoration: InputDecoration(
                hintText: widget.hint,
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(WeChat.controlRadius),
                  borderSide: BorderSide(color: colors.borderStrong),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A labelled, selectable, copyable output area.
///
/// [text] is shown verbatim and can be selected; the copy button puts the
/// whole of it on the clipboard and confirms with a toast. An empty [text]
/// shows [emptyHint] instead, so a tool that has nothing to say yet says so
/// rather than showing a blank box.
class DevToolOutput extends StatelessWidget {
  /// Shows [label] over [text], with a copy button when [text] is non-empty.
  const DevToolOutput({
    super.key,
    required this.label,
    required this.text,
    this.emptyHint,
    this.trailing,
  });

  /// What the output is, e.g. "Output".
  final String label;

  /// The result text. Empty means "nothing yet".
  final String text;

  /// What to show while [text] is empty; defaults to nothing rendered.
  final String? emptyHint;

  /// An extra widget on the label row —today only the colour tool's preview.
  final Widget? trailing;

  /// How much of [text] is rendered. A `SelectableText` has no layout
  /// budget of its own: a single-line 256 KiB Base64 result is ~350k
  /// characters and took minutes to lay out, freezing the page. Past this
  /// many characters only the head is shown and a hint points at the copy
  /// button, which still copies the whole string.
  static const int maxDisplayChars = 4000;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = WeChatColors.of(context);
    final hasText = text.isNotEmpty;
    final truncated = text.length > maxDisplayChars;
    final displayText = devToolDisplayText(text);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(WeChat.cardPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: WeChat.fontSizeMeta,
                      fontWeight: FontWeight.w600,
                      color: colors.secondaryText,
                    ),
                  ),
                ),
                ?trailing,
                if (hasText)
                  IconButton(
                    icon: const Icon(Icons.copy_outlined, size: 18),
                    tooltip: l10n.copySelection,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => copyDevToolText(context, text),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (hasText) ...[
              SelectableText(
                displayText,
                style: TextStyle(
                  fontSize: WeChat.fontSizeInput,
                  color: colors.bubbleText,
                ),
              ),
              if (truncated)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: HintText(l10n.devtoolsOutputTruncated),
                ),
            ] else if (emptyHint != null)
              HintText(emptyHint!),
          ],
        ),
      ),
    );
  }
}

/// The head of [text] that is safe to hand to a text renderer.
///
/// [DevToolOutput] applies this to everything it shows, and any other spot
/// that renders tool output must apply it too: `SelectableText` has no
/// layout budget of its own, and a single-line megabyte of text freezes the
/// page for minutes. A cut that lands inside a surrogate pair drops the
/// dangling high half so the preview never shows a lone surrogate.
String devToolDisplayText(
  String text, {
  int maxChars = DevToolOutput.maxDisplayChars,
}) {
  if (text.length <= maxChars) return text;
  var head = text.substring(0, maxChars);
  if (head.isNotEmpty) {
    final last = head.codeUnitAt(head.length - 1);
    if (last >= 0xD800 && last <= 0xDBFF) {
      head = head.substring(0, head.length - 1);
    }
  }
  return head;
}

/// Puts [text] on the clipboard and confirms — or reports the failure.
///
/// The toast is the app's own top toast rather than a SnackBar, for the same
/// reason every other copy in the app uses it: the confirmation should not
/// land on the field the user is working in. A refused write must not claim
/// success, the same rule `ai_page`'s copy follows: the toast names the
/// failure instead of congratulating a copy that never happened.
Future<void> copyDevToolText(BuildContext context, String text) async {
  // The overlay is taken before the await: the page may be gone by the time
  // the write answers.
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  final l10n = AppLocalizations.of(context);
  String message;
  try {
    await Clipboard.setData(ClipboardData(text: text));
    message = l10n.devtoolsCopied;
  } on Object {
    message = l10n.devtoolsCopyFailed;
  }
  if (overlay != null) {
    await TopToast.showIn(overlay, message);
  }
}

/// An error line under an output card, shown only when there is one.
class DevToolError extends StatelessWidget {
  /// Shows [message] in the danger colour.
  const DevToolError(this.message, {super.key});

  /// What went wrong, already formatted for reading.
  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        message,
        style: TextStyle(
          fontSize: WeChat.fontSizeMeta,
          color: WeChatColors.of(context).danger,
        ),
      ),
    );
  }
}
