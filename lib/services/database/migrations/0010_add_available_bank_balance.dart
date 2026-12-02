// ignore_for_file: file_names

import 'package:sqflite/sqflite.dart';

import '../../../model/bank_account.dart';
import '../migration_base.dart';

class AddAvailableBankBalance extends Migration {
  AddAvailableBankBalance()
    : super(
        version: 10,
        description: 'Store the latest available bank balance',
      );

  @override
  Future<void> up(Database db) async {
    await db.execute(
      'ALTER TABLE $bankAccountTable ADD COLUMN ${BankAccountFields.availableBalance} REAL',
    );
    await db.execute(
      'ALTER TABLE $bankAccountTable ADD COLUMN ${BankAccountFields.availableBalanceReadAt} INTEGER',
    );
  }
}
