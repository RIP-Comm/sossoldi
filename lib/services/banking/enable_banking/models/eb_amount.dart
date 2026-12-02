/// Monetary amount as returned by Enable Banking.
///
/// The API decimal string is retained for exact arithmetic; [amount] is a legacy projection.
class EbAmount {
  final num amount;
  final String currency;
  final String? decimalAmount;

  const EbAmount({
    required this.amount,
    required this.currency,
    this.decimalAmount,
  });

  String get exactAmount => decimalAmount ?? amount.toString();

  static EbAmount fromJson(
    Map<String, dynamic> json, {
    bool allowNumber = false,
  }) {
    final raw = json['amount'];
    final exact = switch (raw) {
      final String decimal => decimal,
      final num numeric
          when allowNumber &&
              numeric.isFinite &&
              numeric.abs() <= 90071992547409 =>
        numeric.toString(),
      _ => throw const FormatException('Invalid bank amount'),
    };
    return EbAmount(
      amount: num.parse(exact),
      currency: json['currency'] as String,
      decimalAmount: exact,
    );
  }
}
