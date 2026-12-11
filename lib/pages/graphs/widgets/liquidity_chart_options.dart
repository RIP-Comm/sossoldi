import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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

  static const _styleDescriptions = {
    LiquidityChartStyle.interpolated:
        'The balances are joined by a smooth line: good to see the trend '
        'over the period.',
    LiquidityChartStyle.dayByDay:
        'The balance stays flat until a transaction changes it: shows the '
        'real balance of each day.',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = ref.watch(liquidityChartStyleSettingProvider);

    return Padding(
      padding: const EdgeInsets.all(Sizes.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Sizes.lg,
        children: [
          Text("Chart options", style: Theme.of(context).textTheme.titleLarge),
          ChartOption(
            title: "Line",
            description: _styleDescriptions[style]!,
            child: SegmentedButton<LiquidityChartStyle>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: LiquidityChartStyle.interpolated,
                  label: Text("Interpolated"),
                ),
                ButtonSegment(
                  value: LiquidityChartStyle.dayByDay,
                  label: Text("Day by day"),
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
