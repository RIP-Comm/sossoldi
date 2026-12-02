enum BankingFailure {
  authentication,
  forbidden,
  rateLimited,
  unavailable,
  invalidResponse,
  rejected,
  connectionExpired,
  connectionRevoked,
  connectionClosed,
  notFound,
  noAccounts,
  unsupportedHistoryPeriod,
}

class BankingException implements Exception {
  final String providerId;
  final BankingFailure failure;
  final Duration? retryAfter;
  final DateTime? suggestedHistoryFrom;
  final bool tryShorterHistory;

  const BankingException({
    required this.providerId,
    required this.failure,
    this.retryAfter,
    this.suggestedHistoryFrom,
    this.tryShorterHistory = false,
  });

  bool get isRetryable =>
      failure == BankingFailure.rateLimited ||
      failure == BankingFailure.unavailable;

  bool get confirmsMissingConnection => {
    BankingFailure.connectionRevoked,
    BankingFailure.connectionClosed,
    BankingFailure.notFound,
  }.contains(failure);

  @override
  String toString() => 'BankingException($providerId, ${failure.name})';
}
