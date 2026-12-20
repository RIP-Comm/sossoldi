import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../constants/style.dart';
import '../../../l10n/app_localizations.dart';
import '../../../providers/currency_provider.dart';
import '../../../providers/statistics_provider.dart';
import '../../../providers/transactions_provider.dart';
import '../../../ui/device.dart';
import '../../../ui/extensions.dart';
import '../../../ui/formatters/formatted_date_range.dart';

enum MonthSelectorType { simple, advanced } //advanced = with amount

enum _PeriodChoice { month, year, custom }

class MonthSelector extends ConsumerWidget {
  const MonthSelector({required this.type, super.key});

  final MonthSelectorType type;
  final double height = 60;

  void _select(WidgetRef ref, DateTime start, DateTime end) {
    ref.read(filterDateStartProvider.notifier).setDate(start);
    ref.read(filterDateEndProvider.notifier).setDate(end);
    ref.read(transactionsProvider.notifier).filterTransactions();
    ref.read(highlightedMonthProvider.notifier).setValue(start.month - 1);
  }

  /// Moves the selection by [step] months, or by [step] years when a whole
  /// year is selected.
  void _move(WidgetRef ref, DateTime startDate, DateTime endDate, int step) {
    if (isWholeYear(startDate, endDate)) {
      final year = startDate.year + step;
      _select(ref, DateTime(year, 1, 1), DateTime(year, 12, 31));
    } else {
      final start = DateTime(startDate.year, startDate.month + step, 1);
      _select(ref, start, DateTime(start.year, start.month + 1, 0));
    }
  }

  /// Lets the user pick a whole month, a whole year or a custom range.
  Future<void> _choosePeriod(
    BuildContext context,
    WidgetRef ref,
    DateTime startDate,
    DateTime endDate,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    // The month offered is today's when it falls in the selection, so that
    // from a whole year you get back to the current month.
    final today = DateUtils.dateOnly(DateTime.now());
    final month = today.isBefore(startDate) || today.isAfter(endDate)
        ? DateTime(startDate.year, startDate.month, 1)
        : DateTime(today.year, today.month, 1);
    final monthEnd = DateTime(month.year, month.month + 1, 0);
    final yearStart = DateTime(startDate.year, 1, 1);
    final yearEnd = DateTime(startDate.year, 12, 31);

    final choice = await showModalBottomSheet<_PeriodChoice>(
      context: context,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(Sizes.borderRadius),
        ),
      ),
      builder: (context) {
        Widget option(_PeriodChoice value, String label, bool selected) =>
            ListTile(
              title: Text(label),
              trailing: selected
                  ? Icon(
                      Icons.check,
                      color: Theme.of(context).colorScheme.secondary,
                    )
                  : null,
              onTap: () => Navigator.pop(context, value),
            );
        final wholeMonth = isWholeMonth(startDate, endDate);
        final wholeYear = isWholeYear(startDate, endDate);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Sizes.sm),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                option(
                  _PeriodChoice.month,
                  getFormattedDateRange(month, monthEnd),
                  wholeMonth && DateUtils.isSameDay(startDate, month),
                ),
                option(
                  _PeriodChoice.year,
                  l10n.wholeYear(startDate.year),
                  wholeYear,
                ),
                option(
                  _PeriodChoice.custom,
                  l10n.customRange,
                  !wholeMonth && !wholeYear,
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!context.mounted) return;

    switch (choice) {
      case _PeriodChoice.month:
        _select(ref, month, monthEnd);
      case _PeriodChoice.year:
        _select(ref, yearStart, yearEnd);
      case _PeriodChoice.custom:
        final range = await showDateRangePicker(
          context: context,
          firstDate: DateTime(1970, 1, 1),
          lastDate: DateTime(2100, 12, 31),
          currentDate: DateTime.now(),
          initialDateRange: DateTimeRange(start: startDate, end: endDate),
          builder: (context, child) => Theme(
            data: Theme.of(context).copyWith(
              appBarTheme: Theme.of(
                context,
              ).appBarTheme.copyWith(backgroundColor: blue1),
            ),
            child: child!,
          ),
        );
        if (range != null) _select(ref, range.start, range.end);
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final totalAmount = ref.watch(totalAmountProvider);
    final startDate = ref.watch(filterDateStartProvider);
    final endDate = ref.watch(filterDateEndProvider);
    final currencyState = ref.watch(currencyStateProvider);

    double currentHeight = type == MonthSelectorType.advanced ? 60 : 30;

    return GestureDetector(
      onTap: () => _choosePeriod(context, ref, startDate, endDate),
      child: Container(
        clipBehavior: Clip.antiAlias, // force rounded corners on children
        height: currentHeight,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.tertiary,
          borderRadius: BorderRadius.circular(Sizes.borderRadius),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            GestureDetector(
              onTap: () => _move(ref, startDate, endDate, -1),
              child: Container(
                height: currentHeight,
                width: height,
                color: Theme.of(context).colorScheme.primary,
                child: Icon(
                  Icons.chevron_left,
                  color: Theme.of(context).colorScheme.primaryContainer,
                ),
              ),
            ),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  getFormattedDateRange(startDate, endDate),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                if (type == MonthSelectorType.advanced)
                  RichText(
                    text: TextSpan(
                      children: [
                        TextSpan(
                          text: totalAmount.toCurrency(),
                          style: Theme.of(context).textTheme.bodyLarge!
                              .copyWith(color: totalAmount.toColor()),
                        ),
                        TextSpan(
                          text: currencyState.symbol,
                          style: Theme.of(context).textTheme.labelLarge!
                              .copyWith(color: totalAmount.toColor()),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            GestureDetector(
              onTap: () => _move(ref, startDate, endDate, 1),
              child: Container(
                height: currentHeight,
                width: height,
                color: Theme.of(context).colorScheme.primary,
                child: Icon(
                  Icons.chevron_right,
                  color: Theme.of(context).colorScheme.primaryContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
