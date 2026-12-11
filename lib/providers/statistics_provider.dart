import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../services/database/repositories/transactions_repository.dart';
import 'accounts_provider.dart';

part 'statistics_provider.g.dart';

@Riverpod(keepAlive: true)
class HighlightedMonth extends _$HighlightedMonth {
  @override
  int build() => DateTime.now().month - 1;

  void setValue(int value) => state = value;
}

@Riverpod(keepAlive: true)
class CurrentYearMontlyTransactions extends _$CurrentYearMontlyTransactions {
  @override
  List<FlSpot> build() => const [];

  void setValue(List<FlSpot> value) => state = value;
}

@Riverpod(keepAlive: true)
class Statistics extends _$Statistics {
  @override
  Future<void> build() async {
    await updateStatistics();
  }

  Future<void> updateStatistics() async {
    final currentYearMontlyTransaction = await ref
        .read(transactionsRepositoryProvider)
        .currentYearMontlyTransactions();

    final accountsAsync = ref.read(accountsProvider);
    final accounts = accountsAsync.value ?? [];
    double currentBalance = accounts
        .where((account) => account.countNetWorth && account.deletedAt == null)
        .fold(0.0, (sum, account) => sum + (account.total ?? 0));

    List<FlSpot> spots = [];
    double runningBalance = currentBalance;

    final reversedTransactions = currentYearMontlyTransaction.reversed.toList();

    for (int i = 0; i < reversedTransactions.length; i++) {
      final monthData = reversedTransactions[i];
      final monthIndex = double.parse(monthData['month'].substring(5)) - 1;

      spots.add(
        FlSpot(monthIndex, double.parse(runningBalance.toStringAsFixed(2))),
      );

      if (i < reversedTransactions.length - 1) {
        runningBalance =
            runningBalance - monthData['income'] + monthData['expense'];
      }
    }

    spots.sort((a, b) => a.x.compareTo(b.x));

    ref.read(currentYearMontlyTransactionsProvider.notifier).setValue(spots);
  }
}

enum LiquidityPeriod { year, month, custom }

@Riverpod(keepAlive: true)
class SelectedLiquidityPeriod extends _$SelectedLiquidityPeriod {
  @override
  LiquidityPeriod build() => LiquidityPeriod.year;

  void setValue(LiquidityPeriod value) => state = value;
}

@Riverpod(keepAlive: true)
class LiquidityAnchor extends _$LiquidityAnchor {
  @override
  DateTime build() => DateTime.now();

  void setDate(DateTime date) => state = date;
}

@Riverpod(keepAlive: true)
class LiquidityCustomFrom extends _$LiquidityCustomFrom {
  @override
  DateTime? build() => null;

  void setDate(DateTime? date) => state = date;
}

@Riverpod(keepAlive: true)
class LiquidityCustomTo extends _$LiquidityCustomTo {
  @override
  DateTime? build() => null;

  void setDate(DateTime? date) => state = date;
}

class LiquidityRange {
  const LiquidityRange(this.start, this.end);

  final DateTime start;
  final DateTime end;
}

LiquidityRange? liquidityRange(
  LiquidityPeriod period,
  DateTime anchor,
  DateTime? customFrom,
  DateTime? customTo,
) {
  switch (period) {
    case LiquidityPeriod.year:
      return LiquidityRange(
        DateTime(anchor.year, 1, 1),
        DateTime(anchor.year, 12, 31),
      );
    case LiquidityPeriod.month:
      return LiquidityRange(
        DateTime(anchor.year, anchor.month, 1),
        DateTime(anchor.year, anchor.month + 1, 0),
      );
    case LiquidityPeriod.custom:
      if (customFrom == null || customTo == null) return null;
      return LiquidityRange(
        DateUtils.dateOnly(customFrom),
        DateUtils.dateOnly(customTo),
      );
  }
}

int daysBetween(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

class LiquiditySeries {
  const LiquiditySeries({
    required this.spots,
    required this.start,
    required this.length,
    required this.startBalance,
    required this.endBalance,
  });

  final List<FlSpot> spots;
  final DateTime start;
  final int length;
  final double startBalance;
  final double endBalance;

  DateTime dateAt(int x) => DateTime(start.year, start.month, start.day + x);
}

LiquiditySeries buildLiquiditySeries({
  required double currentBalance,
  required Map<DateTime, double> dailyNet,
  required LiquidityRange range,
  required DateTime today,
}) {
  final start = DateUtils.dateOnly(range.start);
  final end = DateUtils.dateOnly(range.end);
  final lastDay = end.isAfter(DateUtils.dateOnly(today))
      ? DateUtils.dateOnly(today)
      : end;
  final length = daysBetween(start, end) + 1;

  final double totalAfterStart = dailyNet.entries
      .where((e) => !e.key.isBefore(start))
      .fold(0.0, (sum, e) => sum + e.value);
  final startBalance = double.parse(
    (currentBalance - totalAfterStart).toStringAsFixed(2),
  );

  if (lastDay.isBefore(start)) {
    return LiquiditySeries(
      spots: const [],
      start: start,
      length: length,
      startBalance: startBalance,
      endBalance: startBalance,
    );
  }

  final Map<int, double> netByIndex = {};
  for (final entry in dailyNet.entries) {
    if (entry.key.isBefore(start) || entry.key.isAfter(lastDay)) continue;
    netByIndex[daysBetween(start, entry.key)] = entry.value;
  }
  // Punti solo nel primo giorno, nell'ultimo e nei giorni con transazioni,
  // così il cursore del grafico si aggancia ai giorni in cui il saldo cambia.
  final indexes = {0, daysBetween(start, lastDay), ...netByIndex.keys}.toList()
    ..sort();

  final List<FlSpot> spots = [];
  double balance = startBalance;
  for (final index in indexes) {
    balance += netByIndex[index] ?? 0;
    spots.add(
      FlSpot(index.toDouble(), double.parse(balance.toStringAsFixed(2))),
    );
  }

  return LiquiditySeries(
    spots: spots,
    start: start,
    length: length,
    startBalance: startBalance,
    endBalance: spots.last.y,
  );
}

@Riverpod(keepAlive: true)
Future<LiquiditySeries?> liquiditySeries(Ref ref) async {
  final range = liquidityRange(
    ref.watch(selectedLiquidityPeriodProvider),
    ref.watch(liquidityAnchorProvider),
    ref.watch(liquidityCustomFromProvider),
    ref.watch(liquidityCustomToProvider),
  );
  if (range == null) return null;

  final accounts = await ref.watch(accountsProvider.future);
  final double currentBalance = accounts
      .where((account) => account.countNetWorth && account.deletedAt == null)
      .fold(0.0, (sum, account) => sum + (account.total ?? 0));

  final rows = await ref
      .read(transactionsRepositoryProvider)
      .dailyTotalsFrom(range.start);
  final Map<DateTime, double> dailyNet = {};
  for (final row in rows) {
    final day = DateTime.parse(row['day'] as String);
    dailyNet[day] =
        ((row['income'] as num?) ?? 0).toDouble() -
        ((row['expense'] as num?) ?? 0).toDouble();
  }

  return buildLiquiditySeries(
    currentBalance: currentBalance,
    dailyNet: dailyNet,
    range: range,
    today: DateTime.now(),
  );
}
