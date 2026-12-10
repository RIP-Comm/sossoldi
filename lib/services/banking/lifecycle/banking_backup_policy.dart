import '../../../model/bank_account.dart';
import '../../../model/bank_connection.dart';

class BankingBackupPolicy {
  const BankingBackupPolicy._();

  static Map<String, Object?> sanitizeForExport(
    String table,
    Map<String, Object?> row,
  ) {
    final sanitized = Map<String, Object?>.from(row);
    if (table == bankConnectionTable) {
      sanitized[BankConnectionFields.remoteConnectionId] = null;
      sanitized[BankConnectionFields.pendingRemoteConnectionId] = null;
      sanitized[BankConnectionFields.pendingAuthorizationId] = null;
      sanitized[BankConnectionFields.pendingValidUntil] = null;
      final status = sanitized[BankConnectionFields.status];
      if (status != BankConnectionStatus.revoked.code &&
          status != BankConnectionStatus.disconnected.code) {
        sanitized[BankConnectionFields.status] =
            BankConnectionStatus.reauthRequired.code;
      }
    } else if (table == bankAccountTable) {
      sanitized[BankAccountFields.ebAccountUid] = null;
      sanitized[BankAccountFields.lastSyncAt] = null;
      sanitized.remove(BankAccountFields.availableBalance);
      sanitized.remove(BankAccountFields.availableBalanceReadAt);
      sanitized.remove(BankAccountFields.availableBalanceObservedAt);
      sanitized.remove(BankAccountFields.availableBalanceReferenceDay);
    }
    if (table == 'bankSyncState') {
      sanitized['checkpoint'] = null;
      sanitized['completedAt'] = null;
      if (sanitized.containsKey('fullHistoryAt')) {
        sanitized['fullHistoryAt'] = null;
      }
    }
    return sanitized;
  }

  static Map<String, Object?> sanitizeForRestore(
    String table,
    Map<String, Object?> row,
  ) => sanitizeForExport(table, row);
}
