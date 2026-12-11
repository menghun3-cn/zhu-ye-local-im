import 'dart:async';

import 'package:flutter/material.dart';

import '../app/app.dart';
import '../core/core.dart';
import 'controller_scope.dart';
import 'dialogs.dart';
import 'l10n/generated/app_localizations.dart';
import 'nav_rail.dart';
import 'pages/ai_page.dart';
import 'pages/conversations_page.dart';
import 'pages/my_page.dart';
import 'pages/transfers_page.dart';
import 'seams.dart';
import 'update_check.dart';
import 'update_install.dart';
import 'update_notice.dart';
import 'update_session.dart';
import 'wechat/theme.dart';

/// Where the Conversations surface sits, for the one place that has to name it.
///
/// It leads the list: talking to somebody is what the app is for.
///
/// The shell builds the pages and the destinations from the same ordered list,
/// so every index is already in the same order by construction. Only the
/// indices that machinery has to name get a constant; a full set would be five
/// names kept in step with a list for no gain.
const int _conversationsSurface = 0;

/// The top-level surfaces, and the way between them.
///
/// The My surface aggregates the low-frequency pages (Devices, Clipboard,
/// Settings, About) and is where an update is carried out from the rail's entry.
/// That is worth stating here rather than leaving it to the About page's own
/// documentation, because it is a fact about the *shell's* indices: the rail's
/// update entry switches to it rather than leaving the application, so pressing
/// that entry moves the same selection a press on the My destination moves.
/// The two are kept in step by [_HomeShellState._mySurface] being written
/// once, which is the whole of why it exists — see its own doc.
class HomeShell extends StatefulWidget {
  /// Shows the surfaces for [seams].
  const HomeShell({super.key, required this.seams, this.update, this.ai});

  /// The platform facts a page needs but the controller does not carry —
  /// where a Transfer lands by default, and where the profile lives.
  final PlatformSeams seams;

  /// The AI stack the settings surface edits, or null on a Device with
  /// nowhere durable to keep one — see `AiRuntime`.
  final AiRuntime? ai;

  /// Whether a newer build has been published, when this shell was given
  /// something that knows.
  ///
  /// Held by the application rather than made here, because the question is
  /// asked once per run and this widget is rebuilt every time the controller
  /// reports a change: a notice created here would ask again on each rebuild.
  /// Nullable so that a tree assembled without one — a test that cares about
  /// something else — simply has no update entry, rather than reaching for the
  /// network to draw a rail it is not asking about.
  final UpdateNotice? update;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  /// Where the My surface sits.
  ///
  /// The rail's update entry brings this surface forward: it has nowhere to
  /// *put* an update — no room for a download's progress or for the sentence
  /// an attempt ends in — and the About card has both. Writing the index once
  /// is what keeps the entry and the My destination agreeing; two spellings
  /// of it would be two chances for the entry to open a surface that is not
  /// the one it thinks it is.
  ///
  /// The AI surface sits between Transfers and My when the Device can
  /// persist one, which shifts My one slot — the index is computed, not
  /// constant, for exactly that reason.
  int get _mySurface => widget.ai == null ? 2 : 3;

  /// The controller this shell is currently drawing.
  LocalTransferController? _controller;

  /// Unread counts change one message at a time, so the shell listens once and
  /// asks the controller for the total rather than maintaining a second count.
  StreamSubscription<void>? _changes;

  /// Native window activation, used to clear the taskbar marker.
  StreamSubscription<bool>? _windowActivity;

  bool _windowActive = true;
  bool _unreadShown = false;

  /// The conversation the user asked for from another surface, if any.
  ///
  /// The Devices surface cannot switch tabs itself — it does not know this
  /// shell exists — so it asks through a callback, and the request lands here
  /// until the Conversations surface has taken it. Connecting to a Device is
  /// the case this exists for: the user asked to talk to somebody, so the tab
  /// changes and that conversation is already open.
  Fingerprint? _requestedConversation;

