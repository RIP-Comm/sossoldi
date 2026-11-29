import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sossoldi/services/backup/money_manager_converter.dart';

const List<String> englishHeader = [
  'Date',
  'Account',
  'Category',
  'Subcategory',
  'Note',
  'EUR',
  'Income/Expense',
  'Tag',
  'Description',
  'Amount',
  'Currency',
  'Account',
];

List<String> createRow(
  String date,
  String account,
  String category,
  String type,
  String amount, {
  String subcategory = '',
  String note = '',
  String description = '',
}) {
  return [
    date,
    account,
    category,
    subcategory,
    note,
    amount,
    type,
    '',
    description,
    amount,
    'EUR',
    amount,
  ];
}

Map<String, dynamic> findByName(List<Map<String, Object?>> list, String name) {
  for (Map<String, Object?> row in list) {
    if (row['name'] == name) {
      return row;
    }
  }
  throw StateError('$name not found');
}

Map<String, dynamic> findByAmount(
  List<Map<String, Object?>> list,
  double amount,
) {
  for (Map<String, Object?> row in list) {
    if (row['amount'] == amount) {
      return row;
    }
  }
  throw StateError('No transaction of $amount');
}

void main() {
  DateTime now = DateTime(2026, 11, 13, 10, 0);

  // Money Manager exports the newest transactions first
  List<List<String>> rows = [
    englishHeader,
    createRow('46339.5', 'Cash', 'Altro', 'Income', '3.8'),
    createRow('46339.25', 'Cash', 'Debt', 'Transfer-Out', '90'),
    createRow('46339.25', 'Debt', 'Cash', 'Transfer-In', '90'),
    createRow(
      '46338.75',
      'Bank 💳',
      '🍜 Food',
      'Expense',
      '15',
      subcategory: 'Lunch',
    ),
    createRow('46338.5', 'Bank 💳', '🍜 Food', 'Expense', '7.5'),
    createRow('46338', 'Bank 💳', 'Altro', 'Expense', '2', note: 'Laundry'),
    createRow(
      '46337',
      'Bank 💳',
      'Modified Bal.',
      'Income',
      '100',
      note: 'Difference',
      description: 'opening balance\n',
    ),
    createRow('', 'Bank 💳', 'Altro', 'Expense', '1'),
  ];

  late MoneyManagerImportData data;

  setUp(() {
    data = MoneyManagerConverter.convert(rows, now: now);
  });

  test('accounts are named without emoji, most used first', () {
    List<Object?> names = [];
    List<Object?> mainAccounts = [];
    for (Map<String, Object?> account in data.accounts) {
      names.add(account['name']);
      mainAccounts.add(account['mainAccount']);
    }

    expect(names, ['Bank', 'Cash', 'Debt']);
    expect(mainAccounts, [1, 0, 0]);
    expect(data.accounts.first['createdAt'], now.toIso8601String());
  });

  test('categories keep the hierarchy and take the type from usage', () {
    Map<String, dynamic> altro = findByName(data.categories, 'Altro');
    Map<String, dynamic> food = findByName(data.categories, 'Food');
    Map<String, dynamic> lunch = findByName(data.categories, 'Lunch');
    Map<String, dynamic> adjustment = findByName(
      data.categories,
      MoneyManagerConverter.balanceAdjustmentLabel,
    );

    expect(altro['type'], 'BOTH');
    expect(food['type'], 'OUT');
    expect(adjustment['type'], 'IN');
    expect(lunch['parent'], food['id']);
    expect(lunch['color'], food['color']);
    expect(data.categories.length, 4);
  });

  test('transactions are sorted by date and linked to the right rows', () {
    List<Map<String, Object?>> transactions = data.transactions;

    // The row without date and the Transfer-In copy are skipped
    expect(transactions.length, 6);
    expect(data.skippedRows, 2);
    expect(transactions.first['date'], '2026-11-11T00:00:00.000');
    for (int i = 1; i < transactions.length; i++) {
      String previous = transactions[i - 1]['date'] as String;
      String current = transactions[i]['date'] as String;
      expect(previous.compareTo(current) <= 0, true);
    }

    Map<String, dynamic> lunch = findByName(data.categories, 'Lunch');
    Map<String, dynamic> lunchTransaction = findByAmount(transactions, 15.0);
    expect(lunchTransaction['idCategory'], lunch['id']);
    expect(lunchTransaction['type'], 'OUT');

    Map<String, dynamic> transfer = findByAmount(transactions, 90.0);
    expect(transfer['type'], 'TRSF');
    expect(transfer['idCategory'], null);
    expect(transfer['idBankAccount'], findByName(data.accounts, 'Cash')['id']);
    expect(
      transfer['idBankAccountTransfer'],
      findByName(data.accounts, 'Debt')['id'],
    );
  });

  test('generated notes are dropped and the description is kept', () {
    List<Map<String, Object?>> transactions = data.transactions;

    expect(findByAmount(transactions, 100.0)['note'], 'opening balance');
    expect(findByAmount(transactions, 2.0)['note'], 'Laundry');
    expect(findByAmount(transactions, 7.5)['note'], null);
  });

  test('Excel dates keep the milliseconds', () {
    MoneyManagerImportData result = MoneyManagerConverter.convert([
      englishHeader,
      createRow('46339.45503853009', 'Cash', 'Altro', 'Income', '1'),
    ]);

    expect(result.transactions.single['date'], '2026-11-13T10:55:15.329');
  });

  test('CSV dates written as text are accepted', () {
    List<String> row = createRow(
      '11/13/2026 10:55:15',
      'Cash',
      'Altro',
      'Income',
      '1',
    );
    String csv = '${englishHeader.join(',')}\n${row.join(',')}\n';

    MoneyManagerImportData result = MoneyManagerConverter.convert(
      MoneyManagerReader.readCsv(csv),
    );

    expect(result.transactions.single['date'], '2026-11-13T10:55:15.000');
  });

  test('a file without the Money Manager columns is rejected', () {
    expect(
      () => MoneyManagerConverter.convert([
        ['table_name', 'id', 'name'],
      ]),
      throwsA(isA<MoneyManagerFormatException>()),
    );
  });

  // Values taken from real exports made with the app in each language
  Map<String, List<String>> languages = {
    'Italian': [
      'Giorno',
      'Guadagno',
      'Spesa',
      'Trasferimento uscita',
      'Modifica Saldo',
    ],
    'Spanish': [
      'Fecha',
      'Ingreso',
      'Gasto',
      'Dinero gastado',
      'Modificar saldo',
    ],
    'French': ['Date', 'Revenu', 'Dépense', 'Sorties', 'Changement de restant'],
    'Portuguese': [
      'Dia',
      'Receita',
      'Despesa',
      'Transferência para fora',
      'Modificar Saldo',
    ],
    'Russian': ['Дата', 'Доход', 'Расход', 'Снятие', 'Изменение остатка'],
    'German': [
      'Datum',
      'Einkommen',
      'Ausgabe',
      'Ausgehender Transfer',
      'Bestand ändern',
    ],
  };

  for (String language in languages.keys) {
    test('$language export gives the same result as the English one', () {
      List<String> words = languages[language]!;
      List<String> header = List<String>.from(englishHeader);
      header[0] = words[0];
      header[6] = '${words[1]}/${words[2]}';

      List<List<String>> english = [
        englishHeader,
        createRow('46339.5', 'Cash', 'Salary', 'Income', '1000'),
        createRow('46339.4', 'Cash', 'Food', 'Expense', '15'),
        createRow('46339.3', 'Cash', 'Bank', 'Transfer-Out', '50'),
        createRow('46339.2', 'Bank', 'Modified Bal.', 'Income', '200'),
      ];
      List<List<String>> translated = [
        header,
        createRow('46339.5', 'Cash', 'Salary', words[1], '1000'),
        createRow('46339.4', 'Cash', 'Food', words[2], '15'),
        createRow('46339.3', 'Cash', 'Bank', words[3], '50'),
        createRow('46339.2', 'Bank', words[4], words[1], '200'),
      ];

      MoneyManagerImportData expected = MoneyManagerConverter.convert(
        english,
        now: now,
      );
      MoneyManagerImportData result = MoneyManagerConverter.convert(
        translated,
        now: now,
      );

      expect(result.accounts, expected.accounts);
      expect(result.categories, expected.categories);
      expect(result.transactions, expected.transactions);
    });
  }

  test('an unknown transaction type stops the import', () {
    List<List<String>> unknown = [
      englishHeader,
      createRow('46339.5', 'Cash', 'Food', 'Bonifico', '10'),
    ];

    expect(
      () => MoneyManagerConverter.convert(unknown),
      throwsA(
        isA<MoneyManagerFormatException>().having(
          (e) => e.message,
          'message',
          contains('"Bonifico"'),
        ),
      ),
    );
  });

  test('reads .xlsx with shared strings and numeric cells', () {
    Uint8List xlsx = buildXlsx([
      ['Date', 'Account', 'Note'],
      [46339.5, '🍜 Cibo', 'Caffè'],
    ]);

    expect(MoneyManagerReader.readXlsx(xlsx), [
      ['Date', 'Account', 'Note'],
      ['46339.5', '🍜 Cibo', 'Caffè'],
    ]);
  });

  test('a file that is not an .xlsx is rejected', () {
    expect(
      () => MoneyManagerReader.readXlsx(Uint8List.fromList([1, 2, 3])),
      throwsA(isA<MoneyManagerFormatException>()),
    );
  });
}

