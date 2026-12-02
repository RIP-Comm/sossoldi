// ignore_for_file: file_names

import 'package:sqflite/sqflite.dart';

import '../migration_base.dart';

class GuardBankSyncSnapshots extends Migration {
  GuardBankSyncSnapshots()
    : super(
        version: 13,
        description: 'Preserve bank balance source timestamps',
      );

  @override
  Future<void> up(Database db) async {
    await db.execute(
      'ALTER TABLE bankAccount ADD COLUMN availableBalanceObservedAt TEXT',
    );
    await db.execute(
      'ALTER TABLE bankAccount ADD COLUMN availableBalanceReferenceDay TEXT',
    );
    await db.execute(
      'ALTER TABLE bankSyncState ADD COLUMN balanceObservedAt TEXT',
    );
    await db.execute(
      'ALTER TABLE bankSyncState ADD COLUMN balanceReferenceDay TEXT',
    );
    await db.execute("""
      UPDATE bankSyncState
      SET openingMinor = NULL, projectedOpening = NULL, balanceMinor = NULL, balanceAt = NULL
      WHERE openingMinor = '0' AND balanceMinor = '0' AND historyFrom IS NULL
        AND NOT EXISTS (
          SELECT 1 FROM bankRemoteTransaction r
          WHERE r.accountId = bankSyncState.accountId AND r.remoteStatus = 'BOOK'
        )
    """);
  }
}
