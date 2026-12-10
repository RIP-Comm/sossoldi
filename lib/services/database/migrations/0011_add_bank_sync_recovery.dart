// ignore_for_file: file_names

import 'package:sqflite/sqflite.dart';

import '../migration_base.dart';

class AddBankSyncRecovery extends Migration {
  AddBankSyncRecovery()
    : super(version: 11, description: 'Store bank sync recovery state');

  @override
  Future<void> up(Database db) async {
    await db.execute('ALTER TABLE bankSyncState ADD COLUMN fullHistoryAt TEXT');
    await db.execute('''
      CREATE TABLE bankSyncCooldown (
        accountId INTEGER NOT NULL,
        interactive INTEGER NOT NULL,
        sessionId TEXT NOT NULL,
        accountUid TEXT NOT NULL,
        untilEpochMilliseconds INTEGER NOT NULL,
        PRIMARY KEY (accountId, interactive)
      )
    ''');
  }
}
