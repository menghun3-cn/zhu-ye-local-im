import 'package:flutter/material.dart';

import '../../../core/core.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../wechat/theme.dart';
import 'tool_scaffold.dart';

/// The codec tools: Base64, URL components and JSON.
///
/// All three transform text in both directions or validate it, so they share
/// one shape —an encode/decode (or format) toggle over a live input field.
/// The transformation itself is `dart:convert` and `dart:core`; what lives
/// here is only the state and the error display.

/// Base64 encode/decode of UTF-8 text.
class Base64Tool extends StatefulWidget {
  /// Creates the tool.
  const Base64Tool({super.key});

  @override
  State<Base64Tool> createState() => _Base64ToolState();
}

class _Base64ToolState extends State<Base64Tool> {
  final _controller = TextEditingController();
  bool _encode = true;
  String _output = '';
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _recompute() {
    final input = _controller.text;
    if (input.isEmpty) {
      setState(() {
        _output = '';
        _error = null;
      });
      return;
    }
    try {
      setState(() {
        _output = _encode ? base64EncodeText(input) : base64DecodeText(input);
        _error = null;
      });
    } on FormatException {
      setState(() {
        _output = '';
        _error = AppLocalizations.of(context).devtoolsErrorNotBase64;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        _DirectionToggle(
          encode: _encode,
          onChanged: (value) {
            setState(() => _encode = value);
            _recompute();
          },
        ),
        const SizedBox(height: WeChat.sectionGap),
        DevToolInput(
          label: l10n.devtoolsInput,
          controller: _controller,
          onChanged: (_) => _recompute(),
        ),
        if (_error != null) DevToolError(_error!),
        const SizedBox(height: WeChat.sectionGap),
        DevToolOutput(
          label: l10n.devtoolsOutput,
          text: _output,
          emptyHint: l10n.devtoolsOutputEmpty,
        ),
      ],
    );
  }
}

/// URL component encode/decode.
class UrlCodecTool extends StatefulWidget {
  /// Creates the tool.
  const UrlCodecTool({super.key});

  @override
  State<UrlCodecTool> createState() => _UrlCodecToolState();
}

class _UrlCodecToolState extends State<UrlCodecTool> {
  final _controller = TextEditingController();
  bool _encode = true;
  String _output = '';
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _recompute() {
    final input = _controller.text;
    if (input.isEmpty) {
      setState(() {
        _output = '';
        _error = null;
      });
      return;
    }
    // `Uri.decodeComponent` throws ArgumentError for a bad `%` escape and
    // FormatException for truncated UTF-8 — both mean "not valid input".
    try {
      setState(() {
        _output = _encode
            ? urlEncodeComponent(input)
            : urlDecodeComponent(input);
        _error = null;
      });
    } on ArgumentError {
      setState(() {
        _output = '';
        _error = AppLocalizations.of(context).devtoolsErrorBadUrlEncoding;
      });
    } on FormatException {
      setState(() {
        _output = '';
        _error = AppLocalizations.of(context).devtoolsErrorBadUrlEncoding;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        _DirectionToggle(
          encode: _encode,
          onChanged: (value) {
            setState(() => _encode = value);
            _recompute();
          },
        ),
        const SizedBox(height: WeChat.sectionGap),
        DevToolInput(
          label: l10n.devtoolsInput,
          controller: _controller,
          onChanged: (_) => _recompute(),
        ),
        if (_error != null) DevToolError(_error!),
        const SizedBox(height: WeChat.sectionGap),
        DevToolOutput(
          label: l10n.devtoolsOutput,
          text: _output,
          emptyHint: l10n.devtoolsOutputEmpty,
        ),
      ],
    );
  }
}

/// JSON pretty-print / minify with validation.
class JsonTool extends StatefulWidget {
  /// Creates the tool.
  const JsonTool({super.key});

