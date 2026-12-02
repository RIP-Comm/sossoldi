import '../banking_balance.dart';
import '../banking_money.dart';
import '../banking_transaction.dart';
import 'models/eb_amount.dart';
import 'models/eb_balance.dart';
import 'models/eb_transaction.dart';
import 'models/eb_transactions_page.dart';

class EnableBankingDataMapper {
  const EnableBankingDataMapper();

  BankingMoney money(EbAmount value) =>
      BankingMoney(decimalAmount: value.exactAmount, currency: value.currency);

  BankingBalance balance(EbBalance value) => BankingBalance(
    name: value.name,
    amount: money(value.balanceAmount),
    kind: switch (value.balanceType) {
      'CLBD' => BankingBalanceKind.closingBooked,
      'ITBD' => BankingBalanceKind.interimBooked,
      'CLAV' => BankingBalanceKind.available,
      'ITAV' => BankingBalanceKind.interimAvailable,
      _ => BankingBalanceKind.other,
    },
    referenceDate: value.referenceDate,
    observedAt: value.lastChangeDateTime,
    lastCommittedEntryId: value.lastCommittedTransaction,
  );

  BankingTransaction transaction(
    EbTransaction value, {
    bool allowSignedDebit = false,
  }) {
    var amount = money(value.transactionAmount);
    if (amount.decimalAmount.startsWith('-')) {
      if (!allowSignedDebit || value.creditDebitIndicator != 'DBIT') {
        throw const FormatException('Negative transaction magnitude');
      }
      amount = BankingMoney(
        decimalAmount: amount.decimalAmount.substring(1),
        currency: amount.currency,
      );
    }
    return BankingTransaction(
      entryId: value.entryReference,
      transactionId: value.transactionId,
      status: switch (value.status) {
        'BOOK' => BankingTransactionStatus.booked,
        'PDNG' => BankingTransactionStatus.pending,
        'CNCL' => BankingTransactionStatus.cancelled,
        'RJCT' => BankingTransactionStatus.rejected,
        'HOLD' => BankingTransactionStatus.held,
        'SCHD' => BankingTransactionStatus.scheduled,
        'OTHR' => BankingTransactionStatus.other,
        _ => BankingTransactionStatus.unknown,
      },
      direction: switch (value.creditDebitIndicator) {
        'CRDT' => BankingDirection.credit,
        'DBIT' => BankingDirection.debit,
        _ => BankingDirection.unknown,
      },
      amount: amount,
      bookingDate: value.bookingDate,
      valueDate: value.valueDate,
      transactionDate: value.transactionDate,
      creditorName: value.creditorName,
      debtorName: value.debtorName,
      note: value.note,
      remittanceInformation: value.remittanceInformation,
    );
  }

  BankingTransactionsPage transactions(
    EbTransactionsPage value, {
    bool collectRejectedRecords = false,
    bool forLedger = false,
  }) {
    final items = <BankingTransaction>[];
    var rejected = value.rejectedRecords;
    for (final item in value.transactions) {
      try {
        items.add(transaction(item, allowSignedDebit: forLedger));
      } on FormatException {
        if (forLedger && item.status == 'PDNG') continue;
        if (!collectRejectedRecords) rethrow;
        rejected++;
      }
    }
    return BankingTransactionsPage(
      transactions: items,
      nextCursor: value.continuationKey?.trim().isEmpty == true
          ? null
          : value.continuationKey,
      serverTime: value.serverTime,
      rejectedRecords: rejected,
      rawRecords: value.rawRecords,
    );
  }
}
