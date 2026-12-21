import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../model/bank_account.dart';
import '../../../model/recurring_transaction.dart';
import '../../../model/transaction.dart';
import '../../../model/category_transaction.dart';
import '../sossoldi_database.dart';

part 'transactions_repository.g.dart';

@riverpod
TransactionsRepository transactionsRepository(Ref ref) {
  return TransactionsRepository(database: ref.watch(databaseProvider));
}

class TransactionsRepository {
  TransactionsRepository({required SossoldiDatabase database})
    : _sossoldiDB = database;

  final SossoldiDatabase _sossoldiDB;

  Future<Transaction> insert(Transaction item) async {
    final db = await _sossoldiDB.database;
    final id = await db.insert(transactionTable, item.toJson());
    return item.copy(id: id);
  }

  Future<Transaction> selectById(int id) async {
    final db = await _sossoldiDB.database;

    final maps = await db.rawQuery(
      '''
      SELECT t.*,
        c.${CategoryTransactionFields.name} as ${TransactionFields.categoryName},
        c.${CategoryTransactionFields.color} as ${TransactionFields.categoryColor},
        c.${CategoryTransactionFields.symbol} as ${TransactionFields.categorySymbol},
        b1.${BankAccountFields.name} as ${TransactionFields.bankAccountName},
        b2.${BankAccountFields.name} as ${TransactionFields.bankAccountTransferName}
      FROM
        '$transactionTable' as t
      LEFT JOIN
        $categoryTransactionTable as c ON t.${TransactionFields.idCategory} = c.${CategoryTransactionFields.id}
      LEFT JOIN
        $bankAccountTable as b1 ON t.${TransactionFields.idBankAccount} = b1.${BankAccountFields.id}
      LEFT JOIN
        $bankAccountTable as b2 ON t.${TransactionFields.idBankAccountTransfer} = b2.${BankAccountFields.id}
      WHERE
        t.${TransactionFields.id} = ?
    ''',
      [id],
    );

    if (maps.isNotEmpty) {
      return Transaction.fromJson(maps.first);
    } else {
      throw Exception('ID $id not found');
    }
  }

  Future<List<Transaction>> selectAll({
    int? type,
    DateTime? date,
    DateTime? dateRangeStart,
    DateTime? dateRangeEnd,
    int? limit,
    List<String>? transactionType,
    String? label,
    Map<int, bool>? bankAccounts,
  }) async {
    final db = await _sossoldiDB.database;

    String? where = type != null
        ? '${TransactionFields.type} = $type'
        : null; // filter type
    if (date != null) {
      where =
          "${where != null ? '$where and ' : ''}strftime('%Y-%m-%d', ${TransactionFields.date}) >= '${date.toString().substring(0, 10)}' and ${TransactionFields.date} <= '${date.toIso8601String().substring(0, 10)}'";
    } else if (dateRangeStart != null && dateRangeEnd != null) {
      where =
          "${where != null ? '$where and ' : ''}strftime('%Y-%m-%d', ${TransactionFields.date}) BETWEEN '${dateRangeStart.toString().substring(0, 10)}' and '${dateRangeEnd.toIso8601String().substring(0, 10)}'";
    }

    final List<Object?> whereArgs = [];

    if (label != null && label.isNotEmpty) {
      where = "${where != null ? '$where and ' : ''}t.note LIKE ? ";
      whereArgs.add('%$label%');
    }

    if (transactionType != null && transactionType.isNotEmpty) {
      final transactionTypeList = transactionType.map((e) => "'$e'").toList();
      where =
          "${where != null ? '$where and ' : ''}t.type IN (${transactionTypeList.join(',')}) ";
    }

    if (bankAccounts != null &&
        !bankAccounts.entries.every((element) => element.value == false)) {
      final bankAccountIds = bankAccounts.entries
          .where((bankAccount) => bankAccount.value)
          .map((e) => "'${e.key}'");
      where =
          "${where != null ? '$where and ' : ''}t.${TransactionFields.idBankAccount} IN (${bankAccountIds.join(',')}) ";
    }

    final orderByDESC = '${TransactionFields.date} DESC';

    final result = await db.rawQuery(
      'SELECT t.*, c.${CategoryTransactionFields.name} as ${TransactionFields.categoryName}, c.${CategoryTransactionFields.color} as ${TransactionFields.categoryColor}, c.${CategoryTransactionFields.symbol} as ${TransactionFields.categorySymbol}, c.${CategoryTransactionFields.parent} as ${TransactionFields.categoryParent}, b1.${BankAccountFields.name} as ${TransactionFields.bankAccountName}, b2.${BankAccountFields.name} as ${TransactionFields.bankAccountTransferName} FROM "$transactionTable" as t LEFT JOIN $categoryTransactionTable as c ON t.${TransactionFields.idCategory} = c.${CategoryTransactionFields.id} LEFT JOIN $bankAccountTable as b1 ON t.${TransactionFields.idBankAccount} = b1.${BankAccountFields.id} LEFT JOIN $bankAccountTable as b2 ON t.${TransactionFields.idBankAccountTransfer} = b2.${BankAccountFields.id} ${where != null ? "WHERE $where" : ""} ORDER BY $orderByDESC ${limit != null ? "LIMIT $limit" : ""}',
      whereArgs,
    );

    return result.map((json) => Transaction.fromJson(json)).toList();
  }

