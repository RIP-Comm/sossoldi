import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sossoldi/l10n/app_localizations.dart';
import 'package:sossoldi/model/bank_account.dart';
import 'package:sossoldi/model/category_transaction.dart';
import 'package:sossoldi/model/transaction.dart';
import 'package:sossoldi/pages/transactions/create_transaction/widgets/amount_widget.dart';
import 'package:sossoldi/pages/transactions/create_transaction/widgets/details_list_tile.dart';
import 'package:sossoldi/pages/transactions/create_transaction/widgets/label_list_tile.dart';
import 'package:sossoldi/pages/transactions/create_transaction/widgets/recurrence_list_tile.dart';
import 'package:sossoldi/providers/accounts_provider.dart';
import 'package:sossoldi/providers/categories_provider.dart';
import 'package:sossoldi/providers/settings_provider.dart';
import 'package:sossoldi/providers/transactions_provider.dart';
import 'package:sossoldi/routes/routes.dart';
import 'package:sossoldi/services/database/repositories/transactions_repository.dart';
import 'package:sossoldi/services/database/sossoldi_database.dart';
import 'package:sossoldi/ui/widgets/transactions_list.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactory, databaseFactoryFfiNoIsolate, sqfliteFfiInit;

void main() {
  late SossoldiDatabase sossoldiDatabase;
  late SharedPreferences sharedPreferences;
  late int groceriesId;

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    sossoldiDatabase = SossoldiDatabase(dbName: 'edit_reconciliation_test.db');
    SharedPreferences.setMockInitialValues({});
    sharedPreferences = await SharedPreferences.getInstance();
  });

  setUp(() async {
    final db = await sossoldiDatabase.database;
    await sossoldiDatabase.clearDatabase();
    final accountId = await db.insert(
      bankAccountTable,
      const BankAccount(
        name: 'Cash',
        symbol: 'payments',
        color: 0,
        startingValue: 0,
        active: true,
        countNetWorth: true,
        mainAccount: true,
        order: 0,
      ).toJson(),
    );
    groceriesId = await db.insert(
      categoryTransactionTable,
      const CategoryTransaction(
        name: 'Groceries',
        type: CategoryTransactionType.expense,
        symbol: 'question_mark',
        color: 0,
        order: 0,
      ).toJson(),
    );
    // The user is free to use the same description
    for (final note in ['Supermarket', 'Reconciliation']) {
      await TransactionsRepository(database: sossoldiDatabase).insert(
        Transaction(
          date: DateTime.now(),
          amount: 10,
          type: TransactionType.expense,
          note: note,
          idBankAccount: accountId,
          idCategory: groceriesId,
          recurring: false,
        ),
      );
    }
  });

  tearDownAll(() => sossoldiDatabase.close());

  /// Shows the transactions of an account whose balance has been reconciled
  /// from -20 to 30.
  Future<ProviderContainer> pumpTransactions(WidgetTester tester) async {
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(sossoldiDatabase),
        sharedPrefProvider.overrideWithValue(sharedPreferences),
      ],
    );
    addTearDown(container.dispose);
    await container.read(categoriesProvider.future);
    final accounts = await container.read(accountsProvider.future);
    container
        .read(selectedAccountProvider.notifier)
        .setAccount(accounts.single);
    await container.read(accountsProvider.notifier).updateAccount(balance: 30);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          onGenerateRoute: makeRoute,
          home: Scaffold(
            body: Consumer(
              builder: (_, ref, _) => TransactionsList(
                transactions: ref.watch(transactionsProvider).value ?? [],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Future<Map<String, Object?>> readReconciliation() async {
    final db = await sossoldiDatabase.database;
    final rows = await db.query(
      transactionTable,
      where: '${TransactionFields.amount} != 10',
    );
    return Map.of(rows.single)..remove(TransactionFields.updatedAt);
  }

  Future<void> open(WidgetTester tester, String amount) async {
    await tester.tap(
      find.ancestor(
        of: find.text(amount),
        matching: find.byType(TransactionTile),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> update(WidgetTester tester) async {
    await tester.tap(find.text('UPDATE TRANSACTION'));
    await tester.pumpAndSettle();
    expect(find.byType(TransactionsList), findsOneWidget);
  }

  testWidgets('GIVEN a reconciliation '
      'WHEN it is opened '
      'THEN it can be deleted but not turned into another transaction', (
    WidgetTester tester,
  ) async {
    final container = await pumpTransactions(tester);
    await open(tester, '50.00');

    expect(find.text('Reconciliation'), findsOneWidget);
    expect(find.text('Cash'), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsOneWidget);
    expect(find.byIcon(Icons.copy), findsNothing);
    expect(find.byType(LabelListTile), findsNothing);
    expect(find.byType(DetailsListTile), findsNothing);
    expect(find.byType(RecurrenceListTile), findsNothing);

    await tester.tap(find.text('Transfer'));
    await tester.pumpAndSettle();
    expect(
      container.read(selectedTransactionTypeProvider),
      TransactionType.income,
    );
  });

  testWidgets('GIVEN another transaction opened before a reconciliation '
      'WHEN the reconciliation is updated '
      'THEN only its amount can change', (WidgetTester tester) async {
    await pumpTransactions(tester);
    final before = await readReconciliation();
    expect(before[TransactionFields.type], TransactionType.income.code);
    expect(before[TransactionFields.idCategory], isNull);

    await tester.tap(find.text('Supermarket'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    await open(tester, '50.00');
    await update(tester);
    expect(await readReconciliation(), before);

    await open(tester, '50.00');
    await tester.enterText(
      find.descendant(
        of: find.byType(AmountWidget),
        matching: find.byType(TextField),
      ),
      '35',
    );
    await tester.pumpAndSettle();
    await update(tester);
    expect(await readReconciliation(), {
      ...before,
      TransactionFields.amount: 35.0,
    });
  });

  testWidgets('GIVEN a user transaction described as "Reconciliation" '
      'WHEN it is opened '
      'THEN it is still editable', (WidgetTester tester) async {
    await pumpTransactions(tester);
    await tester.tap(
      find.descendant(
        of: find.ancestor(
          of: find.text('Groceries'),
          matching: find.byType(TransactionTile),
        ),
        matching: find.text('Reconciliation'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.copy), findsOneWidget);
    expect(find.byType(LabelListTile), findsOneWidget);
    expect(find.byType(DetailsListTile), findsNWidgets(3));
    expect(find.byType(RecurrenceListTile), findsOneWidget);
  });
}
