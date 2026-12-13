import 'eb_transaction.dart';

/// Paginated envelope from `GET /accounts/{uid}/transactions`.
///
/// [continuationKey] is echoed back on the next request to fetch more pages.
class EbTransactionsPage {
  final List<EbTransaction> transactions;
  final String? continuationKey;
  final int rejectedRecords;
  final int? rawRecords;
  final DateTime? serverTime;

  const EbTransactionsPage({
    this.transactions = const [],
    this.continuationKey,
    this.rejectedRecords = 0,
    this.rawRecords,
    this.serverTime,
  });

  static bool _isTransient(Map<String, dynamic> record) {
    final status = record['status'];
    final reference = record['entry_reference'];
    return const {'OTHR', 'HOLD', 'SCHD'}.contains(status) ||
        (status == 'PDNG' &&
            (reference is! String || reference.trim().isEmpty));
  }

  static EbTransactionsPage fromJson(
    Map<String, dynamic> json, {
    bool collectRejectedRecords = false,
    bool forLedger = false,
  }) {
    final raw = json['transactions'];
    if (raw is! List) throw const FormatException('Missing transaction list');
    final transactions = <EbTransaction>[];
    var rejected = 0;
    for (final record in raw) {
      final pending = forLedger && record is Map && record['status'] == 'PDNG';
      try {
        final json = record as Map<String, dynamic>;
        if (forLedger && _isTransient(json)) continue;
        transactions.add(
          EbTransaction.fromJson(json, allowNumericAmount: forLedger),
        );
      } on FormatException {
        if (pending) continue;
        if (!collectRejectedRecords) rethrow;
        rejected++;
      } on TypeError {
        if (pending) continue;
        if (!collectRejectedRecords) rethrow;
        rejected++;
      }
    }
    final key = json['continuation_key'] as String?;
    if (forLedger && key?.trim().isEmpty == true) {
      throw const FormatException('Empty transaction continuation key');
    }
    return EbTransactionsPage(
      transactions: transactions,
      continuationKey: key == null || key.trim().isEmpty ? null : key,
      rejectedRecords: rejected,
      rawRecords: raw.length,
      serverTime: json['_server_date'] == null
          ? null
          : DateTime.parse(json['_server_date'] as String),
    );
  }
}
