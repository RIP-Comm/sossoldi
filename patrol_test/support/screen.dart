import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:patrol/patrol.dart';

/// Returns the texts of all `RichText` widgets under [finder], leaving out
/// the ones an `Icon` draws (an `Icon` renders its glyph as a `RichText`).
List<String> textsOf(WidgetTester tester, Finder finder) {
  final iconTexts = find
      .descendant(of: find.byType(Icon), matching: find.byType(RichText))
      .evaluate()
      .map((element) => element.widget)
      .toSet();

  return tester
      .widgetList<RichText>(finder)
      .where((w) => !iconTexts.contains(w))
      .map((w) => w.text.toPlainText().replaceAll('\n', ' ').trim())
      .where((t) => t.isNotEmpty)
      .toList();
}

/// The texts on screen, for failure messages.
List<String> visibleTexts(PatrolIntegrationTester $) =>
    textsOf($.tester, find.byType(RichText));

/// Waits for [text] to be visible, and says what the screen showed if not.
Future<void> expectVisible(
  PatrolIntegrationTester $,
  String text, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  try {
    await $(text).waitUntilVisible(timeout: timeout);
  } on WaitUntilVisibleTimeoutException {
    fail('Expected "$text" on screen, but it shows: ${visibleTexts($)}');
  }
}

/// Waits for [text] to be nowhere in the widget tree, offstage routes included:
/// a screen left under the current one counts as still there.
Future<void> expectAbsent(
  PatrolIntegrationTester $,
  String text, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final found = find.text(text, findRichText: true, skipOffstage: false);
  final end = DateTime.now().add(timeout);
  while (found.evaluate().isNotEmpty) {
    if (DateTime.now().isAfter(end)) {
      fail('Expected no "$text", but it is there. Screen: ${visibleTexts($)}');
    }

    await $.tester.pump(const Duration(milliseconds: 100));
  }
}
