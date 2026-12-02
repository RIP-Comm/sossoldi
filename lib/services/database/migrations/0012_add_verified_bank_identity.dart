// ignore_for_file: file_names

import 'package:sqflite/sqflite.dart';

import '../migration_base.dart';

class AddVerifiedBankIdentity extends Migration {
  AddVerifiedBankIdentity()
    : super(
        version: 12,
        description: 'Distinguish verified primary bank identities',
      );

  @override
  Future<void> up(Database db) async {
    await db.execute(
      'ALTER TABLE bankAccount ADD COLUMN primaryIdentificationHash TEXT',
    );
    await db.execute('ALTER TABLE bankSyncState ADD COLUMN appliedAt TEXT');
    // Legacy storage sorted the hashes, so the first of several is not known to be primary.
    await db.execute('''
      UPDATE bankSyncState SET appliedAt = completedAt, fullHistoryAt = CASE
        WHEN strategy = 'longest' THEN COALESCE(fullHistoryAt, completedAt)
        WHEN fullHistoryAt = completedAt THEN NULL
        ELSE fullHistoryAt END
    ''');
  }
}
