import 'dart:async';
import 'dart:isolate';

import 'package:flutter/material.dart';

import '../../../core/core.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../wechat/theme.dart';
import '../../widgets.dart';
import 'tool_scaffold.dart';

/// Hash digests of the input under every offered algorithm.
class HashTool extends StatefulWidget {
  /// Creates the tool.
  const HashTool({super.key});

  @override
  State<HashTool> createState() => _HashToolState();
}

class _HashToolState extends State<HashTool> {
  final _controller = TextEditingController();
  Map<String, String> _digests = const {};

  /// Monotonic id of the newest hash request — only it may write back, so
  /// a slow worker can never overwrite fresher input's digests.
  int _hashRequest = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _recompute(String text) {
    final request = ++_hashRequest;
    if (text.isEmpty) {
      setState(() => _digests = const {});
      return;
    }
    // Hashing a megabyte under every algorithm costs hundreds of
    // milliseconds of pure CPU; on the UI isolate that is a visible
    // stutter once per debounced pause, so the work goes to a worker.
    unawaited(
      Isolate.run(() => hashAll(text)).then((digests) {
        if (mounted && request == _hashRequest) {
          setState(() => _digests = digests);
        }
      }),
    );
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
          onChanged: _recompute,
        ),
        if (_digests.isNotEmpty) ...[
          const SizedBox(height: WeChat.sectionGap),
          for (final entry in _digests.entries) ...[
            DevToolOutput(label: entry.key, text: entry.value),
            const SizedBox(height: WeChat.sectionGap),
          ],
        ],
      ],
    );
  }
}

/// A fresh random UUID (v4) on demand.
class UuidTool extends StatefulWidget {
  /// Creates the tool.
  const UuidTool({super.key});

  @override
  State<UuidTool> createState() => _UuidToolState();
}

class _UuidToolState extends State<UuidTool> {
  String _uuid = '';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.tonalIcon(
            onPressed: () => setState(() => _uuid = uuidV4()),
            icon: const Icon(Icons.casino_outlined, size: 18),
            label: Text(l10n.devtoolsGenerate),
          ),
        ),
        const SizedBox(height: WeChat.sectionGap),
        DevToolOutput(
          label: l10n.devtoolsOutput,
          text: _uuid,
          emptyHint: l10n.devtoolsOutputEmpty,
        ),
      ],
    );
  }
}

/// Unix timestamp or ISO 8601 in, every common rendering out.
class TimestampTool extends StatefulWidget {
  /// Creates the tool.
  const TimestampTool({super.key});

  @override
  State<TimestampTool> createState() => _TimestampToolState();
}

class _TimestampToolState extends State<TimestampTool> {
  final _controller = TextEditingController();
  TimestampConversion? _conversion;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _recompute(String text) {
    final moment = parseTimestamp(text);
    final l10n = AppLocalizations.of(context);
    setState(() {
      _conversion = moment == null ? null : TimestampConversion(moment);
      // Typing a partial value is normal, but a finished wrong one should
      // not fail silently — the user cannot tell "not a timestamp" from
      // "no result yet" without a line saying so.
      _error = moment == null && text.trim().isNotEmpty
          ? l10n.devtoolsErrorTimestamp
          : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final conversion = _conversion;
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        DevToolInput(
          label: l10n.devtoolsInput,
          controller: _controller,
          hint: l10n.devtoolsTimestampHint,
          minLines: 1,
          maxLines: 3,
          onChanged: _recompute,
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: WeChat.sectionGap),
            child: DevToolError(_error!),
          ),
        if (conversion != null) ...[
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
                      onPressed: () => copyDevToolText(
                        context,
                        _conversionText(l10n, conversion),
                      ),
                    ),
                  ),
                  FactLine(
                    l10n.devtoolsTimestampUnixSeconds,
                    '${conversion.unixSeconds}',
                  ),
                  FactLine(
                    l10n.devtoolsTimestampUnixMillis,
                    '${conversion.unixMillis}',
                  ),
                  FactLine(l10n.devtoolsTimestampIsoUtc, conversion.isoUtc),
                  FactLine(l10n.devtoolsTimestampIsoLocal, conversion.isoLocal),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// The whole conversion as copyable text, one labelled line per field.
  String _conversionText(AppLocalizations l10n, TimestampConversion c) =>
      '${l10n.devtoolsTimestampUnixSeconds}: ${c.unixSeconds}\n'
      '${l10n.devtoolsTimestampUnixMillis}: ${c.unixMillis}\n'
      '${l10n.devtoolsTimestampIsoUtc}: ${c.isoUtc}\n'
      '${l10n.devtoolsTimestampIsoLocal}: ${c.isoLocal}';
}

/// Colour format conversion 鈥擧EX, RGB and HSL of whatever parses.
class ColorTool extends StatefulWidget {
  /// Creates the tool.
  const ColorTool({super.key});

