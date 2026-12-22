import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sossoldi/model/bank_account.dart';
import 'package:sossoldi/model/category_transaction.dart';
import 'package:sossoldi/model/transaction.dart';
import 'package:sossoldi/providers/settings_provider.dart';
import 'package:sossoldi/providers/statistics_provider.dart';
import 'package:sossoldi/providers/transactions_provider.dart';
import 'package:sossoldi/services/database/repositories/transactions_repository.dart';
import 'package:sossoldi/services/database/sossoldi_database.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as sqflite_ffi;

void main() {
  late SossoldiDatabase sossoldiDatabase;
  late sqflite.Database db;
  late TransactionsRepository repository;

  setUpAll(() async {
    sqflite_ffi.sqfliteFfiInit();
    sqflite_ffi.databaseFactory = sqflite_ffi.databaseFactoryFfi;
    sossoldiDatabase = SossoldiDatabase(dbName: 'transactions_repo_test.db');
    db = await sossoldiDatabase.database;
    repository = TransactionsRepository(database: sossoldiDatabase);
  });

  setUp(() async => await sossoldiDatabase.clearDatabase());

  tearDownAll(() => sossoldiDatabase.close());

  Future<int> insertCategory(String name, {bool deleted = false}) => db.insert(
    categoryTransactionTable,
    CategoryTransaction(
      name: name,
      type: CategoryTransactionType.expense,
      symbol: 'question_mark',
      color: 0,
      order: 0,
      createdAt: DateTime(2026),
    ).toJson(delete: deleted),
  );

  Future<void> insertTransaction(
    String note,
    int idCategory,
    DateTime date, {
    TransactionType type = TransactionType.expense,
  }) => repository.insert(
    Transaction(
      date: date,
      amount: 10,
      type: type,
      note: note,
      idBankAccount: 1,
      idCategory: idCategory,
      recurring: false,
    ),
  );

  group('getLastCategoryByLabel', () {
    test('returns the category of the most recent matching label', () async {
      final food = await insertCategory('Food');
      final leisure = await insertCategory('Leisure');
      await insertTransaction('Coffee', food, DateTime(2026, 1, 1));
      await insertTransaction('Coffee', leisure, DateTime(2026, 2, 1));
      await insertTransaction('Pizza', food, DateTime(2026, 3, 1));

      final category = await repository.getLastCategoryByLabel(
        'Coffee',
        TransactionType.expense,
      );

      expect(category?.id, leisure);
      expect(category?.name, 'Leisure');
    });

    test('ignores case and surrounding whitespace', () async {
      final food = await insertCategory('Food');
      await insertTransaction('Coffee', food, DateTime(2026, 1, 1));

      final category = await repository.getLastCategoryByLabel(
        '  coFFee ',
        TransactionType.expense,
      );

      expect(category?.id, food);
    });

    test('only matches transactions of the same type', () async {
      final food = await insertCategory('Food');
      await insertTransaction(
        'Coffee',
        food,
        DateTime(2026, 1, 1),
        type: TransactionType.income,
      );

      expect(
        await repository.getLastCategoryByLabel(
          'Coffee',
          TransactionType.expense,
        ),
        isNull,
      );
    });

    test('skips deleted categories and unknown labels', () async {
      final food = await insertCategory('Food');
      final deleted = await insertCategory('Old', deleted: true);
      await insertTransaction('Coffee', food, DateTime(2026, 1, 1));
      await insertTransaction('Coffee', deleted, DateTime(2026, 2, 1));

      expect(
        (await repository.getLastCategoryByLabel(
          'Coffee',
          TransactionType.expense,
        ))?.id,
        food,
      );
      expect(
        await repository.getLastCategoryByLabel('Tea', TransactionType.expense),
        isNull,
      );
    });
  });

  test('liquidity history reflects transfers and included accounts', () async {
    Future<int> insertAccount({
      required String name,
      num startingValue = 0,
      bool countNetWorth = true,
      bool active = true,
      bool deleted = false,
    }) => db.insert(bankAccountTable, {
      ...BankAccount(
        name: name,
        symbol: 'payments',
        color: 0,
        startingValue: startingValue,
        active: active,
        countNetWorth: countNetWorth,
        mainAccount: false,
        order: 0,
      ).toJson(),
      if (deleted) BankAccountFields.deletedAt: '2025-01-01',
    });

    final included = await insertAccount(name: 'Main', startingValue: 1000);
    final inactive = await insertAccount(
      name: 'Inactive',
      startingValue: 150,
      active: false,
    );
    final excluded = await insertAccount(
      name: 'Excluded',
      countNetWorth: false,
    );
    final deleted = await insertAccount(
      name: 'Deleted',
      startingValue: 500,
      deleted: true,
    );

    Future<Transaction> record(
      int day,
      num amount,
      TransactionType type,
      int account, {
      int? destination,
    }) => repository.insert(
      Transaction(
        date: DateTime(2025, 1, day),
        amount: amount,
        type: type,
        idBankAccount: account,
        idBankAccountTransfer: destination,
        recurring: false,
      ),
    );

    await record(0, 100, TransactionType.income, included);
    await record(
      2,
      200,
      TransactionType.transfer,
      included,
      destination: excluded,
    );
    await record(
      3,
      30,
      TransactionType.transfer,
      excluded,
      destination: included,
    );
    await record(
      4,
      50,
      TransactionType.transfer,
      included,
      destination: inactive,
    );
    await record(5, 100, TransactionType.income, included);
    await record(6, 10, TransactionType.expense, inactive);
    await record(7, 40, TransactionType.expense, excluded);
    await record(
      8,
      25,
      TransactionType.transfer,
      deleted,
      destination: included,
    );
    // This later transfer must be removed when reconstructing the earlier range.
    await record(
      9,
      5,
      TransactionType.transfer,
      included,
      destination: deleted,
    );

    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(sossoldiDatabase),
        sharedPrefProvider.overrideWithValue(
          await SharedPreferences.getInstance(),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.read(filterDateStartProvider.notifier).setDate(DateTime(2025, 1));
    container
        .read(filterDateEndProvider.notifier)
        .setDate(DateTime(2025, 1, 8));

    final historical = await container.read(liquiditySeriesProvider.future);

    expect(historical.startBalance, 1250);
    expect(historical.endBalance, 1195);
    expect(
      {for (final spot in historical.spots) spot.x.toInt(): spot.y},
      {0: 1250, 1: 1050, 2: 1080, 3: 1080, 4: 1180, 5: 1170, 7: 1195},
    );

    container
        .read(filterDateEndProvider.notifier)
        .setDate(DateTime(2025, 1, 9));
    final fullRange = await container.read(liquiditySeriesProvider.future);
    expect(fullRange.endBalance, 1190);
  });
}
