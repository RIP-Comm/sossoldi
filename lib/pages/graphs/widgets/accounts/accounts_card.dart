import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../ui/device.dart';
import '../../../../ui/extensions.dart';
import '../linear_progress_bar.dart';
import '../../../../ui/widgets/default_container.dart';
import '../../../../providers/accounts_provider.dart';
import '../../../../providers/currency_provider.dart';
import '../../../../model/bank_account.dart';
import '../card_label.dart';

class AccountsCard extends ConsumerWidget {
  const AccountsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountList = ref.watch(activeAccountsProvider);
    final currencyState = ref.watch(currencyStateProvider);

    return Column(
      children: [
        const CardLabel(label: "Accounts"),
        const SizedBox(height: Sizes.sm),
        DefaultContainer(
          child: accountList.when(
            data: (accounts) => ListView.separated(
              itemCount: accounts.length,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              scrollDirection: Axis.vertical,
              separatorBuilder: (context, i) =>
                  const SizedBox(height: Sizes.xs),
              itemBuilder: (context, i) {
                final total = accounts
                    .map((account) => account.total)
                    .nonNulls
                    .fold<num>(
                      0,
                      (highest, amount) => amount > highest ? amount : highest,
                    );
                final BankAccount account = accounts[i];
                final amount = account.total;
                return SizedBox(
                  height: Sizes.xl * 2,
                  child: Column(
                    spacing: 4,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          RichText(
                            text: TextSpan(
                              children: [
                                TextSpan(
                                  text: account.name,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          Text(
                            amount == null
                                ? 'Balance unavailable'
                                : "${amount.toCurrency()}${currencyState.symbol}",
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                      if (amount != null && total > 0)
                        LinearProgressBar(
                          type: BarType.account,
                          amount: amount.toDouble(),
                          total: total,
                          colorIndex: account.color,
                        ),
                    ],
                  ),
                );
              },
            ),
            loading: () => const SizedBox.shrink(),
            error: (e, s) => Text('Error: $e'),
          ),
        ),
      ],
    );
  }
}
