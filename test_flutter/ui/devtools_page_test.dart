import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_transfer/ui/app.dart';
import 'package:local_transfer/ui/l10n/generated/app_localizations.dart';
import 'package:local_transfer/ui/pages/devtools/devtools_page.dart';
import 'package:local_transfer/ui/wechat/theme.dart';

/// What the toolbox page promises its user: one way back at a time, and a
/// system back button that steps *into* the toolbox's own levels instead of
/// leaving the app.
///
/// The toolbox navigates in-page — a tool replaces the list without a route
/// being pushed — so nothing in the Navigator would stop the Android back
/// button from popping the whole page and taking every typed input with it.
/// `PopScope` is what turns that button into "one level up", and these tests
/// hold it to exactly that contract.
void main() {
  final l10n = lookupAppLocalizations(appLocale);

  /// Shows the toolbox the way the My page embeds it: inside a scaffold,
  /// with [onBack] wired the way `_closeSubPage` would be.
  Future<void> show(
    WidgetTester tester, {
    VoidCallback? onBack,
    ValueChanged<bool>? onOpenChanged,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: appLocale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: appLocales,
        theme: WeChat.theme(WeChatColors.light),
        home: Scaffold(
          body: DevtoolsPage(onBack: onBack, onOpenChanged: onOpenChanged),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The system back button, delivered the way the platform delivers it:
  /// a pop request the route's `PopScope` gets first refusal on.
  Future<void> systemBack(WidgetTester tester) async {
    final context = tester.element(find.byType(DevtoolsPage));
    await Navigator.of(context).maybePop();
    await tester.pumpAndSettle();
  }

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

  testWidgets('system back closes the tool before it closes the page', (
    tester,
  ) async {
    var backs = 0;
    await show(tester, onBack: () => backs++);

    await tester.tap(find.text(l10n.devtoolsToolBase64));
    await tester.pumpAndSettle();
    expect(find.text(l10n.devtoolsInput), findsWidgets);

    // First back: tool → list. The page itself must not close.
    await systemBack(tester);
    expect(find.text(l10n.devtoolsToolBase64), findsOneWidget);
    expect(backs, 0);

    // Second back: list → caller's close. Nothing left to protect.
    await systemBack(tester);
    expect(backs, 1);
  });

  testWidgets('without an onBack the list lets the route pop normally', (
    tester,
  ) async {
    await show(tester);
    // canPop stays true: a page embedded without a close callback (a route
    // of its own, say) must not swallow the system back button.
    final scope = tester.widget<PopScope<dynamic>>(
      find.byWidgetPredicate((w) => w is PopScope),
    );
    expect(scope.canPop, isTrue);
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
    await tester.enterText(find.byType(TextField).first, '!!! not base64 !!!');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(find.text(l10n.devtoolsErrorNotBase64), findsOneWidget);
    expect(find.textContaining('Illegal base64'), findsNothing);
  });
}
