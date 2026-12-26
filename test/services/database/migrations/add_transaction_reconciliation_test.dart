import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sossoldi/model/base_entity.dart';
import 'package:sossoldi/model/transaction.dart';
import 'package:sossoldi/services/database/migration_manager.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('v8 upgrade marks only the existing reconciliations', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final manager = MigrationManager();
    final dbPath = path.join(
      Directory.systemTemp.path,
      'sossoldi_reconciliation_migration_test.db',
    );
    addTearDown(() => databaseFactory.deleteDatabase(dbPath));

    final v8 = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 8,
        onCreate: (db, version) => manager.migrate(db, 0, version),
      ),
    );
    Future<int> insert(
      String note,
      TransactionType type, {
      int? idCategory,
      int? idBankAccountTransfer,
    }) => v8.insert(transactionTable, {
      TransactionFields.date: '2026-01-01T00:00:00.000Z',
      TransactionFields.amount: 10,
      TransactionFields.type: type.code,
      TransactionFields.note: note,
      TransactionFields.idCategory: idCategory,
      TransactionFields.idBankAccount: 1,
      TransactionFields.idBankAccountTransfer: idBankAccountTransfer,
      TransactionFields.recurring: 0,
      BaseEntityFields.createdAt: '2026-01-01T00:00:00.000Z',
      BaseEntityFields.updatedAt: '2026-01-01T00:00:00.000Z',
    });
    final reconciliations = [
      await insert('Reconciliation', TransactionType.income),
      await insert('Reconciliation', TransactionType.expense),
    ];
    // Added by the user
    await insert('Reconciliation', TransactionType.expense, idCategory: 1);
    await insert(
      'Reconciliation',
      TransactionType.transfer,
      idBankAccountTransfer: 2,
    );
    // Imported from a CSV without categories
    await insert('Groceries', TransactionType.expense);
    await v8.close();

    final v9 = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(version: 9, onUpgrade: manager.migrate),
    );
    addTearDown(v9.close);
    final marked = await v9.query(
      transactionTable,
      where: '${TransactionFields.reconciliation} = 1',
    );
    expect(marked.map((row) => row[BaseEntityFields.id]), reconciliations);
    expect(await v9.query(transactionTable), hasLength(5));
  });
}