  /// How many times the user has been brought to the Conversations surface.
  ///
  /// Arriving at a conversation is arriving *to type in it*: the next act is
  /// nearly always a message, and a composer that waits to be clicked first
  /// makes the user pay a click for something they already asked for. The
  /// page owns the field, so the shell cannot focus it — what it can say is
  /// "the user just asked for this surface", which is what this counter
  /// carries. A counter rather than a bool, so that asking twice asks twice:
  /// leaving the surface and coming back is a second arrival, not a repeat
  /// of the first.
  ///
  /// The application opens on the Conversations surface, so its first frame is
  /// an arrival too. Counting it is what lets a remembered conversation open
  /// ready to type in, rather than only after the user has visited another tab
  /// and come back.
  int _conversationArrivals = 1;

  /// The update this shell is carrying out, if any.
  ///
  /// Owned here rather than by the About card because the card is not always
  /// built — My builds it only while its sub-page is open — and a download
  /// that died with the page would be a download the user has to start over.
  /// The shell is the one widget that outlives every surface, which is what
  /// lets a fetch finish in the background and a finished package survive a
  /// restart — see `update_session.dart`.
  final UpdateInstallSession _installSession = UpdateInstallSession();

  /// Whether the session reports work in flight, for the rail's lock.
  bool _sessionBusy = false;

  /// The percentage the rail can show for the update in flight, or null.
  ///
  /// Tracked as the rounded number rather than the progress object: the entry
  /// draws exactly this and nothing else, and comparing it is what keeps a
  /// per-chunk report from rebuilding the rail faster than the number can
  /// change.
  int? _sessionPercent;

  /// How many times the rail's update entry has asked for the About card.
  ///
  /// The session owns the install itself — the press reaches it directly — so
  /// all the My page owes a request is the sub-page the card lives on. A
  /// counter rather than a flag, so that every press is a request even when
  /// the card was already open.
  int _aboutRequests = 0;

  /// The notice currently being listened to for restore lookups.
  UpdateNotice? _watchedUpdate;

  /// Whether an install is under way and the entry must go quiet.
  ///
  /// The shell cannot see into the About card, so the card reports the phases
  /// that must pin the entry: the update *check* the card runs on its own
  /// button. The install's own phases are heard from [_installSession]
  /// directly — a download or the closing hand-over locks the entry all the
  /// way through, while a package a restart found on disk stays unlocked so
  /// that a press is the apply.
  bool _updateLocked = false;

  /// Whether the one-time firewall offer has been asked for this run.
  ///
  /// The offer itself is once per install — [DeviceProfile.firewallCheckDone]
  /// is the persisted half — but the probe behind it is not free, so this
  /// flag keeps `didChangeDependencies` from queueing it on every rebuild.
  bool _firewallOfferAsked = false;