  Future<List<Transaction>> getRecurrenceTransactionsById({int? id}) async {
    final db = await _sossoldiDB.database;

    final result = await db.query(
      transactionTable,
      where: '${TransactionFields.idRecurringTransaction} = ?',
      whereArgs: [id],
      orderBy: '${TransactionFields.date} DESC',
    );

    return result.map((json) => Transaction.fromJson(json)).toList();
  }

  Future<int> countAll() async {
    final db = await _sossoldiDB.database;

    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM "$transactionTable"',
    );

    return result.first['count'] != null
        ? int.parse(result.first['count'].toString())
        : 0;
  }

  Future<List<String>> getAllLabels({String? label}) async {
    final db = await _sossoldiDB.database;

    String where = "t.note IS NOT NULL ";
    final List<Object?> whereArgs = [];
    final orderByDESC = '${TransactionFields.date} DESC';

    if (label != null) {
      where = "$where and t.note LIKE ? ";
      whereArgs.add('%$label%');
    }

    final result = await db.rawQuery(
      'SELECT DISTINCT LOWER(t.note) as note FROM "$transactionTable" as t LEFT JOIN $bankAccountTable as b1 ON t.${TransactionFields.idBankAccount} = b1.${BankAccountFields.id} LEFT JOIN $bankAccountTable as b2 ON t.${TransactionFields.idBankAccountTransfer} = b2.${BankAccountFields.id} WHERE $where ORDER BY $orderByDESC',
      whereArgs,
    );

    return (result).map((x) => x["note"] as String).toList();
  }

  Future<CategoryTransaction?> getLastCategoryByLabel(
    String label,
    TransactionType type,
  ) async {
    final db = await _sossoldiDB.database;

    final result = await db.rawQuery(
      '''
      SELECT c.*
      FROM "$transactionTable" as t
      INNER JOIN $categoryTransactionTable as c ON t.${TransactionFields.idCategory} = c.${CategoryTransactionFields.id}
      WHERE LOWER(TRIM(t.${TransactionFields.note})) = LOWER(TRIM(?))
        AND t.${TransactionFields.type} = ?
        AND c.${CategoryTransactionFields.deletedAt} IS NULL
      ORDER BY t.${TransactionFields.date} DESC, t.${TransactionFields.id} DESC
      LIMIT 1
    ''',
      [label, type.code],
    );

    return result.isNotEmpty
        ? CategoryTransaction.fromJson(result.first)
        : null;
  }

  Future<List> currentMonthDailyTransactions({
    int? accountId,
    DateTime? clock,
  }) async {
    final today = clock ?? DateTime.now();
    final currentMonth = today.month;
    final currentYear = today.year;

    final beginningCurrentMonth = DateTime(currentYear, currentMonth, 1);
    final beginningNextMonth = DateTime(currentYear, currentMonth + 1, 1);

    return _transactionByFrequencyAndPeriod(
      accountId: accountId,
      recurrence: Recurrence.daily,
      dateRangeStart: beginningCurrentMonth,
      dateRangeEnd: beginningNextMonth,
    );
  }

  Future<List> lastMonthDailyTransactions({DateTime? clock}) async {
    final today = clock ?? DateTime.now();
    final currentMonth = today.month;
    final currentYear = today.year;

    final beginningCurrentMonth = DateTime(currentYear, currentMonth, 1);
    final beginningLastMonth = DateTime(currentYear, currentMonth - 1, 1);

    return _transactionByFrequencyAndPeriod(
      recurrence: Recurrence.daily,
      dateRangeStart: beginningLastMonth,
      dateRangeEnd: beginningCurrentMonth,
    );
  }

  Future<List> currentYearMontlyTransactions({DateTime? clock}) async {
    final today = clock ?? DateTime.now();
    final currentYear = today.year;

    final beginningCurrentYear = DateTime(currentYear, 1, 1);
    final beginningNextMonth = DateTime(currentYear + 1, 1, 1);

    return _transactionByFrequencyAndPeriod(
      recurrence: Recurrence.monthly,
      dateRangeStart: beginningCurrentYear,
      dateRangeEnd: beginningNextMonth,
    );
  }

  /// Daily inflows and outflows for the same accounts included in the
  /// current net worth (including inactive accounts, excluding deleted ones).
  /// A transfer only affects liquidity on the side that belongs to net worth.
  Future<List<Map<String, Object?>>> dailyTotalsFrom(DateTime start) async {
    final db = await _sossoldiDB.database;
    // Calculate how much money enters and leaves net-worth accounts each day.
    // Count each side of a transfer only if its account is included, so a
    // transfer between two included accounts has no effect on liquidity.
    // Include all movements since the start date so the chart can reconstruct
    // historical balances by working backwards from the current net worth.
    return db.rawQuery(
      '''
      WITH net_worth_accounts AS (
        SELECT ${BankAccountFields.id} AS id
        FROM $bankAccountTable
        WHERE ${BankAccountFields.countNetWorth} = 1
          AND ${BankAccountFields.deletedAt} IS NULL
      ),
      transactions_in_period AS (
        SELECT
          strftime('%Y-%m-%d', t.${TransactionFields.date}) AS day,
          t.${TransactionFields.type} AS type,
          t.${TransactionFields.amount} AS amount,
          source.id IS NOT NULL AS source_in_net_worth,
          destination.id IS NOT NULL AS destination_in_net_worth
        FROM "$transactionTable" t
        LEFT JOIN net_worth_accounts source
          ON t.${TransactionFields.idBankAccount} = source.id
        LEFT JOIN net_worth_accounts destination
          ON t.${TransactionFields.idBankAccountTransfer} = destination.id
        WHERE strftime('%Y-%m-%d', t.${TransactionFields.date}) >= ?
      )
      SELECT
        day,
        SUM(CASE
          WHEN type = 'IN' AND source_in_net_worth THEN amount
          WHEN type = 'TRSF' AND destination_in_net_worth THEN amount
          ELSE 0
        END) AS income,
        SUM(CASE
          WHEN type = 'OUT' AND source_in_net_worth THEN amount
          WHEN type = 'TRSF' AND source_in_net_worth THEN amount
          ELSE 0
        END) AS expense
      FROM transactions_in_period
      WHERE source_in_net_worth
        OR (type = 'TRSF' AND destination_in_net_worth)
      GROUP BY day
      ORDER BY day
      ''',
      [start.toIso8601String().substring(0, 10)],
    );
  }

  Future<List> _transactionByFrequencyAndPeriod({
    int? accountId,
    Recurrence recurrence = Recurrence.daily,
    DateTime? dateRangeStart,
    DateTime? dateRangeEnd,
  }) async {
    final db = await _sossoldiDB.database;

    //TODO: validate parameters

    var freqencyString = "";
    var frequencyDateParser = "";
    switch (recurrence) {
      case Recurrence.daily:
        freqencyString = "day";
        frequencyDateParser = "%Y-%m-%d";
        break;
      case Recurrence.monthly:
        freqencyString = "month";
        frequencyDateParser = "%Y-%m";
        break;
      default:
        throw ArgumentError("Query not implemented for frequency $recurrence");
    }

    final accountFilter = accountId != null
        ? "${TransactionFields.idBankAccount} = $accountId"
        : "";
    //var periodDateFormatter = "";
    final periodFilterStart = dateRangeStart != null
        ? "strftime('%Y-%m-%d', ${TransactionFields.date}) >= '${dateRangeStart.toString().substring(0, 10)}'"
        : "";
    final periodFilterEnd = dateRangeEnd != null
        ? "strftime('%Y-%m-%d', ${TransactionFields.date}) < '${dateRangeEnd.toString().substring(0, 10)}'"
        : "";
    final filters = [periodFilterStart, periodFilterEnd, accountFilter];
    final sqlFilters = filters.where((filter) => filter != "").join(" AND ");

    final result = await db.rawQuery('''
      SELECT
        strftime('$frequencyDateParser', t.${TransactionFields.date}) as $freqencyString,
        SUM(CASE WHEN t.${TransactionFields.type} = 'IN' THEN t.${TransactionFields.amount} ELSE 0 END) as income,
        SUM(CASE WHEN t.${TransactionFields.type} = 'OUT' THEN t.${TransactionFields.amount} ELSE 0 END) as expense
      FROM "$transactionTable" t
      JOIN $bankAccountTable b ON t.${TransactionFields.idBankAccount} = b.${BankAccountFields.id}
      WHERE $sqlFilters AND b.${BankAccountFields.countNetWorth} = 1 AND b.${BankAccountFields.active} = 1
      GROUP BY $freqencyString
    ''');

    return result;
  }

  Future<int> updateItem(Transaction item) async {
    final db = await _sossoldiDB.database;

    // You can use `rawUpdate` to write the query in SQL
    return db.update(
      transactionTable,
      item.toJson(update: true),
      where: '${TransactionFields.id} = ?',
      whereArgs: [item.id],
    );
  }

  Future<int> deleteById(int id) async {
    final db = await _sossoldiDB.database;

    return await db.delete(
      transactionTable,
      where: '${TransactionFields.id} = ?',
      whereArgs: [id],
    );
  }
}
