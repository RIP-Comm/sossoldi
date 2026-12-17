import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:patrol/patrol.dart';
import 'package:sossoldi/pages/dashboard/widgets/accounts_sum.dart';

import '../support/screen.dart';

/// The home screen.
class DashboardRobot {
  DashboardRobot(this.$);

  final PatrolIntegrationTester $;

  Future<void> expectShown() =>
      expectVisible($, 'Your accounts', timeout: const Duration(seconds: 30));

  /// The texts of each account card under "Your accounts", one list per card.
  List<List<String>> accountCards() => $.tester
      .widgetList<AccountsSum>(find.byType(AccountsSum))
      .map(
        (card) => textsOf(
          $.tester,
          find.descendant(
            of: find.byWidget(card),
            matching: find.byType(RichText),
          ),
        ),
      )
      .toList();

  static const newAccountButton = 'New account';

  /// No account card under "Your accounts". Waits for the "New account"
  /// button first: the list builds it only once the accounts are loaded, so
  /// an empty list read before that proves nothing.
  Future<void> expectNoAccount() async {
    await expectVisible($, newAccountButton);

    final cards = accountCards();
    expect(
      cards,
      isEmpty,
      reason: 'Expected no account card, but the cards show: $cards',
    );
  }

  Future<void> openNewAccount() => $(newAccountButton).tap();

  /// Exactly one account card, showing [name] and [amount] together. The
  /// amount is matched as the card's whole text, so `1300.45€` doesn't match
  /// `11300.45€`. Waits for [name] first: the title shows while the accounts
  /// still load, and the list is empty until then.
  Future<void> expectOnlyAccount({
    required String name,
    required String amount,
  }) async {
    await expectVisible($, name);

    final cards = accountCards();
    expect(
      cards,
      [
        [name, amount],
      ],
      reason:
          'Expected one account card "$name" / "$amount", but the cards show: '
          '$cards',
    );
  }
}