// Smallest .xlsx the reader accepts: text in sharedStrings.xml, numbers inline
Uint8List buildXlsx(List<List<Object>> rows) {
  List<String> strings = [];
  StringBuffer sheetRows = StringBuffer();

  for (int r = 0; r < rows.length; r++) {
    sheetRows.write('<row r="${r + 1}">');
    for (int c = 0; c < rows[r].length; c++) {
      Object value = rows[r][c];
      String ref = '${String.fromCharCode(0x41 + c)}${r + 1}';
      if (value is num) {
        sheetRows.write('<c r="$ref"><v>$value</v></c>');
      } else {
        strings.add(value as String);
        sheetRows.write('<c r="$ref" t="s"><v>${strings.length - 1}</v></c>');
      }
    }
    sheetRows.write('</row>');
  }

  String namespace =
      'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  String sheet =
      '<worksheet xmlns="$namespace"><sheetData>$sheetRows'
      '</sheetData></worksheet>';
  String sharedStrings = '<sst xmlns="$namespace">';
  for (String text in strings) {
    sharedStrings += '<si><t>$text</t></si>';
  }
  sharedStrings += '</sst>';

  Archive archive = Archive();
  archive.add(
    ArchiveFile.bytes('xl/worksheets/sheet1.xml', utf8.encode(sheet)),
  );
  archive.add(
    ArchiveFile.bytes('xl/sharedStrings.xml', utf8.encode(sharedStrings)),
  );
  return ZipEncoder().encodeBytes(archive);
}