  @override
  void initState() {
    super.initState();
    _installSession.addListener(_syncSessionBusy);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = ControllerScope.of(context);
    _controller = controller;
    _changes ??= controller.changes.listen((_) => _syncUnread());
    _windowActivity ??= widget.seams.hostShell.windowActivity.listen(
      _setWindowActive,
    );
    _watchUpdate(widget.update);
    _syncUnread();
    // The firewall offer waits for the first frame rather than firing inside
    // didChangeDependencies: a dialog raised mid-build has no frame to land
    // on, and the probe itself can take a moment.
    if (!_firewallOfferAsked) {
      _firewallOfferAsked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(offerFirewallIfBlocked(context, controller));
      });
    }
  }

  /// Hears the session's reports for the rail's lock and label.
  void _syncSessionBusy() {
    final busy = _installSession.busy;
    final percent = _railPercent(_installSession.progress);
    if (busy == _sessionBusy && percent == _sessionPercent) return;
    setState(() {
      _sessionBusy = busy;
      _sessionPercent = percent;
    });
  }

  /// Follows [update] for the answer a restore is looked up from.
  ///
  /// The notice is the app's one answer to "is there a newer build", asked
  /// once as the application comes up and again on the interval the profile
  /// names. Whenever it lands on a version, the session is asked whether a
  /// download for it already finished on an earlier run — the package the
  /// update folder keeps is what makes a restart cheap.
  void _watchUpdate(UpdateNotice? update) {
    if (identical(update, _watchedUpdate)) return;
    _watchedUpdate?.removeListener(_restoreFetched);
    _watchedUpdate = update;
    update?.addListener(_restoreFetched);
    _restoreFetched();
  }

  /// Asks the session to look for a finished download once the notice has an
  /// answer worth restoring for.
  void _restoreFetched() {
    final answer = widget.update?.answer;
    if (answer?.outcome != UpdateOutcome.available) return;
    unawaited(_installSession.restore(answer!));
  }

  void _setWindowActive(bool active) {
    _windowActive = active;
    _syncUnread();
  }

  /// Mirrors "there is something unread in a window the user is not looking
  /// at" onto the native taskbar icon.
  ///
  /// The native runner also clears the overlay as soon as it sees activation;
  /// this call keeps the Dart-side state in step and clears it on hosts whose
  /// activity stream emits the same fact.
  void _syncUnread() {
    final controller = _controller;
    if (controller == null) return;
    final wanted = !_windowActive && controller.totalUnread > 0;
    if (wanted == _unreadShown) return;
    _unreadShown = wanted;
    unawaited(widget.seams.hostShell.setUnread(wanted));
  }

  @override
  void didUpdateWidget(HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The AI runtime opens asynchronously, so the surface can arrive after
    // first paint. It slots in at index 2 — a selection already sitting on
    // or past it (My was 2) must shift right with the list rather than have
    // the AI tab swapped in underneath the user.
    if (oldWidget.ai == null && widget.ai != null && _index >= 2) {
      _index++;
    }
    if (!identical(widget.update, oldWidget.update)) {
      _watchUpdate(widget.update);
    }
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    unawaited(_windowActivity?.cancel());
    _watchedUpdate?.removeListener(_restoreFetched);
    _installSession.removeListener(_syncSessionBusy);
    _installSession.dispose();
    super.dispose();
  }

  /// Brings surface [index] forward, counting it as an arrival when it is the
  /// Conversations one.
  ///
  /// Both roads into a surface go through here — the rail and the bottom bar
  /// hand their selections to it — so "the user asked for this tab" has one
  /// answer rather than two that could drift apart.
  void _select(int index) {
    setState(() {
      _index = index;
      if (index == _conversationsSurface) _conversationArrivals++;
    });
  }

  /// Brings the My surface forward and asks for the newer build to be
  /// installed.
  ///
  /// What the rail's update entry does when it is pressed. It used to leave the
  /// application for a browser, which made a user who had just been told a newer
  /// build exists go and fetch it by hand — the one thing an entry pinned to the
  /// rail should save them. It installs instead: the answer the entry was drawn
  /// from is *already here*, on the notice that found it, and the session is
  /// where the download lives — so the fetch starts on the press rather than
  /// waiting for the About card to be opened, and it keeps running if the user
  /// looks at something else meanwhile. The card has the room for the
  /// progress and the failure sentence, which is why the shell still brings
  /// its surface forward — and the About card itself, because a press that
  /// lands on the card list has shown the user nothing of the work it
  /// started.
  void _installUpdate() {
    final answer = widget.update?.answer;
    if (answer != null) unawaited(_installSession.install(answer));
    setState(() {
      _index = _mySurface;
      _aboutRequests++;
    });
  }

  /// Reports that the update a press started has reached [busy].
  ///
  /// [UpdateNotice] is the shell's own channel for the rail; this is the other
  /// direction, from the card the rail hands the work to. A second press must
  /// not be possible while a download or the closing hand-over is running, so
  /// the card tells the rail when it is that busy and when it has stopped.
  /// `busy == false` arrives when the download ended in a failure — at that
  /// point the same button is the retry, exactly as the card's own button is.
  void _setUpdateLocked(bool busy) {
    if (_updateLocked == busy) return;
    setState(() => _updateLocked = busy);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final controller = ControllerScope.of(context);
    // A Transfer that is waiting for this Device is the one thing worth
    // interrupting for, so the count rides on the destination itself.
    final waiting = controller.transfers
        .where((transfer) => transfer.needsDecision)
        .length;
    // What the user chose beats what the platform suggests. Resolved here
    // rather than inside each page so that "where do files go" has one answer
    // in the running app: three pages each resolving it their own way is three
    // chances to disagree.
    final incoming =
        controller.incomingDirectory ?? widget.seams.defaultIncomingDirectory;

    final pages = <Widget>[
      ConversationsPage(
        defaultIncomingDirectory: incoming,
        requestedPeer: _requestedConversation,
        focusRequest: _conversationArrivals,
        isVisible: _index == _conversationsSurface,
        ai: widget.ai,
        // Android's layout is the narrow kind — list and conversation are
        // separate screens — so restoring the last conversation there would
        // skip the list the user opened the app to see. Every other platform
        // keeps the pre-selection beside the list.
        restoresLastConversation:
            widget.seams.platform != DevicePlatform.android,
        localAddresses: widget.seams.localAddresses,
      ),
      TransfersPage(defaultIncomingDirectory: incoming),
      // The AI surface exists only where the stack can persist: a Device with
      // no durable directory would show providers that vanish at exit.
      if (widget.ai != null) AiPage(runtime: widget.ai!, seams: widget.seams),
      MyPage(
        seams: widget.seams,
        update: widget.update,
        installSession: _installSession,
        openAboutRequests: _aboutRequests,
        onUpdateBusyChanged: _setUpdateLocked,
        ai: widget.ai,
        // The shell keeps every surface alive in the IndexedStack below, so
        // "this page is on stage" is the only honest answer to whether its
        // PopScope may hold the route's back button.
        isVisible: _index == _mySurface,
      ),
    ];
    // The surfaces, in the order both layouts show them. One list rather
    // than one per layout: the rail and the bar are one decision about where to
    // put the same destinations, and a list each would be two places to forget
    // a new one — the AI entry is conditional on the same fact that gates its
    // page above, so the two can never disagree.
    //
    // Both surfaces that can raise the question carry the count, because they
    // count one thing: a Transfer waiting on an answer. It is met first in the
    // conversation it arrived in and answered on the Transfers surface.
    final surfaces = <_Surface>[
      _Surface(
        icon: Icons.forum_outlined,
        selectedIcon: Icons.forum,
        label: l10n.tabConversation,
        badge: waiting,
      ),
      _Surface(
        icon: Icons.swap_horiz_outlined,
        selectedIcon: Icons.swap_horiz,
        label: l10n.tabTransfers,
        badge: waiting,
      ),
      if (widget.ai != null)
        _Surface(
          icon: Icons.auto_awesome_outlined,
          selectedIcon: Icons.auto_awesome,
          label: l10n.tabAi,
        ),
      _Surface(
        icon: Icons.person_outline,
        selectedIcon: Icons.person,
        label: l10n.tabMy,
      ),
    ];

    // Wide windows get a rail, narrow ones a bar. The same six either way.
    final wide = MediaQuery.sizeOf(context).width >= 720;
    // Every surface, kept alive: switching tabs must not restart a page, and a
    // conversation half-typed into one must survive a look at another.
    final content = IndexedStack(index: _index, children: pages);
    final notice = widget.update;

    // The rail, with whatever belongs below its foot.
    Widget railWith(Widget? trailing) => AppNavRail(
      selectedIndex: _index,
      onDestinationSelected: _select,
      destinations: [
        // The rail draws one glyph per entry either way; the filled glyphs are
        // the bar's, which is how Material says "you are here".
        for (final surface in surfaces)
          NavRailDestination(
            icon: surface.icon,
            label: surface.label,
            badge: surface.badge,
          ),
      ],
      pinnedCount: 0,
      trailing: trailing,
    );

    // The update entry, when the notice has one to offer. Nothing while the
    // question is out, and nothing when the answer is "you are up to date": an
    // entry that is always there would be a permanent question mark on a rail
    // whose whole job is to be a map of where things are. Read out here rather
    // than inside the rail's own builder so that "nothing to say" can be no
    // entry at all — the rail's column has a gap between its children, and a
    // zero-height child would still be charged one.
    final rail = notice == null
        ? railWith(null)
        : ListenableBuilder(
            listenable: notice,
            builder: (context, _) {
              final version = notice.version;
              return railWith(
                version == null
                    ? null
                    : _UpdateEntry(
                        version: version,
                        onInstall: _installUpdate,
                        enabled: !_updateLocked && !_sessionBusy,
                        updating: _sessionBusy,
                        percent: _sessionPercent,
                      ),
              );
            },
          );

    return Scaffold(
      // No `AppBar` on purpose. The window's own title bar already carries the
      // application's name, and this Device's name is a fact about this Device
      // rather than about the surface being looked at — it belongs on the
      // Devices surface with the rest of what this Device says about itself,
      // not pinned above six pages that have nothing to do with it. What is
      // left is a strip of chrome doing no work, so it goes.
      body: SafeArea(
        // The bottom navigation bar and every composer already account for
        // the bottom inset. The top inset belongs here because the shell has
        // no AppBar to reserve it, including above a conversation's own
        // compact back button on a narrow screen.
        bottom: false,
        child: wide
            ? FocusTraversalGroup(
                // Geometry used to put the rail first because its entries sat
                // above everything in the page. A search field can now start
                // at the top of the content column, so state the order rather
                // than letting a pixel decide which control Tab reaches first.
                policy: OrderedTraversalPolicy(),
                child: Row(
                  children: [
                    FocusTraversalOrder(
                      order: const NumericFocusOrder(1),
                      child: rail,
                    ),
                    VerticalDivider(
                      width: 1,
                      color: WeChatColors.of(context).divider,
                    ),
                    Expanded(
                      child: FocusTraversalOrder(
                        order: const NumericFocusOrder(2),
                        child: content,
                      ),
                    ),
                  ],
                ),
              )
            : content,
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: _select,
              destinations: [
                for (final surface in surfaces)
                  NavigationDestination(
                    icon: _badged(surface.icon, surface.badge),
                    selectedIcon: _badged(surface.selectedIcon, surface.badge),
                    label: surface.label,
                  ),
              ],
            ),
    );
  }
}

