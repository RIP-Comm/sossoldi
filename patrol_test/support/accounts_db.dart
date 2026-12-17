import 'package:flutter_test/flutter_test.dart';
import 'package:sossoldi/model/bank_account.dart';

import 'app_db.dart';

/// The account table is empty, soft-deleted rows included.
Future<void> expectNoAccountInDb() async {
  final rows = await AppDb.allRows(bankAccountTable);
  expect(
    rows,
    isEmpty,
    reason: 'Expected no account in the database, but it holds: $rows',
  );
}

/// The account table holds exactly one account, with these values. Reads all
/// rows, soft-deleted ones included, so an extra or a duplicate row fails too.
Future<void> expectOnlyAccountInDb({
  required String name,
  required num startingValue,
  required bool mainAccount,
}) async {
  final rows = await AppDb.allRows(bankAccountTable);

  final summary = [
    for (final row in rows)
      {
        for (final column in [
          BankAccountFields.name,
          BankAccountFields.startingValue,
          BankAccountFields.mainAccount,
          BankAccountFields.active,
          BankAccountFields.deletedAt,
        ])
          column: row[column],
      },
  ];

  expect(
    summary,
    [
      {
        BankAccountFields.name: name,
        BankAccountFields.startingValue: startingValue,
        BankAccountFields.mainAccount: mainAccount ? 1 : 0,
        BankAccountFields.active: 1,
        BankAccountFields.deletedAt: null,
      },
    ],
    reason:
        'Expected one account "$name" of $startingValue in the database, but '
        'it holds: $summary',
  );
}
