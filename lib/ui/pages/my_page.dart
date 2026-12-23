import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app.dart';
import '../../core/core.dart';
import '../controller_scope.dart';
import '../external_links.dart';
import '../l10n/generated/app_localizations.dart';
import '../screenshot/screenshot_service.dart';
import '../seams.dart';
import '../update_notice.dart';
import '../update_session.dart';
import '../wechat/theme.dart';
import '../widgets.dart';
import 'about_page.dart';
import 'clipboard_page.dart';
import 'devtools/devtools_page.dart';
import 'devices_page.dart';
import 'screenshot_page.dart';
import 'settings_page.dart';
import 'troubleshooting_page.dart';

const String _qqGroupUrl = 'https://qm.qq.com/q/rpttgcx0MC';

/// Which sub-page is shown.
enum _SubPage {
  devices,
  clipboard,
  screenshot,
  devtools,
  settings,
  troubleshooting,
  about,
}

/// One card in the "My" page, representing a low-frequency surface.
///
/// Each card shows the surface's icon, title, a short summary of the most
/// useful information, and a button to open the full surface.
class _MyCard extends StatelessWidget {
  const _MyCard({
    required this.icon,
    required this.title,
    required this.summary,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String summary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = WeChatColors.of(context);
    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(WeChat.controlRadius),
        child: Padding(
          padding: const EdgeInsets.all(WeChat.cardPadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 24, color: colors.bubbleText),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: WeChat.fontSizePreview,
                        fontWeight: FontWeight.w600,
                        color: colors.bubbleText,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                summary,
                style: TextStyle(
                  fontSize: WeChat.fontSizeMeta,
                  color: colors.secondaryText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The "My" page, aggregating low-frequency surfaces.
///
/// This page shows cards for the low-frequency surfaces and outward
/// destinations a user reaches for after the main work is done. Surface cards
/// display a short summary and open a sub-page; the feedback card hands the
/// QQ group address to the platform's browser instead.
class MyPage extends StatefulWidget {
  const MyPage({
    super.key,
    required this.seams,
    this.update,
    this.installSession,
    this.openAboutRequests = 0,
    this.onUpdateBusyChanged,
    this.isVisible = true,
    this.ai,
  });

  /// The platform facts a page needs but the controller does not carry.
  final PlatformSeams seams;

  /// Whether a newer build has been published, when this page was given
  /// something that knows.
  final UpdateNotice? update;

  /// The update the shell is carrying out, when there is one.
  ///
  /// Handed to the About card, which is where an install's progress, its
  /// question and its failure are shown. The session outlives this page �?it
  /// is owned by the shell �?so a download that is under way when the user
  /// backs out to the card list is still there when they return.
  final UpdateInstallSession? installSession;

  /// How many times the rail's update entry has asked for the About card.
  ///
  /// The session owns the install itself �?the press reaches it directly �?so
  /// all this page owes a request is the sub-page the card lives on: a press
  /// that landed on the card list would have started a download the user
  /// cannot see. A counter rather than a flag, so that every press is a
  /// request even when the card was already open.
  final int openAboutRequests;

  /// What the shell's rail entry should hear about the phases of an update.
  ///
  /// The rail has no room for a download's progress, so the one thing it needs
  /// from the card is whether its own entry may be pressed: while a download or
  /// the closing hand-over is in flight a second press must not be possible.
  final ValueChanged<bool>? onUpdateBusyChanged;

  /// Whether this page is the surface the shell is currently showing.
  ///
  /// The shell keeps every surface alive in an `IndexedStack`, so a widget
  /// can only offer "the system back button does something here" while it is
  /// on stage. When [isVisible] is false the `PopScope` below must not hold
  /// the route — otherwise the back button would be swallowed on every tab
  /// and a hidden sub-page would eat presses meant for the visible surface.
  final bool isVisible;

  /// The AI stack, handed down to the Devices surface so a conversation
  /// opened from it gets the same composer tools as one opened in the
  /// Conversations tab — see [ConversationView.ai].
  final AiRuntime? ai;

  @override
  State<MyPage> createState() => _MyPageState();
}

class _MyPageState extends State<MyPage> {
  /// Which sub-page is currently shown, or null for the card list.
  _SubPage? _currentSubPage;

  /// The index of the developer-toolbox tool currently open, or null.
  ///
  /// The toolbox navigates one level deeper than this page's own sub-page
  /// chrome, so while a tool is open the outer header steps aside — two
  /// back arrows on screen would offer two different "back" destinations.
  /// The index lives here rather than inside [DevtoolsPage] so that this
  /// page's single `PopScope` can step the system back button through both
  /// levels: tool → tool list → card list → app exit.
  int? _devtoolsToolIndex;

  /// Tells the rail whether the About card's own check is in flight.
  void _reportBusy(bool busy) => widget.onUpdateBusyChanged?.call(busy);

  /// Reports that the About card's own check has reached [busy].
  ///
  /// This is called by the About card. The install's phases are not reported
  /// here — the shell hears those from the session directly, which is what
  /// lets the download survive this page never being built at all.
  void _setUpdateLocked(bool busy) => _reportBusy(busy);

  @override
  void didUpdateWidget(MyPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.openAboutRequests == oldWidget.openAboutRequests) return;
    // The press that started the install wants the card that shows it: the
    // download's progress, the question before closing, the failure sentence.
    _currentSubPage = _SubPage.about;
  }

  /// Opens a sub-page.
  void _openSubPage(_SubPage page) {
    _devtoolsToolIndex = null;
    setState(() => _currentSubPage = page);
  }

  /// Closes the current sub-page and returns to the card list.
  void _closeSubPage() {
    _devtoolsToolIndex = null;
    setState(() => _currentSubPage = null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final controller = ControllerScope.of(context);
    final incoming =
        controller.incomingDirectory ?? widget.seams.defaultIncomingDirectory;

    final content = _currentSubPage != null
        ? _buildSubPage(context, l10n, controller, incoming)
        : _buildCardList(context, l10n, controller, incoming);

    // This page's sub-pages are in-page navigation, not routes, so without
    // this the system back button would leave the whole app — taking every
    // typed input with it. PopScope turns it into "one level up": an open
    // toolbox tool closes to the tool list, any other sub-page closes to the
    // card list, and the card list itself pops the route as before.
    //
    // The shell keeps every surface alive in an IndexedStack, so the gate is
    // only closed while this page is actually on stage: a hidden My page must
    // never hold the route, or the back button would stop exiting the app on
    // every other tab and a press would silently close a sub-page nobody can
    // see.
    return PopScope(
      canPop: !(widget.isVisible && _currentSubPage != null),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // A soft keyboard owns the first back press: dismissing it is the
        // platform's convention, and stepping a navigation level while the
        // user is still typing would steal the press — and the input.
        if (MediaQuery.viewInsetsOf(context).bottom > 0) {
          FocusManager.instance.primaryFocus?.unfocus();
          return;
        }
        if (_currentSubPage == _SubPage.devtools &&
            _devtoolsToolIndex != null) {
          setState(() => _devtoolsToolIndex = null);
        } else {
          _closeSubPage();
        }
      },
      child: content,
    );
  }

  /// Builds the card list — the page's default surface.
  Widget _buildCardList(
    BuildContext context,
    AppLocalizations l10n,
    LocalTransferController controller,
    String? incoming,
  ) {
    return ListView(
      padding: WeChat.pagePadding,
      children: [
        SectionHeader(title: l10n.myPageTitle),
        _MyCard(
          icon: Icons.devices_outlined,
          title: l10n.myCardDevices,
          summary: l10n.myCardDevicesSummary(controller.peers.length),
          onTap: () => _openSubPage(_SubPage.devices),
        ),
        const SizedBox(height: WeChat.sectionGap),
        _MyCard(
          icon: Icons.content_paste_outlined,
          title: l10n.myCardClipboard,
          summary: controller.clipboardMode == ClipboardMode.off
              ? l10n.myCardClipboardSummaryDisabled
              : l10n.myCardClipboardSummary,
          onTap: () => _openSubPage(_SubPage.clipboard),
        ),
        // The screenshot card exists only where the feature can run: the
        // capture overlay, the pins and the global hotkey are all Windows
        // machinery, and a card on Android would lead to a page that can do
        // nothing.
        if (widget.seams.platform == DevicePlatform.windows) ...[
          const SizedBox(height: WeChat.sectionGap),
          _screenshotCard(controller, l10n),
        ],
        const SizedBox(height: WeChat.sectionGap),
        _MyCard(
          icon: Icons.build_outlined,
          title: l10n.myCardDevTools,
          summary: l10n.myCardDevToolsSummary,
          onTap: () => _openSubPage(_SubPage.devtools),
        ),
        const SizedBox(height: WeChat.sectionGap),
        _MyCard(
          icon: Icons.settings_outlined,
          title: l10n.myCardSettings,
          // The folder that would actually be used, not only the one the user
          // typed: the platform default is a real destination too, so "unset"
          // is honest only when neither exists.
          summary: incoming == null
              ? l10n.myCardSettingsSummaryUnset
              : l10n.myCardSettingsSummary,
          onTap: () => _openSubPage(_SubPage.settings),
        ),
        const SizedBox(height: WeChat.sectionGap),
        _MyCard(
          icon: Icons.healing_outlined,
          title: l10n.myCardTroubleshooting,
          summary: l10n.myCardTroubleshootingSummary,
          onTap: () => _openSubPage(_SubPage.troubleshooting),
        ),
        const SizedBox(height: WeChat.sectionGap),
        _MyCard(
          icon: Icons.chat_bubble_outline,
          title: l10n.myCardFeedback,
          summary: l10n.myCardFeedbackSummary,
          onTap: () => unawaited(LinkResolution.opener.open(_qqGroupUrl)),
        ),
        const SizedBox(height: WeChat.sectionGap),
        _MyCard(
          icon: Icons.announcement,
          title: l10n.myCardAbout,
          summary: _aboutSummary(widget.update, l10n),
          onTap: () => _openSubPage(_SubPage.about),
        ),
      ],
    );
  }

  Widget _screenshotCard(
    LocalTransferController controller,
    AppLocalizations l10n,
  ) {
    Widget card(String summary) => _MyCard(
      icon: Icons.screenshot_monitor_outlined,
      title: l10n.myCardScreenshot,
      summary: summary,
      onTap: () => _openSubPage(_SubPage.screenshot),
    );
    if (!controller.screenshotEnabled) {
      return card(l10n.myCardScreenshotSummaryDisabled);
    }
    final service = screenshotService;
    if (service == null) return card(l10n.screenshotHotkeyUnavailable);
    return ValueListenableBuilder(
      valueListenable: service.hotkeyUnavailable,
      builder: (_, unavailable, _) => card(
        unavailable
            ? l10n.screenshotHotkeyUnavailable
            : l10n.myCardScreenshotSummaryEnabled,
      ),
    );
  }

  /// Builds the content for the currently selected sub-page.
  Widget _buildSubPage(
    BuildContext context,
    AppLocalizations l10n,
    LocalTransferController controller,
    String? incoming,
  ) {
    final page = switch (_currentSubPage) {
      _SubPage.devices => Column(
        children: [
          SubPageHeader(title: l10n.tabDevices, onBack: _closeSubPage),
          Expanded(
            child: DevicesPage(
              defaultIncomingDirectory: incoming,
              localAddresses: widget.seams.localAddresses,
              onConversationRequested: (_) {},
              ai: widget.ai,
            ),
          ),
        ],
      ),
      _SubPage.clipboard => Column(
        children: [
          SubPageHeader(title: l10n.tabClipboard, onBack: _closeSubPage),
          const Expanded(child: ClipboardPage()),
        ],
      ),
      _SubPage.screenshot => Column(
        children: [
          SubPageHeader(title: l10n.myCardScreenshot, onBack: _closeSubPage),
          if (widget.isVisible) const Expanded(child: ScreenshotPage()),
        ],
      ),
      _SubPage.devtools => Column(
        children: [
          // The toolbox's own header takes over while a tool is open, so
          // exactly one back arrow is on screen at a time.
          if (_devtoolsToolIndex == null)
            SubPageHeader(title: l10n.devtoolsTitle, onBack: _closeSubPage),
          Expanded(
            child: DevtoolsPage(
              openToolIndex: _devtoolsToolIndex,
              onOpenToolIndexChanged: (index) =>
                  setState(() => _devtoolsToolIndex = index),
            ),
          ),
        ],
      ),
      _SubPage.settings => Column(
        children: [
          SubPageHeader(title: l10n.tabSettings, onBack: _closeSubPage),
          Expanded(child: SettingsPage(seams: widget.seams)),
        ],
      ),
      _SubPage.troubleshooting => Column(
        children: [
          SubPageHeader(
            title: l10n.troubleshootingTitle,
            onBack: _closeSubPage,
          ),
          const Expanded(child: TroubleshootingPage()),
        ],
      ),
      _SubPage.about => Column(
        children: [
          SubPageHeader(title: l10n.tabAbout, onBack: _closeSubPage),
          Expanded(
            child: AboutPage(
              session: widget.installSession,
              onUpdateBusyChanged: _setUpdateLocked,
            ),
          ),
        ],
      ),
      _ => const SizedBox.shrink(),
    };
    return page;
  }

  String _aboutSummary(UpdateNotice? update, AppLocalizations l10n) {
    if (update == null) return l10n.myCardAboutSummary(appVersion);
    final version = update.version;
    if (version == null) return l10n.myCardAboutSummary(appVersion);
    return l10n.myCardAboutSummaryUpdate(version);
  }
}