/// The percentage the rail can show for [progress], or null.
///
/// Only a download whose total size is known earns a number; every other
/// stage — and a download that has not learned its length yet — is the same
/// "updating" state without one.
int? _railPercent(UpdateInstallProgress? progress) {
  if (progress?.stage != UpdateInstallStage.downloading) return null;
  final fraction = progress?.fraction;
  return fraction == null ? null : (fraction * 100).round();
}

/// The rail's update entry: one state on the rail, the version on the hover.
///
/// The rail has room for one word — plus one percentage while a download's byte
/// counts are known — so the version number, which is the whole reason the
/// entry exists rather than a coloured dot, rides on the hover.
/// That the version is the payload and not the label is why the tooltip is
/// [AppLocalizations.aboutUpdateAvailable] rather than a sentence invented
/// here: the About card already says exactly this fact, in exactly this shape,
/// and two spellings of one number is one place for them to drift apart.
///
/// Drawn as a [TextButton] rather than as a [NavRailDestination]:
/// destinations switch the surface below, and this one hands a job to it — see
/// [_HomeShellState._installUpdate], which is what the press does. It wears the
/// same icon the About card's 「检查更新」 button does, so the two read as the
/// same feature, and that icon is already in the shipped bundle's icon subset.
class _UpdateEntry extends StatelessWidget {
  const _UpdateEntry({
    required this.version,
    required this.onInstall,
    required this.enabled,
    required this.updating,
    this.percent,
  });

