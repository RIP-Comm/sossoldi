enum BankReconciliationFailure {
  missingStableIdentity,
  identityCollision,
  alreadyLinked,
  missingLocalAccount,
  invalidConnectionState,
}

class BankReconciliationException implements Exception {
  final BankReconciliationFailure failure;
  final String message;

  const BankReconciliationException(this.failure, this.message);

  @override
  String toString() => 'BankReconciliationException($failure, $message)';
}