  @override
  State<ColorTool> createState() => _ColorToolState();
}

class _ColorToolState extends State<ColorTool> {
  final _controller = TextEditingController();
  RgbColor? _color;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _recompute(String text) {
    final color = text.trim().isEmpty ? null : parseColor(text);
    final l10n = AppLocalizations.of(context);
    setState(() {
      _color = color;
      _error = color == null && text.trim().isNotEmpty
          ? l10n.devtoolsErrorColor
          : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final color = _color;
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        DevToolInput(
          label: l10n.devtoolsInput,
          controller: _controller,
          hint: l10n.devtoolsColorHint,
          minLines: 1,
          maxLines: 2,
          onChanged: _recompute,
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: WeChat.sectionGap),
            child: DevToolError(_error!),
          ),
        if (color != null) ...[
          const SizedBox(height: WeChat.sectionGap),
          DevToolOutput(label: l10n.devtoolsColorHex, text: colorToHex(color)),
          const SizedBox(height: WeChat.sectionGap),
          DevToolOutput(label: l10n.devtoolsColorRgb, text: colorToRgb(color)),
          const SizedBox(height: WeChat.sectionGap),
          DevToolOutput(
            label: l10n.devtoolsColorHsl,
            text: colorToHsl(color),
            trailing: _ColorSwatch(color),
          ),
        ],
      ],
    );
  }
}

/// The parsed colour shown as a small swatch beside the output label.
class _ColorSwatch extends StatelessWidget {
  const _ColorSwatch(this.color);

  final RgbColor color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 20,
      height: 20,
      margin: const EdgeInsets.only(right: 8),
      decoration: BoxDecoration(
        color: Color.fromARGB(255, color.r, color.g, color.b),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: WeChatColors.of(context).borderStrong),
      ),
    );
  }
}

/// A random password from the enabled character sets.
class PasswordTool extends StatefulWidget {
  /// Creates the tool.
  const PasswordTool({super.key});

  @override
  State<PasswordTool> createState() => _PasswordToolState();
}

