import 'bank_money.dart';
import 'bank_remote_transaction.dart';
import '../banking_balance.dart';

class BankBalanceSnapshot {
  final BankMoney money;
  final DateTime at;

  const BankBalanceSnapshot(this.money, this.at);
}

BankMoney? selectAvailableBalance(
  List<BankingBalance> balances,
  String currency,
) {
  final matching = balances.where(
    (balance) => balance.amount.currency == currency,
  );
  final interim = matching.where(
    (balance) => balance.kind == BankingBalanceKind.interimAvailable,
  );
  final candidates = interim.isNotEmpty
      ? interim
      : matching.where(
          (balance) => balance.kind == BankingBalanceKind.available,
        );
  BankMoney? selected;
  for (final balance in candidates) {
    final BankMoney money;
    try {
      money = BankMoney.parse(balance.amount.decimalAmount, currency);
      money.projection;
    } on FormatException {
      return null;
    }
    if (selected != null && selected.minorUnits != money.minorUnits) {
      return null;
    }
    selected = money;
  }
  return selected;
}

/// Reconciliation uses booked balances whose last entry is in this fetched batch.
BankBalanceSnapshot? selectBankBalance(
  List<BankingBalance> balances,
  List<BankRemoteTransaction> transactions,
  String currency,
  DateTime? serverTime,
) {
  if (serverTime == null) return null;
  final booked = transactions.where((item) => item.status == 'BOOK').toList();
  final candidates = <BankBalanceSnapshot>[];
  for (final balance in balances) {
    if (balance.amount.currency != currency ||
        !const {
          BankingBalanceKind.closingBooked,
          BankingBalanceKind.interimBooked,
        }.contains(balance.kind)) {
      continue;
    }
    final marker = BankRemoteTransaction.normalizeId(
      balance.lastCommittedEntryId,
    );
    final reference = balance.referenceDate;
    final observed = balance.observedAt;
    final referenceDay = reference == null
        ? null
        : DateTime.utc(reference.year, reference.month, reference.day);
    if (referenceDay != null && referenceDay.isAfter(serverTime)) continue;
    final referenceEnd = referenceDay?.add(
      const Duration(days: 1, seconds: -1),
    );
    final at =
        referenceDay != null &&
            (observed == null || observed.isBefore(referenceDay))
        ? (referenceEnd!.isAfter(serverTime) ? serverTime : referenceEnd)
        : observed;
    if (at == null ||
        at.isAfter(serverTime) ||
        serverTime.difference(at) > const Duration(days: 2)) {
      continue;
    }
    if (booked.any((item) => item.date.isAfter(at))) continue;
    final money = BankMoney.parse(balance.amount.decimalAmount, currency);
    final emptyZero =
        booked.isEmpty && marker == null && money.minorUnits == BigInt.zero;
    if (!emptyZero) {
      if (marker == null ||
          !booked.any((item) => item.entryReference == marker)) {
        continue;
      }
      final markerDate = booked
          .firstWhere((item) => item.entryReference == marker)
          .date;
      if (booked.any((item) => item.date.isAfter(markerDate))) continue;
      // A timestamp within the booking day cannot order other postings dated that day.
      if (at.isBefore(markerDate.add(const Duration(days: 1))) &&
          booked.any(
            (item) => item.entryReference != marker && item.date == markerDate,
          )) {
        continue;
      }
    }
    money.projection;
    candidates.add(BankBalanceSnapshot(money, at));
  }
  candidates.sort((first, second) => second.at.compareTo(first.at));
  if (candidates.isEmpty) return null;
  final newest = candidates.first;
  if (candidates.any(
    (item) =>
        item.at == newest.at &&
        item.money.minorUnits != newest.money.minorUnits,
  )) {
    return null;
  }
  return newest;
}
