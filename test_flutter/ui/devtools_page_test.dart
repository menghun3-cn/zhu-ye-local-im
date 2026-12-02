import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart' hide TestWindow;
import 'package:local_transfer/core/core.dart';
import 'package:local_transfer/ui/app.dart';
import 'package:local_transfer/ui/home_shell.dart';
import 'package:local_transfer/ui/l10n/generated/app_localizations.dart';
import 'package:local_transfer/ui/pages/devtools/devtools_page.dart';
import 'package:local_transfer/ui/pages/my_page.dart';
import 'package:local_transfer/ui/wechat/theme.dart';

import '../support/ui_harness.dart';

/// What the toolbox page promises its user: one way back at a time, and a
/// system back button that steps *into* the toolbox's own levels instead of
/// leaving the app.
///
/// The toolbox navigates in-page — a tool replaces the list without a route
/// being pushed — so nothing in the Navigator would stop the Android back
/// button from popping the whole page and taking every typed input with it.
/// The `PopScope` lives on the My page, the level that owns *all* of its
/// sub-pages; the toolbox reports its open tool upward through
/// [DevtoolsPage.onOpenToolIndexChanged] so that one scope can step through
/// every level. The last group runs the real shell, because the scope only
/// means anything where the `IndexedStack` that keeps hidden surfaces alive
/// actually exists.
void main() {
  final l10n = lookupAppLocalizations(appLocale);

  /// Shows the toolbox standalone, the way a route of its own would embed
  /// it: no parent controls the open index, so the page keeps it itself.
  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: appLocale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: appLocales,
        theme: WeChat.theme(WeChatColors.light),
        home: const Scaffold(body: DevtoolsPage()),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('standalone', () {
    testWidgets('opening a tool leaves exactly one back arrow on screen', (
      tester,
    ) async {
      await show(tester);
      expect(find.byIcon(Icons.arrow_back), findsNothing);

      await tester.tap(find.text(l10n.devtoolsToolTimestamp));
      await tester.pumpAndSettle();

      // Two arrows would offer two different "back" destinations — the tool
      // header's to the list, and the My page's past the whole toolbox.
      expect(find.byIcon(Icons.arrow_back), findsOneWidget);
      expect(find.text(l10n.devtoolsTimestampHint), findsOneWidget);
    });

    testWidgets('a controlling parent owns the open tool index', (
      tester,
    ) async {
      final opened = <int?>[];
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: appLocale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: appLocales,
          theme: WeChat.theme(WeChatColors.light),
          // The parent holds the index at null: a tap must report upward and
          // change nothing on its own — that is what "controlled" means, and
          // it is what lets the My page's PopScope close a tool it cannot
          // see inside this widget.
          home: Scaffold(
            body: DevtoolsPage(
              openToolIndex: null,
              onOpenToolIndexChanged: opened.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.devtoolsToolBase64));
      await tester.pumpAndSettle();

      expect(opened, isNotEmpty);
      expect(opened.last, isNotNull);
      // Still the list: the parent never applied the reported index.
      expect(find.text(l10n.devtoolsToolBase64), findsOneWidget);
      expect(find.text(l10n.devtoolsInput), findsNothing);
    });

    testWidgets('timestamp tool says when input is not a timestamp', (
      tester,
    ) async {
      await show(tester);
      await tester.tap(find.text(l10n.devtoolsToolTimestamp));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField).first,
        'not a timestamp at all',
      );
      // DevToolInput debounces 250 ms before recomputing.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(find.text(l10n.devtoolsErrorTimestamp), findsOneWidget);
    });

    testWidgets('base64 tool reports a localized error, not a Dart exception', (
      tester,
    ) async {
      await show(tester);
      await tester.tap(find.text(l10n.devtoolsToolBase64));
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.devtoolsDecode));
      await tester.enterText(
        find.byType(TextField).first,
        '!!! not base64 !!!',
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(find.text(l10n.devtoolsErrorNotBase64), findsOneWidget);
      expect(find.textContaining('Illegal base64'), findsNothing);
    });
  });

  group('inside the shell', () {
    /// The route's pop disposition as the Navigator sees it: `doNotPop` while
    /// a `PopScope` holds the back button, `bubble` once nothing does — which
    /// is what lets the platform exit the app.
    RoutePopDisposition popDisposition(
      WidgetTester tester, {
      required TestWindow window,
    }) {
      final context = tester.element(window.within(find.byType(HomeShell)));
      return ModalRoute.of(context)!.popDisposition;
    }

    /// The system back button, delivered the way the platform delivers it:
    /// a pop request the route's `PopScope` gets first refusal on.
    Future<void> systemBack(
      WidgetTester tester, {
      required TestWindow window,
    }) async {
      final context = tester.element(window.within(find.byType(HomeShell)));
      await Navigator.of(context).maybePop();
      await settleRoute(tester);
    }

    /// Opens the toolbox on the My page and opens its Timestamp tool.
    Future<UiDevice> openToolboxTool(WidgetTester tester) async {
      final device = await startUiDevice(tester, MemoryBeaconHub().a, 'Alice');
      await pumpWindow(tester, device);
      await openTab(tester, l10n.tabMy, window: windowA);
      await openMyCard(tester, l10n.myCardDevTools, window: windowA);
      await tester.tap(windowA.within(find.text(l10n.devtoolsToolTimestamp)));
      await settleRoute(tester);
      return device;
    }

    testWidgets('back steps tool → tool list → cards, one level at a time', (
      tester,
    ) async {
      final device = await openToolboxTool(tester);

      // Tool open: the route is held, and exactly one back arrow is up.
      expect(
        popDisposition(tester, window: windowA),
        RoutePopDisposition.doNotPop,
      );
      expect(windowA.within(find.byIcon(Icons.arrow_back)), findsOneWidget);

      // First back: tool → list. The sub-page is still open, so the route
      // stays held — one more level to protect.
      await systemBack(tester, window: windowA);
      expect(
        onPage(windowA, MyPage, find.text(l10n.devtoolsTitle)),
        findsOneWidget,
        reason: 'the toolbox header is back once the tool closed',
      );
      expect(
        popDisposition(tester, window: windowA),
        RoutePopDisposition.doNotPop,
      );

      // Second back: list → card list. Nothing left to protect, so the route
      // bubbles — on a real device that is the press that exits the app.
      await systemBack(tester, window: windowA);
      expect(
        onPage(windowA, MyPage, find.text(l10n.myCardDevTools)),
        findsOneWidget,
        reason: 'the card list is back once the toolbox sub-page closed',
      );
      expect(
        popDisposition(tester, window: windowA),
        RoutePopDisposition.bubble,
      );

      await shutdown(tester, [device]);
    });

    testWidgets('a hidden My page does not hold the back button', (
      tester,
    ) async {
      final device = await openToolboxTool(tester);

      // Switch to another surface. The IndexedStack keeps the My page — and
      // its open tool — alive but offstage; the back button belongs to the
      // surface the user is looking at.
      await openTab(tester, l10n.tabConversation, window: windowA);
      expect(
        popDisposition(tester, window: windowA),
        RoutePopDisposition.bubble,
        reason: 'an offstage PopScope must not pin the route',
      );

      // And back on My the levels are still where they were left.
      await openTab(tester, l10n.tabMy, window: windowA);
      expect(
        popDisposition(tester, window: windowA),
        RoutePopDisposition.doNotPop,
      );
      expect(
        onPage(windowA, MyPage, find.text(l10n.devtoolsTimestampHint)),
        findsOneWidget,
        reason: 'the open tool survived the tab switch',
      );

      await shutdown(tester, [device]);
    });
  });
}