  /// The newer version, named on the hover.
  final String version;

  /// What pressing it does: start the install.
  ///
  /// Handed in rather than built here, because the shell is what has to bring
  /// the About surface forward — and a widget drawn deep inside a rail has no
  /// way to name the shell's own selection. The entry's job ends at saying
  /// "the user wants it"; where the work happens is the shell's decision.
  final VoidCallback onInstall;

  /// Whether a press can start anything. False while an update is in flight,
  /// so a second press cannot queue a second download.
  final bool enabled;

  /// Whether the session the press started is still working.
  ///
  /// Drawn as 「更新中」 rather than 「更新」: the press was accepted, and the
  /// entry saying so is the difference between "it worked" and "it looked
  /// dead". The About card keeps the byte counts and the stage sentences —
  /// the rail carries the one state it has room for.
  final bool updating;

  /// The download's percentage, when its byte counts are known.
  ///
  /// Null for every other stage and for a download whose length is not known
  /// yet: those are the same "updating" state without a number.
  final int? percent;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = WeChatColors.of(context);
    return Padding(
      // Room to breathe under the last destination: without it the entry sits
      // flush against the bottom edge of the window and reads as a tab that has
      // fallen off the end of the list. Nothing to the left or right, because
      // the rail has already given its whole inside the same margin.
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Tooltip(
        message: l10n.aboutUpdateAvailable(version),
        child: TextButton(
          // Installs rather than opens a browser: the whole point of the entry
          // is that a user who has been told a newer build exists should not
          // then have to go and fetch it by hand. What it does instead is
          // hand the job to the About card, which has the room to show a
          // download's progress and say how an attempt ended — so the shell
          // switches to it and counts the press.
          onPressed: enabled ? onInstall : null,
          // The colour is named rather than inherited because the rest of the
          // style is: the theme's text-button slot holds this green already, but
          // its shape is a sentence on a padded button, and this entry is a
          // glyph over two characters.
          style: TextButton.styleFrom(
            foregroundColor: colors.brandStrong,
            // `foregroundColor` alone would stay the action green while the
            // entry is locked mid-download — a press that cannot happen must
            // not keep the colour of one that can.
            disabledForegroundColor: colors.disabledText,
            // As tall as a comfortable target: the width comes from the rail,
            // as it does for every other entry.
            minimumSize: const Size(0, 52),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(WeChat.controlRadius),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // No colour or size of its own on purpose: a `ButtonStyleButton`
              // hands its child an `IconTheme` carrying the foreground colour
              // and the resolved icon size, so the icon is the button's own
              // green in either theme without saying so twice.
              const Icon(Icons.system_update_alt),
              const SizedBox(height: 2),
              Text(
                updating ? l10n.railUpdateRunning : l10n.railUpdate,
                style: const TextStyle(fontSize: WeChat.fontSizeMeta),
              ),
              if (updating && percent != null)
                Text(
                  l10n.railUpdatePercent(percent!),
                  style: const TextStyle(fontSize: WeChat.fontSizeMeta),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One of the six surfaces, as both layouts need it.
///
/// Two glyphs and a count rather than either layout's own destination type, so
/// that the order, the words and the counts are written once: the rail takes the
/// outlined glyph, which is the one the design draws, and the bar takes both,
/// because filling the current tab's glyph is how Material says where a reader
/// is. Nothing here is a widget — a caller turns these into whichever
/// destination type it hands its own component.
class _Surface {
  const _Surface({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    this.badge = 0,
  });

  /// The glyph when this surface is not the one on screen.
  final IconData icon;

  /// The glyph when it is. Unused by the rail, which draws [icon] either way.
  final IconData selectedIcon;

  /// The surface's name, on the rail and in the bar.
  final String label;

  /// How many Transfers are waiting for an answer, or zero for none.
  final int badge;
}

/// [icon] with a count riding on it, for the surfaces that can raise one.
///
/// A function rather than a widget class because both of a surface's glyphs take
/// the same count, and neither layout owns the badge: it belongs to the event
/// the count is about, and each surface says how many of them it can show.
Widget _badged(IconData icon, int count) =>
    Badge.count(count: count, isLabelVisible: count > 0, child: Icon(icon));
