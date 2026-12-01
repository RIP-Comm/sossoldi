import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sossoldi/model/bank_account.dart';
import 'package:sossoldi/model/currency.dart';
import 'package:sossoldi/pages/dashboard/widgets/account_section.dart';
import 'package:sossoldi/pages/dashboard/widgets/accounts_sum.dart';
import 'package:sossoldi/providers/accounts_provider.dart';
import 'package:sossoldi/providers/currency_provider.dart';
import 'package:sossoldi/providers/settings_provider.dart';
import 'package:sossoldi/ui/theme/app_theme.dart';

class _TestCurrencyState extends CurrencyState {
  @override
  Currency build() => const Currency(
    id: 1,
    symbol: '€',
    code: 'EUR',
    name: 'Euro',
    mainCurrency: true,
  );
}

void main() {
  for (final scale in [1.0, 2.0]) {
    testWidgets('Dashboard account fits the available balance at ${scale}x', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'visibility_amount': true});
      final preferences = await SharedPreferences.getInstance();
      const account = BankAccount(
        name: 'Account',
        symbol: 'account_balance',
        color: 0,
        startingValue: 0,
        availableBalance: 246.98,
        active: true,
        countNetWorth: true,
        mainAccount: false,
        order: 0,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPrefProvider.overrideWithValue(preferences),
            currencyStateProvider.overrideWith(_TestCurrencyState.new),
            activeAccountsProvider.overrideWith((ref) async => [account]),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: const Scaffold(body: AccountSection()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('246.98€', findRichText: true), findsOneWidget);
      final label = tester.getRect(find.text('Available balance'));
      final card = tester.getRect(find.byType(AccountsSum));
      expect(label.bottom, lessThanOrEqualTo(card.bottom));
    });
  }

  testWidgets(
    'Account summary renders its supplied total and selected currency',
    (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({'visibility_amount': true});
      final preferences = await SharedPreferences.getInstance();
      const account = BankAccount(
        id: 99,
        name: 'Synthetic account',
        symbol: 'account_balance',
        color: 0,
        startingValue: 305.89,
        total: 232.75,
        active: true,
        countNetWorth: true,
        mainAccount: false,
        order: 2,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: ProviderScope(
              overrides: [
                sharedPrefProvider.overrideWithValue(preferences),
                currencyStateProvider.overrideWith(_TestCurrencyState.new),
              ],
              child: const AccountsSum(account: account),
            ),
          ),
        ),
      );

      expect(find.text('Synthetic account'), findsOneWidget);
      expect(find.text('232.75€', findRichText: true), findsOneWidget);
      expect(find.text('305.89€', findRichText: true), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
