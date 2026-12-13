// Satistics page.
import 'dart:math';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/extensions.dart';
import '../../ui/widgets/line_chart.dart';
import '../../model/transaction.dart';
import '../../providers/currency_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/statistics_provider.dart';
import '../../ui/device.dart';
import 'widgets/categories/categories_card.dart';
import 'widgets/accounts/accounts_card.dart';
import 'widgets/liquidity_chart_options.dart';
import 'widgets/liquidity_period_selector.dart';

/// Change of the balance between the last two points, in percent of the
/// previous balance (in absolute value, so a negative balance that improves is
/// a gain). Null when there aren't two points or the previous balance is 0.
double? monthOverMonthChange(List<FlSpot> balances) {
  if (balances.length < 2) return null;
  final previous = balances[balances.length - 2].y;
  if (previous == 0) return null;
  return (balances.last.y - previous) / previous.abs() * 100;
}

double? periodChange(double start, double end) {
  if (start == 0) return null;
  return (end - start) / start.abs() * 100;
}

int liquidityLabelStep(LiquiditySeries series) =>
    max(1, ((series.length - 1) / 5).ceil());

String liquidityAxisLabel(
  AppLocalizations l10n,
  LiquiditySeries series,
  LiquidityPeriod period,
  int x,
) {
  final date = series.dateAt(x);
  switch (period) {
    case LiquidityPeriod.year:
      return date.day == 1 ? DateFormat.MMM().format(date) : '';
    case LiquidityPeriod.month:
      return x % 7 == 0 ? l10n.weekShort(x ~/ 7 + 1) : '';
    case LiquidityPeriod.custom:
      if (x % liquidityLabelStep(series) != 0) return '';
      return series.length <= 366
          ? DateFormat('d MMM').format(date)
          : DateFormat('MMM yy').format(date);
  }
}

String liquidityTooltipLabel(LiquiditySeries series, int x) =>
    series.length <= 366
    ? DateFormat('d MMM').format(series.dateAt(x))
    : DateFormat('d MMM y').format(series.dateAt(x));

class GraphsPage extends ConsumerStatefulWidget {
  const GraphsPage({super.key});

  @override
  ConsumerState<GraphsPage> createState() => _GraphsPageState();
}

class _GraphsPageState extends ConsumerState<GraphsPage> {
  @override
  Widget build(BuildContext context) {
    final liquidity = ref.watch(liquiditySeriesProvider);
    final period = ref.watch(selectedLiquidityPeriodProvider);
    final currencyState = ref.watch(currencyStateProvider);
    final chartStyle = ref.watch(liquidityChartStyleSettingProvider);
    final series = liquidity.value;
    final percentGainLoss = series == null
        ? null
        : periodChange(series.startBalance, series.endBalance);
    final transferColor = TransactionType.transfer.toColor(
      brightness: Theme.of(context).brightness,
    );
    var l10n = AppLocalizations.of(context)!;

    return ListView(
      children: [
        const SizedBox(height: Sizes.lg),
        if (liquidity.hasValue || !liquidity.isLoading) ...[
          Container(
            padding: const EdgeInsets.all(Sizes.lg),
            color: Theme.of(context).colorScheme.tertiary,
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Row(
                      children: [
                        Text(
                          l10n.availableLiquidity,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(
                                color: Theme.of(context).colorScheme.primary,
                              ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.tune),
                          tooltip: l10n.chartOptions,
                          visualDensity: VisualDensity.compact,
                          color: Theme.of(context).colorScheme.primary,
                          onPressed: () => showLiquidityChartOptions(context),
                        ),
                      ],
                    ),
                    RichText(
                      text: TextSpan(
                        children: [
                          TextSpan(
                            text: series?.endBalance.toGroupedCurrency() ?? '0',
                            style: Theme.of(context).textTheme.headlineLarge
                                ?.copyWith(color: transferColor),
                          ),
                          TextSpan(
                            text: currencyState.symbol,
                            style: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(color: transferColor),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (percentGainLoss != null)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Container(
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          borderRadius: BorderRadius.circular(
                            Sizes.borderRadiusSmall,
                          ),
                        ),
                        padding: const EdgeInsets.all(Sizes.xxs),
                        child: Text(
                          "${percentGainLoss.toCurrency()}%",
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: percentGainLoss.toColor(),
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                      Text(
                        ' ${l10n.vsStartOfPeriod}',
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w300,
                        ),
                      ),
                    ],
                  ),
                const SizedBox(height: Sizes.md),
                const LiquidityPeriodSelector(),
              ],
            ),
          ),
          liquidity.when(
            skipLoadingOnReload: true,
            data: (series) => series == null
                ? const SizedBox.shrink()
                : LineChartWidget(
                    lineData: series.spots,
                    enableGapFilling: false,
                    period: Period.month,
                    // Interpolato mostra l'andamento; giorno per giorno mostra
                    // il saldo reale, piatto finché una transazione lo cambia.
                    stepLine: chartStyle == LiquidityChartStyle.dayByDay,
                    maxX: (series.length - 1).toDouble(),
                    labelInterval: period == LiquidityPeriod.custom
                        ? liquidityLabelStep(series).toDouble()
                        : 1,
                    bottomLabel: (x) =>
                        liquidityAxisLabel(l10n, series, period, x),
                    tooltipLabel: (x) => liquidityTooltipLabel(series, x),
                  ),
            loading: () => const SizedBox(),
            error: (error, stack) => Text(l10n.errorOccurred(error)),
          ),
        ],
        const SizedBox(height: Sizes.xl),
        const AccountsCard(),
        const SizedBox(height: Sizes.xl),
        const CategoriesCard(),
        const SizedBox(height: Sizes.xl),
      ],
    );
  }
}
