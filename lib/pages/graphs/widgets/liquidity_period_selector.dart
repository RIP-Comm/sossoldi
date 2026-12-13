import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../constants/style.dart';
import '../../../l10n/app_localizations.dart';
import '../../../providers/statistics_provider.dart';
import '../../../ui/device.dart';
import '../../../ui/widgets/date_range_chips.dart';
import '../../../ui/widgets/period_navigator.dart';

const int customMinDays = 5;

class LiquidityPeriodSelector extends ConsumerWidget {
  const LiquidityPeriodSelector({super.key});

  void _selectPeriod(WidgetRef ref, LiquidityPeriod period) {
    if (period == LiquidityPeriod.custom &&
        (ref.read(liquidityCustomFromProvider) == null ||
            ref.read(liquidityCustomToProvider) == null)) {
      final current = liquidityRange(
        ref.read(selectedLiquidityPeriodProvider),
        ref.read(liquidityAnchorProvider),
        null,
        null,
      )!;
      final today = DateUtils.dateOnly(DateTime.now());
      final to = current.end.isAfter(today) ? today : current.end;
      var from = current.start;
      if (daysBetween(from, to) + 1 < customMinDays) {
        from = DateTime(to.year, to.month, to.day - (customMinDays - 1));
      }
      ref.read(liquidityCustomFromProvider.notifier).setDate(from);
      ref.read(liquidityCustomToProvider.notifier).setDate(to);
    }
    ref.read(selectedLiquidityPeriodProvider.notifier).setValue(period);
  }

  void _move(WidgetRef ref, LiquidityPeriod period, int step) {
    final anchor = ref.read(liquidityAnchorProvider);
    ref
        .read(liquidityAnchorProvider.notifier)
        .setDate(
          period == LiquidityPeriod.year
              ? DateTime(anchor.year + step, anchor.month, 1)
              : DateTime(anchor.year, anchor.month + step, 1),
        );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(selectedLiquidityPeriodProvider);
    final anchor = ref.watch(liquidityAnchorProvider);
    final from = ref.watch(liquidityCustomFromProvider);
    final to = ref.watch(liquidityCustomToProvider);

    return Column(
      spacing: Sizes.md,
      children: [
        _PeriodTypeButton(
          selected: period,
          onSelected: (value) => _selectPeriod(ref, value),
        ),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          child: period == LiquidityPeriod.custom
              ? SizedBox(
                  key: const ValueKey('custom'),
                  height: 48,
                  child: DateRangeChips(
                    from: from,
                    to: to,
                    minDays: customMinDays,
                    allowClear: false,
                    onFromChanged: (date) => ref
                        .read(liquidityCustomFromProvider.notifier)
                        .setDate(date),
                    onToChanged: (date) => ref
                        .read(liquidityCustomToProvider.notifier)
                        .setDate(date),
                  ),
                )
              : SizedBox(
                  key: const ValueKey('navigator'),
                  height: 48,
                  child: Center(
                    child: PeriodNavigator(
                      label: period == LiquidityPeriod.year
                          ? '${anchor.year}'
                          : DateFormat('MMMM y').format(anchor),
                      onPrevious: () => _move(ref, period, -1),
                      onNext: () => _move(ref, period, 1),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

class _PeriodTypeButton extends StatelessWidget {
  const _PeriodTypeButton({required this.selected, required this.onSelected});

  final LiquidityPeriod selected;
  final ValueChanged<LiquidityPeriod> onSelected;

  @override
  Widget build(BuildContext context) {
    final width = (MediaQuery.of(context).size.width - 2 * Sizes.lg) / 3;
    final l10n = AppLocalizations.of(context)!;
    String label(LiquidityPeriod period) => switch (period) {
      LiquidityPeriod.year => l10n.periodYear,
      LiquidityPeriod.month => l10n.periodMonth,
      LiquidityPeriod.custom => l10n.periodCustom,
    };

    return Container(
      height: 28,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(Sizes.borderRadiusSmall),
      ),
      child: Stack(
        children: [
          AnimatedAlign(
            alignment: Alignment(selected.index - 1.0, 0),
            curve: Curves.decelerate,
            duration: const Duration(milliseconds: 180),
            child: Container(
              width: width,
              height: 28,
              decoration: BoxDecoration(
                color: blue5,
                borderRadius: BorderRadius.circular(Sizes.borderRadiusSmall),
              ),
            ),
          ),
          for (final period in LiquidityPeriod.values)
            Align(
              alignment: Alignment(period.index - 1.0, 0),
              child: GestureDetector(
                onTap: () => onSelected(period),
                child: Container(
                  width: width,
                  color: Colors.transparent,
                  alignment: Alignment.center,
                  child: Text(
                    label(period),
                    style: Theme.of(context).textTheme.bodyLarge!.copyWith(
                      color: period == selected
                          ? white
                          : Theme.of(context).colorScheme.onPrimaryContainer,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
