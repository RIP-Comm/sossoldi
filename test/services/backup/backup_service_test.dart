import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sossoldi/model/bank_account.dart';
import 'package:sossoldi/model/bank_connection.dart';
import 'package:sossoldi/model/budget.dart';
import 'package:sossoldi/model/category_transaction.dart';
import 'package:sossoldi/model/currency.dart';
import 'package:sossoldi/model/transaction.dart';
import 'package:sossoldi/services/backup/backup_service.dart';
import 'package:sossoldi/services/backup/money_manager_converter.dart';
import 'package:sossoldi/services/database/migration_manager.dart';
import 'package:sossoldi/services/database/sossoldi_database.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as sqflite_ffi;

const String moneyManagerHeader =
    'Date,Account,Category,Subcategory,Note,EUR,Income/Expense,Tag,'
    'Description,Amount,Currency,Account';

const List<String> checkedTables = [
  bankAccountTable,
  categoryTransactionTable,
  transactionTable,
  budgetTable,
  currencyTable,
];

void main() {
  late SossoldiDatabase sossoldiDatabase;
  late sqflite.Database db;
  late BackupService service;
  late Directory dir;

  setUpAll(() async {
    sqflite_ffi.sqfliteFfiInit();
    sqflite_ffi.databaseFactory = sqflite_ffi.databaseFactoryFfi;
    sossoldiDatabase = SossoldiDatabase(dbName: 'backup_service_test.db');
    db = await sossoldiDatabase.database;
    service = BackupService(
      database: sossoldiDatabase,
      temporaryDirectory: () async => Directory.systemTemp,
    );
  });

  setUp(() async {
    await sossoldiDatabase.clearDatabase();
    await sossoldiDatabase.fillDemoData(countOfGeneratedTransaction: 200);
    dir = await Directory.systemTemp.createTemp('backup_service_test');
  });

  tearDown(() async {
    await dir.delete(recursive: true);
    await sossoldiDatabase.clearDatabase();
  });

  tearDownAll(() async {
    await sossoldiDatabase.close();
  });

  Future<int> count(String table) async {
    List<Map<String, Object?>> result = await db.rawQuery(
      'SELECT COUNT(*) FROM "$table"',
    );
    return sqflite.Sqflite.firstIntValue(result) ?? 0;
  }

  Future<Map<String, int>> countAll() async {
    Map<String, int> counts = {};
    for (String table in checkedTables) {
      counts[table] = await count(table);
    }
    return counts;
  }

  Future<Map<String, List<Map<String, Object?>>>> readAll() async {
    List<Map<String, Object?>> tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name NOT LIKE 'sqlite_%' AND name != 'android_metadata'",
    );
    Map<String, List<Map<String, Object?>>> content = {};
    for (Map<String, Object?> table in tables) {
      String name = table['name'] as String;
      content[name] = await db.query(name, orderBy: 'rowid');
    }
    return content;
  }

  Future<File> writeFile(String name, String content) async {
    File file = File('${dir.path}/$name');
    await file.writeAsString(content);
    return file;
  }

  group('Money Manager import', () {
    test('replaces accounts, categories, transactions and budgets', () async {
      int currencies = await count(currencyTable);
      File file = await writeFile(
        'mm.csv',
        '$moneyManagerHeader\n'
            '11/13/2026 10:00:00,Cash,🍜 Food,Lunch,,12.5,Expense,,,12.5,EUR,12.5\n'
            '11/12/2026 09:00:00,Bank,Salary,,,1000,Income,,,1000,EUR,1000\n'
            '11/11/2026 08:00:00,Bank,Cash,,,50,Transfer-Out,,,50,EUR,50\n',
      );

      int skipped = await service.importMoneyManager(file);

      expect(skipped, 0);
      expect(await countAll(), {
        bankAccountTable: 2,
        categoryTransactionTable: 3,
        transactionTable: 3,
        budgetTable: 0,
        currencyTable: currencies,
      });
      List<Map<String, Object?>> lunch = await db.query(
        categoryTransactionTable,
        where: '${CategoryTransactionFields.name} = ?',
        whereArgs: ['Lunch'],
      );
      expect(lunch.single[CategoryTransactionFields.parent] != null, true);
    });

    test('a file that is not a Money Manager export changes nothing', () async {
      Map<String, int> before = await countAll();
      File file = await writeFile('bad.csv', 'table_name,id,name\nfoo,1,bar\n');

      await expectLater(
        service.importMoneyManager(file),
        throwsA(isA<MoneyManagerFormatException>()),
      );
      expect(await countAll(), before);
    });

    test('an unknown language or type changes nothing', () async {
      Map<String, int> before = await countAll();
      File file = await writeFile(
        'unknown.csv',
        '$moneyManagerHeader\n'
            '11/13/2026 10:00:00,Cash,Food,,,12.5,Bonifico,,,12.5,EUR,12.5\n',
      );

      await expectLater(
        service.importMoneyManager(file),
        throwsA(isA<MoneyManagerFormatException>()),
      );
      expect(await countAll(), before);
    });

    test('a real Money Manager export gives the expected total', () async {
      // Anonymized Italian export made with the app, the total is computed on the file
      File file = File('test/fixtures/money_manager_export.xlsx');

      int skipped = await service.importMoneyManager(file);

      List<Map<String, Object?>> result = await db.rawQuery(
        'SELECT SUM(CASE ${TransactionFields.type} '
        "WHEN 'IN' THEN ${TransactionFields.amount} "
        "WHEN 'OUT' THEN -${TransactionFields.amount} ELSE 0 END) AS total "
        'FROM "$transactionTable"',
      );
      double total = result.first['total'] as double;
      expect(skipped, 0);
      expect(total.toStringAsFixed(2), '2800.10');
    });
  });

  group('database backup', () {
    test('export then import gives back the exported data', () async {
      Map<String, List<Map<String, Object?>>> before = await readAll();
      File backup = File('${dir.path}/backup.db');
      await backup.writeAsBytes(await service.exportDatabase());

      await db.delete(transactionTable);
      await db.delete(budgetTable);
      await service.importDatabase(backup);

      expect(await readAll(), before);
    });

    test('bank connection identifiers are not exported', () async {
      String now = DateTime(2026, 1, 1).toIso8601String();
      await db.insert(bankConnectionTable, {
        BankConnectionFields.providerId: 'enable_banking',
        BankConnectionFields.institutionName: 'Bank',
        BankConnectionFields.institutionCountry: 'IT',
        BankConnectionFields.applicationId: 'app',
        BankConnectionFields.remoteConnectionId: 'secret-session',
        BankConnectionFields.status: 'ACTIVE',
        BankConnectionFields.createdAt: now,
        BankConnectionFields.updatedAt: now,
      });
      await db.update(bankAccountTable, {
        BankAccountFields.ebAccountUid: 'secret-account',
      });

      String path = '${dir.path}/backup.db';
      await File(path).writeAsBytes(await service.exportDatabase());
      sqflite.Database exported = await sqflite.openDatabase(
        path,
        readOnly: true,
      );
      List<Map<String, Object?>> connections = await exported.query(
        bankConnectionTable,
      );
      List<Map<String, Object?>> accounts = await exported.query(
        bankAccountTable,
      );
      await exported.close();

      Map<String, Object?> connection = connections.single;
      expect(connection[BankConnectionFields.remoteConnectionId], null);
      expect(connection[BankConnectionFields.status], 'REAUTH_REQUIRED');
      for (Map<String, Object?> account in accounts) {
        expect(account[BankAccountFields.ebAccountUid], null);
      }
    });

    test('a file that is not a database changes nothing', () async {
      Map<String, int> before = await countAll();
      File file = await writeFile('notes.db', 'this is not a database');

      await expectLater(
        service.importDatabase(file),
        throwsA(isA<BackupFormatException>()),
      );
      expect(await countAll(), before);
    });

    test('a backup made by an older version is migrated', () async {
      String path = '${dir.path}/old.db';
      sqflite.Database old = await sqflite.openDatabase(
        path,
        version: 7,
        onCreate: (db, version) async {
          await MigrationManager().migrate(db, 0, version);
        },
      );
      String now = DateTime(2025, 1, 1).toIso8601String();
      await old.insert(bankAccountTable, {
        BankAccountFields.name: 'Old account',
        BankAccountFields.symbol: 'payments',
        BankAccountFields.color: 0,
        BankAccountFields.startingValue: 10.0,
        BankAccountFields.active: 1,
        BankAccountFields.mainAccount: 1,
        BankAccountFields.createdAt: now,
        BankAccountFields.updatedAt: now,
      });
      await old.close();

      await service.importDatabase(File(path));

      List<Map<String, Object?>> accounts = await db.query(bankAccountTable);
      expect(accounts.single[BankAccountFields.name], 'Old account');
      expect(await count(transactionTable), 0);

      // The migration works on a copy, the original file stays at version 7
      sqflite.Database original = await sqflite.openDatabase(
        path,
        readOnly: true,
      );
      expect(await original.getVersion(), 7);
      await original.close();
    });
  });
}
