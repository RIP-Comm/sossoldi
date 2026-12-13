import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/app_localizations.dart';
import '../../../providers/settings_provider.dart';
import '../../../ui/device.dart';

Future<void> showLiquidityChartOptions(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    useSafeArea: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.only(
        topLeft: Radius.circular(Sizes.borderRadius),
        topRight: Radius.circular(Sizes.borderRadius),
      ),
    ),
    builder: (_) => const LiquidityChartOptions(),
  );
}

class LiquidityChartOptions extends ConsumerWidget {
  const LiquidityChartOptions({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = ref.watch(liquidityChartStyleSettingProvider);
    final l10n = AppLocalizations.of(context)!;
    final description = switch (style) {
      LiquidityChartStyle.interpolated => l10n.chartLineInterpolatedDescription,
      LiquidityChartStyle.dayByDay => l10n.chartLineDayByDayDescription,
    };

    return Padding(
      padding: const EdgeInsets.all(Sizes.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Sizes.lg,
        children: [
          Text(
            l10n.chartOptions,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          ChartOption(
            title: l10n.chartLine,
            description: description,
            child: SegmentedButton<LiquidityChartStyle>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: LiquidityChartStyle.interpolated,
                  label: Text(l10n.chartLineInterpolated),
                ),
                ButtonSegment(
                  value: LiquidityChartStyle.dayByDay,
                  label: Text(l10n.chartLineDayByDay),
                ),
              ],
              selected: {style},
              onSelectionChanged: (selection) => ref
                  .read(liquidityChartStyleSettingProvider.notifier)
                  .setStyle(selection.first),
            ),
          ),
        ],
      ),
    );
  }
}

class ChartOption extends StatelessWidget {
  const ChartOption({
    required this.title,
    required this.description,
    required this.child,
    super.key,
  });

  final String title;
  final String description;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: Sizes.sm,
      children: [
        Text(
          title.toUpperCase(),
          style: Theme.of(context).textTheme.labelLarge!.copyWith(
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
        SizedBox(width: double.infinity, child: child),
        Text(description, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}
