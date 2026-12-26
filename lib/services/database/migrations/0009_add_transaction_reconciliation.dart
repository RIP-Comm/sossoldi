// ignore_for_file: file_names

import 'package:sqflite/sqflite.dart';
import '../migration_base.dart';

// Models
import '/model/transaction.dart';

class AddTransactionReconciliation extends Migration {
  AddTransactionReconciliation()
    : super(
        version: 9,
        description: 'Add reconciliation column to transaction table',
      );

  @override
  Future<void> up(Database db) async {
    await db.execute(
      'ALTER TABLE `$transactionTable` ADD COLUMN '
      '`${TransactionFields.reconciliation}` INTEGER NOT NULL DEFAULT 0 '
      'CHECK (${TransactionFields.reconciliation} IN (0, 1))',
    );
    await markReconciliations(db);
  }

  /// Marks the reconciliations saved before the column existed. They can only
  /// be told apart by the note they were created with and by the missing
  /// category, which is mandatory for the income and expenses of the user.
  static Future<void> markReconciliations(DatabaseExecutor db) => db.execute(
    'UPDATE `$transactionTable` SET ${TransactionFields.reconciliation} = 1 '
    "WHERE ${TransactionFields.note} = 'Reconciliation' "
    'AND ${TransactionFields.idCategory} IS NULL '
    "AND ${TransactionFields.type} != '${TransactionType.transfer.code}'",
  );
}
