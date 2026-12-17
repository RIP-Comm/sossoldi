import 'package:patrol/patrol.dart';

import '../support/screen.dart';

/// The first-start flow: welcome, budgets (step 1), main account (step 2).
class OnboardingRobot {
  OnboardingRobot(this.$);

  final PatrolIntegrationTester $;

  static const welcomeTitle = 'Set up the app';

  Future<void> expectWelcome() async {
    await expectVisible($, welcomeTitle, timeout: const Duration(seconds: 30));
    await expectVisible($, 'Start the setup');
  }

  Future<void> startSetup() => $('Start the setup').tap();

  Future<void> expectBudgetStep() async {
    await expectVisible($, 'STEP 1 OF 2');
    await expectVisible($, 'CONTINUE WITHOUT BUDGET');
  }

  Future<void> continueWithoutBudget() => $('CONTINUE WITHOUT BUDGET').tap();

  Future<void> expectAccountStep() async {
    await expectVisible($, 'STEP 2 OF 2');
    await expectVisible($, 'Set the liquidity in your main account');
    await expectVisible($, 'START FROM 0');
  }

  /// Ends onboarding without creating an account.
  Future<void> startFromZero() => $('START FROM 0').tap();

  /// No onboarding screen anywhere in the tree, offstage routes included.
  Future<void> expectGone() async {
    await expectAbsent($, welcomeTitle);
    await expectAbsent($, 'STEP 1 OF 2');
    await expectAbsent($, 'STEP 2 OF 2');
  }
}
