import 'bank_money.dart';
import 'bank_remote_transaction.dart';
import '../banking_balance.dart';

class BankBalanceSnapshot {
  final BankMoney money;
  final DateTime at;

  final DateTime? observedAt;
  final DateTime? referenceDay;

  const BankBalanceSnapshot(
    this.money,
    this.at, {
    this.observedAt,
    this.referenceDay,
  });
}

BankMoney? selectAvailableBalance(
  List<BankingBalance> balances,
  String currency,
) => selectAvailableSnapshot(
  balances,
  currency,
  DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
)?.money;

BankBalanceSnapshot? selectAvailableSnapshot(
  List<BankingBalance> balances,
  String currency,
  DateTime readAt,
) {
  final candidates = <({BankBalanceSnapshot snapshot, bool interim})>[];
  for (final balance in balances) {
    if (balance.amount.currency != currency ||
        (balance.kind != BankingBalanceKind.interimAvailable &&
            balance.kind != BankingBalanceKind.available)) {
      continue;
    }
    try {
      final money = BankMoney.parse(balance.amount.decimalAmount, currency);
      money.projection;
      candidates.add((
        snapshot: BankBalanceSnapshot(
          money,
          readAt,
          observedAt: balance.observedAt,
          referenceDay: balance.referenceDate,
        ),
        interim: balance.kind == BankingBalanceKind.interimAvailable,
      ));
    } on FormatException {
      continue;
    }
  }
  DateTime? sourceTime(BankBalanceSnapshot value) =>
      value.observedAt ?? value.referenceDay;
  final newest = candidates
      .map((item) => sourceTime(item.snapshot))
      .nonNulls
      .fold<DateTime?>(
        null,
        (latest, time) =>
            latest == null || time.isAfter(latest) ? time : latest,
      );
  final current = candidates.where(
    (item) => sourceTime(item.snapshot) == newest,
  );
  final preferred = current.any((item) => item.interim)
      ? current.where((item) => item.interim)
      : current;
  final first = preferred.firstOrNull?.snapshot;
  if (first == null ||
      preferred.any(
        (item) => item.snapshot.money.minorUnits != first.money.minorUnits,
      )) {
    return null;
  }
  return first;
}

bool hasUnanchoredZeroBookedBalance(
  List<BankingBalance> balances,
  String currency,
) {
  final entries = balances.where(
    (balance) =>
        balance.amount.currency == currency &&
        (balance.kind == BankingBalanceKind.closingBooked ||
            balance.kind == BankingBalanceKind.interimBooked),
  );
  return entries.isNotEmpty &&
      entries.every((balance) {
        try {
          return BankRemoteTransaction.normalizeId(
                    balance.lastCommittedEntryId,
                  ) ==
                  null &&
              BankMoney.parse(
                    balance.amount.decimalAmount,
                    currency,
                  ).minorUnits ==
                  BigInt.zero;
        } on FormatException {
          return false;
        }
      });
}

/// A booked balance needs a matching entry or a verifiable closing date.
BankBalanceSnapshot? selectBankBalance(
  List<BankingBalance> balances,
  List<BankRemoteTransaction> transactions,
  String currency,
  DateTime? serverTime, {
  bool hasVerifiedOpening = false,
  bool completeHistory = false,
}) {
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
    final BankMoney money;
    try {
      money = BankMoney.parse(balance.amount.decimalAmount, currency);
      money.projection;
    } on FormatException {
      continue;
    }
    final closedDay =
        referenceEnd != null &&
        referenceEnd.isBefore(serverTime) &&
        serverTime.difference(referenceEnd) <= const Duration(days: 2) &&
        balance.kind == BankingBalanceKind.closingBooked &&
        (hasVerifiedOpening || (completeHistory && booked.isNotEmpty)) &&
        booked.every((item) => !item.date.isAfter(referenceDay!));
    final dateAnchored = marker == null && closedDay;
    if (!dateAnchored) {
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
    candidates.add(
      BankBalanceSnapshot(
        money,
        dateAnchored ? referenceEnd : at,
        observedAt: observed,
        referenceDay: referenceDay,
      ),
    );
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