class _PasswordToolState extends State<PasswordTool> {
  int _length = 16;
  bool _upper = true;
  bool _lower = true;
  bool _digits = true;
  bool _symbols = false;
  String _password = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    // A password tool that opens empty asks the user to press a button
    // before it shows anything — the defaults are valid, so show one.
    _password = generatePassword(
      length: _length,
      upper: _upper,
      lower: _lower,
      digits: _digits,
      symbols: _symbols,
    );
  }

  void _generate() {
    try {
      setState(() {
        _password = generatePassword(
          length: _length,
          upper: _upper,
          lower: _lower,
          digits: _digits,
          symbols: _symbols,
        );
        _error = null;
      });
    } on ArgumentError {
      setState(() {
        _password = '';
        _error = AppLocalizations.of(context).devtoolsErrorPasswordOptions;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = WeChatColors.of(context);
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(WeChat.cardPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // On a narrow card the label and the slider compete for the
                // same row; stacking them keeps the slider usable instead of
                // squeezing it to a sliver.
                LayoutBuilder(
                  builder: (context, constraints) {
                    final label = Text(
                      '${l10n.devtoolsPasswordLength}: $_length',
                      style: TextStyle(
                        fontSize: WeChat.fontSizeMeta,
                        color: colors.secondaryText,
                      ),
                    );
                    final slider = Slider(
                      value: _length.toDouble(),
                      min: 4,
                      max: 64,
                      divisions: 60,
                      onChanged: (value) =>
                          setState(() => _length = value.round()),
                      // Regenerate once the drag ends rather than on every
                      // tick — a new password per pixel is just noise.
                      onChangeEnd: (_) => _generate(),
                    );
                    if (constraints.maxWidth < 400) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [label, slider],
                      );
                    }
                    return Row(
                      children: [
                        label,
                        Expanded(child: slider),
                      ],
                    );
                  },
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    // Changing an option regenerates: a password generated
                    // under the old settings sitting next to the new ones
                    // reads as if it were made with them.
                    FilterChip(
                      label: Text(l10n.devtoolsPasswordUpper),
                      selected: _upper,
                      onSelected: (v) {
                        setState(() => _upper = v);
                        _generate();
                      },
                    ),
                    FilterChip(
                      label: Text(l10n.devtoolsPasswordLower),
                      selected: _lower,
                      onSelected: (v) {
                        setState(() => _lower = v);
                        _generate();
                      },
                    ),
                    FilterChip(
                      label: Text(l10n.devtoolsPasswordDigits),
                      selected: _digits,
                      onSelected: (v) {
                        setState(() => _digits = v);
                        _generate();
                      },
                    ),
                    FilterChip(
                      label: Text(l10n.devtoolsPasswordSymbols),
                      selected: _symbols,
                      onSelected: (v) {
                        setState(() => _symbols = v);
                        _generate();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: _generate,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(l10n.devtoolsPasswordGenerate),
                ),
              ],
            ),
          ),
        ),
        if (_error != null) DevToolError(_error!),
        const SizedBox(height: WeChat.sectionGap),
        DevToolOutput(
          label: l10n.devtoolsOutput,
          text: _password,
          emptyHint: l10n.devtoolsOutputEmpty,
        ),
      ],
    );
  }
}

/// The next run times of a five-field cron expression.
class CronTool extends StatefulWidget {
  /// Creates the tool.
  const CronTool({super.key});

  @override
  State<CronTool> createState() => _CronToolState();
}

class _CronToolState extends State<CronTool> {
  final _controller = TextEditingController();
  List<DateTime>? _runs;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _recompute(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _runs = null;
        _error = null;
      });
      return;
    }
    try {
      final schedule = CronSchedule.parse(trimmed);
      setState(() {
        _runs = schedule.nextRuns(DateTime.now(), count: 5);
        _error = null;
      });
    } on FormatException {
      setState(() {
        _runs = null;
        _error = AppLocalizations.of(context).devtoolsErrorBadCron;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final runs = _runs;
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        DevToolInput(
          label: l10n.devtoolsCronExpression,
          controller: _controller,
          hint: '*/15 9-18 * * MON-FRI',
          minLines: 1,
          maxLines: 2,
          onChanged: _recompute,
        ),
        if (_error != null) DevToolError(_error!),
        if (runs != null) ...[
          const SizedBox(height: WeChat.sectionGap),
          if (runs.isEmpty)
            HintText(l10n.devtoolsCronNoRuns)
          else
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
                        onPressed: () => copyDevToolText(
                          context,
                          runs
                              .map(
                                (run) =>
                                    '${l10n.devtoolsCronNextRun}: '
                                    '${run.toLocal()}',
                              )
                              .join('\n'),
                        ),
                      ),
                    ),
                    for (final run in runs)
                      FactLine(
                        l10n.devtoolsCronNextRun,
                        run.toLocal().toString(),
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
