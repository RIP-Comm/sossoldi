import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:patrol/patrol.dart';

import '../support/screen.dart';

/// The "New account" screen, opened from the dashboard.
class AccountFormRobot {
  AccountFormRobot(this.$);

  final PatrolIntegrationTester $;

  static const createButton = 'CREATE ACCOUNT';

  /// "New account" is also the dashboard button's label: the title is looked
  /// for in the app bar only, and the create button is this screen's own.
  Future<void> expectNewAccountShown() async {
    await expectVisible($, createButton);

    final title = $(AppBar).$('New account');

    try {
      await title.waitUntilVisible();
    } on WaitUntilVisibleTimeoutException {
      fail(
        'Expected the app bar title "New account", but the screen shows: '
        '${visibleTexts($)}',
      );
    }
  }

  /// The fields have no keys: the name is the screen's first `TextField`,
  /// the initial balance the second. Each field is scrolled into view first:
  /// on a small screen the keyboard opened for the name hides the balance.
  Future<void> enterAccount({
    required String name,
    required String balance,
  }) async {
    await (await $(TextField).at(0).scrollTo()).enterText(name);
    await (await $(TextField).at(1).scrollTo()).enterText(balance);
  }

  Future<void> create() => $(createButton).tap();

  /// The screen is closed, not just covered.
  Future<void> expectGone() => expectAbsent($, createButton);
}
