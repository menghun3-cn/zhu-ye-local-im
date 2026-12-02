import 'package:flutter/material.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../wechat/theme.dart';
import 'codec_tools.dart';
import 'misc_tools.dart';
import 'qr_tool.dart';
import 'text_tools.dart';

/// One entry in the toolbox: what it is called and what it opens.
class _ToolEntry {
  const _ToolEntry({
    required this.icon,
    required this.title,
    required this.builder,
  });

  /// The tool's glyph in the list.
  final IconData icon;

  /// The tool's name, resolved at build time so it follows the locale.
  final String title;

  /// Builds the tool's content.
  final Widget Function() builder;
}

/// The developer toolbox: a list of small utilities, each one page deep.
///
/// The page owns its own navigation — My page's sub-page mechanism gives it
/// one header ("Developer Toolbox") and one back button, and inside that the
/// toolbox swaps between the tool list and the open tool with a second,
/// narrower header. Two levels of "back" would be one too many; this is the
/// same pattern a file manager's sidebar uses.
class DevtoolsPage extends StatefulWidget {
  /// Creates the toolbox page.
  ///
  /// [onBack] is the way out of the toolbox itself — the My page's sub-page
  /// mechanism passes its close callback so the system back button steps
  /// out one level at a time instead of leaving the app. [onOpenChanged]
  /// reports whether a tool is open so the parent can show exactly one
  /// back affordance at a time.
  const DevtoolsPage({super.key, this.onBack, this.onOpenChanged});

  /// Called when the system back button is pressed on the tool list.
  final VoidCallback? onBack;

  /// Called with true when a tool opens and false when the list returns.
  final ValueChanged<bool>? onOpenChanged;

  @override
  State<DevtoolsPage> createState() => _DevtoolsPageState();
}

class _DevtoolsPageState extends State<DevtoolsPage> {
  /// The index of the open tool, or null for the list.
  int? _open;

  List<_ToolEntry> _tools(AppLocalizations l10n) => [
    _ToolEntry(
      icon: Icons.data_object,
      title: l10n.devtoolsToolBase64,
      builder: () => const Base64Tool(),
    ),
    _ToolEntry(
      icon: Icons.link,
      title: l10n.devtoolsToolUrl,
      builder: () => const UrlCodecTool(),
    ),
    _ToolEntry(
      icon: Icons.data_object_outlined,
      title: l10n.devtoolsToolJson,
      builder: () => const JsonTool(),
    ),
    _ToolEntry(
      icon: Icons.fingerprint,
      title: l10n.devtoolsToolHash,
      builder: () => const HashTool(),
    ),
    _ToolEntry(
      icon: Icons.badge_outlined,
      title: l10n.devtoolsToolUuid,
      builder: () => const UuidTool(),
    ),
    _ToolEntry(
      icon: Icons.schedule,
      title: l10n.devtoolsToolTimestamp,
      builder: () => const TimestampTool(),
    ),
    _ToolEntry(
      icon: Icons.palette_outlined,
      title: l10n.devtoolsToolColor,
      builder: () => const ColorTool(),
    ),
    _ToolEntry(
      icon: Icons.analytics_outlined,
      title: l10n.devtoolsToolWordCount,
      builder: () => const WordCountTool(),
    ),
    _ToolEntry(
      icon: Icons.password_outlined,
      title: l10n.devtoolsToolPassword,
      builder: () => const PasswordTool(),
    ),
    _ToolEntry(
      icon: Icons.text_fields,
      title: l10n.devtoolsToolRegex,
      builder: () => const RegexTool(),
    ),
    _ToolEntry(
      icon: Icons.qr_code_2,
      title: l10n.devtoolsToolQr,
      builder: () => const QrTool(),
    ),
  ];

  void _setOpen(int? index) {
    setState(() => _open = index);
    widget.onOpenChanged?.call(index != null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final open = _open;
    // The toolbox is in-page navigation, not routes, so the system back
    // button would otherwise leave the whole app — taking every typed input
    // with it. PopScope turns it into "one level up": an open tool closes
    // to the list, the list closes to the My page's cards.
    return PopScope(
      canPop: open == null && widget.onBack == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (open != null) {
          _setOpen(null);
        } else {
          widget.onBack?.call();
        }
      },
      child: open != null ? _buildTool(l10n, open) : _buildList(l10n),
    );
  }

  Widget _buildTool(AppLocalizations l10n, int open) {
    final tool = _tools(l10n)[open];
    return Column(
      children: [
        _ToolHeader(title: tool.title, onBack: () => _setOpen(null)),
        Expanded(child: tool.builder()),
      ],
    );
  }

  Widget _buildList(AppLocalizations l10n) {
    final tools = _tools(l10n);
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        for (var i = 0; i < tools.length; i++) ...[
          if (i > 0) const SizedBox(height: WeChat.sectionGap),
          _ToolTile(
            icon: tools[i].icon,
            title: tools[i].title,
            onTap: () => _setOpen(i),
          ),
        ],
      ],
    );
  }
}

/// The header above an open tool: a back arrow and the tool's name.
///
/// Deliberately not [SubPageHeader]: that widget is the My page's own
/// sub-page chrome and carries the page title; this one is one level deeper
/// and only has to say which tool is open and how to leave it.
class _ToolHeader extends StatelessWidget {
  const _ToolHeader({required this.title, required this.onBack});

  /// The open tool's name.
  final String title;

  /// Returns to the tool list.
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final colors = WeChatColors.of(context);
    final l10n = AppLocalizations.of(context);
    // Same metrics as SubPageHeader: when a tool opens, this header swaps
    // in for the My page's own, and any difference in padding or title size
    // would read as the whole page jumping.
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: colors.pageBackground,
        border: Border(bottom: BorderSide(color: colors.divider, width: 1)),
      ),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: onBack,
            tooltip: l10n.back,
          ),
          const SizedBox(width: 8),
          Text(
            title,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: colors.bubbleText,
            ),
          ),
        ],
      ),
    );
  }
}

/// One row of the tool list: icon, name, chevron.
class _ToolTile extends StatelessWidget {
  const _ToolTile({
    required this.icon,
    required this.title,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = WeChatColors.of(context);
    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(WeChat.cardRadius),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: WeChat.cardPadding,
            vertical: 14,
          ),
          child: Row(
            children: [
              Icon(icon, size: 22, color: colors.bubbleText),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: WeChat.fontSizeLabel,
                    fontWeight: FontWeight.w500,
                    color: colors.bubbleText,
                  ),
                ),
              ),
              Icon(Icons.chevron_right, size: 20, color: colors.secondaryText),
            ],
          ),
        ),
      ),
    );
  }
}
