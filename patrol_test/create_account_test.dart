import 'package:patrol/patrol.dart';

import 'robots/account_form_robot.dart';
import 'robots/app_robot.dart';
import 'robots/dashboard_robot.dart';
import 'robots/onboarding_robot.dart';
import 'support/accounts_db.dart';

const accountName = 'account name';
const typedBalance = '1000';
const shownBalance = '1000.00€';

void main() {
  patrolTest('Accounts: create an account from the dashboard', ($) async {
    final app = AppRobot($);
    final onboarding = OnboardingRobot($);
    final dashboard = DashboardRobot($);
    final accountForm = AccountFormRobot($);

    // 1. First start, notifications refused: the welcome screen, no account
    await app.start();
    await onboarding.expectWelcome();
    await expectNoAccountInDb();

    // 2. Start the setup and skip budgets: the main account step
    await onboarding.startSetup();
    await onboarding.expectBudgetStep();
    await onboarding.continueWithoutBudget();
    await onboarding.expectAccountStep();

    // 3. Start from 0: the dashboard, still no account
    await onboarding.startFromZero();
    await dashboard.expectShown();
    await onboarding.expectGone();
    await dashboard.expectNoAccount();
    await expectNoAccountInDb();

    // 4. New account: the account form
    await dashboard.openNewAccount();
    await accountForm.expectNewAccountShown();

    // 5. Create it: back on the dashboard, shown and saved
    await accountForm.enterAccount(name: accountName, balance: typedBalance);
    await accountForm.create();
    await dashboard.expectShown();
    await accountForm.expectGone();
    await dashboard.expectOnlyAccount(name: accountName, amount: shownBalance);
    await expectOnlyAccountInDb(
      name: accountName,
      startingValue: 1000,
      mainAccount: false,
    );
  });
}
