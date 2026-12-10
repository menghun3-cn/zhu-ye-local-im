import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_transfer/ui/app.dart';
import 'package:local_transfer/ui/conversation_view.dart';
import 'package:local_transfer/ui/l10n/generated/app_localizations.dart';
import 'package:local_transfer/ui/wechat/theme.dart';

import '../support/ui_harness.dart';

/// The composer's polish tool: the `auto_awesome` glyph right of the folder
/// tool, live only while the box holds something to rewrite.
void main() {
  /// Pumps the composer with [onPolish] wired and [message] as its text.
  Future<void> pumpComposer(
    WidgetTester tester, {
    required TextEditingController message,
    VoidCallback? onPolish,
  }) {
    return tester.pumpWidget(
      MaterialApp(
        theme: WeChat.theme(WeChatColors.light),
        locale: appLocale,
        supportedLocales: appLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: ConversationComposer(
            message: message,
            onSend: () {},
            onPaste: () async => false,
            onAttach: () {},
            onAttachFolder: () {},
            onPolish: onPolish,
          ),
        ),
      ),
    );
  }

  Finder polishTool() => find.byTooltip(l10n.aiPolishTooltip);

  testWidgets('the polish tool sits beside the folder tool and asks', (
    tester,
  ) async {
    final message = TextEditingController(text: '帮我看看这个');
    addTearDown(message.dispose);
    var asked = 0;
    await pumpComposer(tester, message: message, onPolish: () => asked++);

    await tester.tap(polishTool());
    await tester.pump();

    expect(asked, 1);
  });

  testWidgets('an empty box has nothing to rewrite, so the tool is off', (
    tester,
  ) async {
    final message = TextEditingController();
    addTearDown(message.dispose);
    var asked = 0;
    await pumpComposer(tester, message: message, onPolish: () => asked++);

    await tester.tap(polishTool());
    await tester.pump();

    expect(asked, 0);
    // And it comes alive the moment the box has words — the tool listens to
    // the controller rather than to a rebuild someone has to remember.
    message.text = 'hi';
    await tester.pump();
    await tester.tap(polishTool());
    await tester.pump();

    expect(asked, 1);
  });

  testWidgets('a polish already in flight greys the tool out', (tester) async {
    final message = TextEditingController(text: 'draft');
    addTearDown(message.dispose);
    await pumpComposer(tester, message: message, onPolish: null);

    // onPolish null is the caller's "busy" answer: the glyph stays but its
    // button refuses the tap.
    final button = tester.widget<IconButton>(
      find.descendant(of: polishTool(), matching: find.byType(IconButton)),
    );
    expect(button.onPressed, isNull);
  });
}