  @override
  State<JsonTool> createState() => _JsonToolState();
}

class _JsonToolState extends State<JsonTool> {
  final _controller = TextEditingController();
  bool _minify = false;
  String _output = '';
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _recompute() {
    final input = _controller.text;
    if (input.trim().isEmpty) {
      setState(() {
        _output = '';
        _error = null;
      });
      return;
    }
    try {
      setState(() {
        _output = _minify ? jsonMinify(input) : jsonFormat(input);
        _error = null;
      });
    } on DevtoolsTooComplexException {
      // Valid JSON the tool declines to process — nesting past the depth
      // cap. "Not JSON" would be a lie about input that parses fine.
      setState(() {
        _output = '';
        _error = AppLocalizations.of(context).devtoolsErrorJsonTooComplex;
      });
    } on FormatException {
      setState(() {
        _output = '';
        _error = AppLocalizations.of(context).devtoolsErrorNotJson;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        _DirectionToggle(
          encode: !_minify,
          encodeLabel: l10n.devtoolsFormat,
          decodeLabel: l10n.devtoolsMinify,
          onChanged: (pretty) {
            setState(() => _minify = !pretty);
            _recompute();
          },
        ),
        const SizedBox(height: WeChat.sectionGap),
        DevToolInput(
          label: l10n.devtoolsInput,
          controller: _controller,
          onChanged: (_) => _recompute(),
        ),
        if (_error != null) DevToolError(_error!),
        const SizedBox(height: WeChat.sectionGap),
        DevToolOutput(
          label: l10n.devtoolsOutput,
          text: _output,
          emptyHint: l10n.devtoolsOutputEmpty,
        ),
      ],
    );
  }
}

/// The encode/decode (or format/minify) switch the codec tools share.
class _DirectionToggle extends StatelessWidget {
  const _DirectionToggle({
    required this.encode,
    required this.onChanged,
    this.encodeLabel,
    this.decodeLabel,
  });

  /// Whether the left option —encoding —is selected.
  final bool encode;

  /// Called with the new [encode] value.
  final ValueChanged<bool> onChanged;

  /// Overrides the default "Encode" label.
  final String? encodeLabel;

  /// Overrides the default "Decode" label.
  final String? decodeLabel;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SegmentedButton<bool>(
      segments: [
        ButtonSegment(
          value: true,
          label: Text(encodeLabel ?? l10n.devtoolsEncode),
        ),
        ButtonSegment(
          value: false,
          label: Text(decodeLabel ?? l10n.devtoolsDecode),
        ),
      ],
      selected: {encode},
      onSelectionChanged: (selection) => onChanged(selection.first),
    );
  }
}

/// XML pretty-print / minify with validation.
class XmlTool extends StatefulWidget {
  /// Creates the tool.
  const XmlTool({super.key});

  @override
  State<XmlTool> createState() => _XmlToolState();
}

class _XmlToolState extends State<XmlTool> {
  final _controller = TextEditingController();
  bool _minify = false;
  String _output = '';
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _recompute() {
    final input = _controller.text;
    if (input.trim().isEmpty) {
      setState(() {
        _output = '';
        _error = null;
      });
      return;
    }
    try {
      setState(() {
        _output = _minify ? xmlMinify(input) : xmlFormat(input);
        _error = null;
      });
    } on DevtoolsTooComplexException {
      // Valid XML the tool declines to serialize — nesting past the depth
      // cap. "Not XML" would be a lie about input that parses fine.
      setState(() {
        _output = '';
        _error = AppLocalizations.of(context).devtoolsErrorXmlTooComplex;
      });
    } on FormatException {
      setState(() {
        _output = '';
        _error = AppLocalizations.of(context).devtoolsErrorNotXml;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        _DirectionToggle(
          encode: !_minify,
          encodeLabel: l10n.devtoolsFormat,
          decodeLabel: l10n.devtoolsMinify,
          onChanged: (pretty) {
            setState(() => _minify = !pretty);
            _recompute();
          },
        ),
        const SizedBox(height: WeChat.sectionGap),
        DevToolInput(
          label: l10n.devtoolsInput,
          controller: _controller,
          onChanged: (_) => _recompute(),
        ),
        if (_error != null) DevToolError(_error!),
        const SizedBox(height: WeChat.sectionGap),
        DevToolOutput(
          label: l10n.devtoolsOutput,
          text: _output,
          emptyHint: l10n.devtoolsOutputEmpty,
        ),
      ],
    );
  }
}
