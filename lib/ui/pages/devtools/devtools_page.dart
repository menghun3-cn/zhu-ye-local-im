import 'package:flutter/material.dart';

import '../../l10n/generated/app_localizations.dart';
import '../../wechat/theme.dart';
import 'codec_tools.dart';
import 'http_tool.dart';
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
  /// The open tool is controlled from above when [onOpenToolIndexChanged]
  /// is provided: the My page owns the index so that its single `PopScope`
  /// can step the system back button through both navigation levels. Without
  /// the callback the page keeps the index itself, which is what a standalone
  /// use (and the widget tests) wants.
  const DevtoolsPage({
    super.key,
    this.openToolIndex,
    this.onOpenToolIndexChanged,
  });

  /// The open tool's index, or null for the list. Only read while
  /// [onOpenToolIndexChanged] is set.
  final int? openToolIndex;

  /// Called with the new open index — null included — whenever navigation
  /// inside the toolbox changes level.
  final ValueChanged<int?>? onOpenToolIndexChanged;

  @override
  State<DevtoolsPage> createState() => _DevtoolsPageState();
}

class _DevtoolsPageState extends State<DevtoolsPage> {
  /// The index this page tracks itself when nobody above controls it.
  int? _openFallback;

  /// The open tool's index: the parent's when it controls navigation,
  /// this page's own otherwise.
  int? get _open => widget.onOpenToolIndexChanged == null
      ? _openFallback
      : widget.openToolIndex;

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
      icon: Icons.code,
      title: l10n.devtoolsToolXml,
      builder: () => const XmlTool(),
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
      icon: Icons.alarm,
      title: l10n.devtoolsToolCron,
      builder: () => const CronTool(),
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
      icon: Icons.difference,
      title: l10n.devtoolsToolDiff,
      builder: () => const DiffTool(),
    ),
    _ToolEntry(
      icon: Icons.qr_code_2,
      title: l10n.devtoolsToolQr,
      builder: () => const QrTool(),
    ),
    _ToolEntry(
      icon: Icons.http,
      title: l10n.devtoolsToolHttp,
      builder: () => const HttpTool(),
    ),
  ];

  void _setOpen(int? index) {
    setState(() => _openFallback = index);
    widget.onOpenToolIndexChanged?.call(index);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final open = _open;
    // No PopScope here on purpose: this page lives inside the shell's
    // IndexedStack, so a PopScope registered at this depth would intercept
    // the system back button on *every* tab. The My page owns the single
    // PopScope for the whole sub-page stack and reaches this level through
    // [DevtoolsPage.onOpenToolIndexChanged].
    return open != null ? _buildTool(l10n, open) : _buildList(l10n);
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
    // A GridView with a fixed cell height, not a Wrap of fixed-width cards
    // and not an aspect ratio: the column count still adapts to the width,
    // the cell height is whatever the card needs at this text scale, and
    // neither a narrow window nor a 200% font can push content outside its
    // cell. `childAspectRatio` was the bug — it derived height from width,
    // so every narrow column overflowed.
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    return GridView.builder(
      padding: WeChat.pagePadding,
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 170,
        mainAxisSpacing: WeChat.sectionGap,
        crossAxisSpacing: WeChat.sectionGap,
        // ~84px of card at 1x text (padding, icon, gap, one title line);
        // the text-sized share grows with the scale so a large-font user
        // does not get a title clipped by the cell.
        mainAxisExtent: 78 + 20 * textScale,
      ),
      itemCount: tools.length,
      itemBuilder: (context, i) => _ToolCard(
        icon: tools[i].icon,
        title: tools[i].title,
        onTap: () => _setOpen(i),
      ),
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
            icon: Icon(
              Directionality.of(context) == TextDirection.rtl
                  ? Icons.arrow_forward
                  : Icons.arrow_back,
            ),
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

/// One cell of the tool grid: icon above name, like an app launcher.
class _ToolCard extends StatelessWidget {
  const _ToolCard({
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
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(WeChat.cardRadius),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: WeChat.cardPadding,
            vertical: 14,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // `brandStrong`, not `brand`: the tile *is* a clickable brand
              // action, and plain `brand` green on the card measures ~2.4:1
              // — under the 3:1 a meaningful glyph needs. The strong
              // variant clears AA in both themes.
              Icon(icon, size: 30, color: colors.brandStrong),
              const SizedBox(height: 8),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: WeChat.fontSizeMeta,
                  fontWeight: FontWeight.w500,
                  color: colors.bubbleText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
