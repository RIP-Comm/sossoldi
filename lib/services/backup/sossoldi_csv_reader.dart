import 'dart:convert';

import 'package:csv/csv.dart';
import 'package:sqflite/sqflite.dart';

import '../../model/bank_account.dart';
import '../../model/bank_connection.dart';
import '../../model/budget.dart';
import '../../model/category_transaction.dart';
import '../../model/currency.dart';
import '../../model/recurring_transaction.dart';
import '../../model/transaction.dart';

enum CsvImportError {
  /// File vuoto o senza righe di dati.
  fileEmpty('CSV-FILE-EMPTY'),

  /// Manca la colonna table_name.
  headerTableMissing('CSV-HEADER-TABLE-MISSING'),

  /// Nome di colonna ripetuto.
  headerDuplicate('CSV-HEADER-DUPLICATE'),

  /// Numero di valori diverso dall'intestazione.
  rowLength('CSV-ROW-LENGTH'),

  /// Tabella inesistente.
  tableUnknown('CSV-TABLE-UNKNOWN'),

  /// Valore in una colonna che la tabella non ha.
  columnUnknown('CSV-COLUMN-UNKNOWN'),

  /// Manca un valore obbligatorio.
  valueMissing('CSV-VALUE-MISSING'),

  /// Non è un numero.
  numberInvalid('CSV-NUMBER-INVALID'),

  /// Non è un numero intero.
  integerInvalid('CSV-INTEGER-INVALID'),

  /// Valore diverso da 0 o 1.
  booleanInvalid('CSV-BOOLEAN-INVALID'),

  /// Data non valida.
  dateInvalid('CSV-DATE-INVALID'),

  /// Codice non ammesso (tipo, ricorrenza...).
  valueNotAllowed('CSV-VALUE-NOT-ALLOWED');

  const CsvImportError(this.code);

  final String code;
}

class CsvImportIssue {
  const CsvImportIssue(
    this.error,
    this.message, {
    this.row,
    this.table,
    this.column,
  });

  final CsvImportError error;
  final String message;
  final int? row;
  final String? table;
  final String? column;

  String get code => error.code;

  String get location => [
    if (row != null) 'Row $row${table != null ? ' ($table)' : ''}',
    if (row == null && table != null) 'Table "$table"',
    if (column != null) 'column "$column"',
  ].join(', ');

  @override
  String toString() =>
      '${location.isEmpty ? '' : '$location: '}$message [$code]';
}

class CsvImportException implements Exception {
  const CsvImportException(this.issues);

  final List<CsvImportIssue> issues;

  @override
  String toString() =>
      'The file was not imported, ${issues.length} '
      '${issues.length == 1 ? 'error' : 'errors'} found:\n'
      '${issues.join('\n')}';
}

class CsvImportRow {
  const CsvImportRow(this.row, this.values);

  final int row;
  final Map<String, Object?> values;
}

class SossoldiCsvReader {
  SossoldiCsvReader._(this._db);

  final DatabaseExecutor _db;
  final List<CsvImportIssue> _issues = [];
  final Map<String, Map<String, _Column>> _schemas = {};

  static const tableNameColumn = 'table_name';

  static String decode(List<int> bytes) {
    String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      text = latin1.decode(bytes);
    }
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    return text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  }

  static Future<Map<String, List<CsvImportRow>>> read(
    String content,
    DatabaseExecutor db,
  ) => SossoldiCsvReader._(db)._read(content);

  Future<Map<String, List<CsvImportRow>>> _read(String content) async {
    final rows = CsvToListConverter(
      fieldDelimiter: _delimiter(content),
      eol: '\n',
      shouldParseNumbers: false,
    ).convert(content).map((r) => [for (final c in r) c.toString()]).toList();

    if (rows.isEmpty || rows.first.every((c) => c.trim().isEmpty)) {
      _fail(CsvImportError.fileEmpty, 'The file is empty.');
    }
    final header = [for (final c in rows.first) c.trim()];
    final tableIndex = header.indexOf(tableNameColumn);
    if (tableIndex == -1) {
      _fail(
        CsvImportError.headerTableMissing,
        'The first row must contain the column names, including '
        '"$tableNameColumn". Use a file exported from Sossoldi as a model.',
      );
    }
    final seen = <String>{};
    for (final name in header) {
      if (name.isNotEmpty && !seen.add(name)) {
        _add(
          CsvImportError.headerDuplicate,
          'Column "$name" appears more than once in the first row.',
          row: 1,
        );
      }
    }
    _throwIfAny();

    final tables = await tableNames(_db);
    final data = <String, List<CsvImportRow>>{};
    final reportedColumns = <String>{};
    for (var i = 1; i < rows.length; i++) {
      final rowNumber = i + 1;
      final cells = rows[i];
      if (cells.every((c) => c.trim().isEmpty)) continue;

      if (cells.length < header.length ||
          cells.skip(header.length).any((c) => c.trim().isNotEmpty)) {
        _add(
          CsvImportError.rowLength,
          'The row has ${cells.length} values but the first row has '
          '${header.length} columns. Check for missing or extra separators.',
          row: rowNumber,
        );
        continue;
      }

      final table = cells[tableIndex].trim();
      if (!tables.contains(table)) {
        _add(
          CsvImportError.tableUnknown,
          table.isEmpty
              ? 'The "$tableNameColumn" value is empty.'
              : '"$table" is not a Sossoldi table. Valid tables: '
                    '${(tables.toList()..sort()).join(', ')}.',
          row: rowNumber,
        );
        continue;
      }

      final schema = await _schema(table);
      final raw = <String, String>{};
      for (var j = 0; j < header.length; j++) {
        if (j == tableIndex || header[j].isEmpty) continue;
        final value = cells[j];
        if (value.trim().isEmpty) continue;
        if (schema.containsKey(header[j])) {
          raw[header[j]] = value;
        } else if (reportedColumns.add('$table.${header[j]}')) {
          _add(
            CsvImportError.columnUnknown,
            'Table "$table" has no column "${header[j]}": leave it empty '
            'in the $table rows.',
            row: rowNumber,
            table: table,
            column: header[j],
          );
        }
      }

      final values = <String, Object?>{};
      for (final column in schema.values) {
        final value = raw[column.name];
        if (value == null) {
          if (column.required) {
            _add(
              CsvImportError.valueMissing,
              'A value is required.',
              row: rowNumber,
              table: table,
              column: column.name,
            );
          }
          continue;
        }
        final converted = _convert(table, column, value, rowNumber);
        if (converted != null) values[column.name] = converted;
      }
      data.putIfAbsent(table, () => []).add(CsvImportRow(rowNumber, values));
    }

    if (data.isEmpty && _issues.isEmpty) {
      _fail(CsvImportError.fileEmpty, 'The file contains no data rows.');
    }

    _throwIfAny();
    return data;
  }

  static final _dateFormat = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})'
    r'(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?'
    r'(?:Z|[+-]\d{2}:?\d{2})?)?$',
  );

  static final Map<String, Set<String>> _booleanColumns = {
    bankAccountTable: {
      BankAccountFields.active,
      BankAccountFields.mainAccount,
      BankAccountFields.countNetWorth,
    },
    transactionTable: {TransactionFields.recurring},
    budgetTable: {BudgetFields.active},
    currencyTable: {CurrencyFields.mainCurrency},
  };

  static final Map<String, Set<String>> _dateColumns = {
    bankAccountTable: {
      BankAccountFields.createdAt,
      BankAccountFields.updatedAt,
      BankAccountFields.deletedAt,
      BankAccountFields.lastSyncAt,
    },
    transactionTable: {
      TransactionFields.date,
      TransactionFields.createdAt,
      TransactionFields.updatedAt,
    },
    recurringTransactionTable: {
      RecurringTransactionFields.fromDate,
      RecurringTransactionFields.toDate,
      RecurringTransactionFields.lastInsertion,
      RecurringTransactionFields.createdAt,
      RecurringTransactionFields.updatedAt,
    },
    categoryTransactionTable: {
      CategoryTransactionFields.createdAt,
      CategoryTransactionFields.updatedAt,
      CategoryTransactionFields.deletedAt,
    },
    budgetTable: {BudgetFields.createdAt, BudgetFields.updatedAt},
    bankConnectionTable: {
      BankConnectionFields.validUntil,
      BankConnectionFields.pendingValidUntil,
      BankConnectionFields.createdAt,
      BankConnectionFields.updatedAt,
    },
  };

  static final Map<String, Map<String, List<String>>> _allowedValues = {
    transactionTable: {
      TransactionFields.type: [for (final t in TransactionType.values) t.code],
    },
    recurringTransactionTable: {
      RecurringTransactionFields.type: [
        for (final t in TransactionType.values) t.code,
      ],
      RecurringTransactionFields.recurrency: [
        for (final r in Recurrence.values) r.toJson(),
      ],
    },
    categoryTransactionTable: {
      CategoryTransactionFields.type: [
        for (final t in CategoryTransactionType.values) t.code,
      ],
    },
    bankConnectionTable: {
      BankConnectionFields.status: [
        for (final s in BankConnectionStatus.values) s.code,
      ],
    },
  };

  static final Map<String, Set<String>> _requiredColumns = {
    transactionTable: {TransactionFields.date},
  };

  Object? _convert(String table, _Column column, String value, int row) {
    void issue(CsvImportError error, String message) =>
        _add(error, message, row: row, table: table, column: column.name);
    final text = value.trim();

    final allowed = _allowedValues[table]?[column.name];
    if (allowed != null) {
      if (allowed.contains(text)) return text;
      issue(
        CsvImportError.valueNotAllowed,
        '"$text" is not allowed. Use one of: ${allowed.join(', ')}.',
      );
      return null;
    }

    if (_booleanColumns[table]?.contains(column.name) ?? false) {
      if (text == '0' || text == '1') return int.parse(text);
      issue(
        CsvImportError.booleanInvalid,
        '"$text" is not allowed: use 1 (yes) or 0 (no).',
      );
      return null;
    }

    if (_dateColumns[table]?.contains(column.name) ?? false) {
      if (_isValidDate(text)) return text;
      issue(
        CsvImportError.dateInvalid,
        '"$text" is not a valid date. Use YYYY-MM-DD, optionally followed '
        'by the time (YYYY-MM-DD HH:MM:SS).',
      );
      return null;
    }

    switch (column.affinity) {
      case _Affinity.integer:
        final number = int.tryParse(text);
        if (number != null) return number;
        issue(CsvImportError.integerInvalid, '"$text" is not a whole number.');
        return null;
      case _Affinity.real:
        final number = double.tryParse(text);
        if (number != null && number.isFinite) return number;
        issue(
          CsvImportError.numberInvalid,
          '"$text" is not a number.'
          '${text.contains(',') ? ' Use a dot as decimal separator, e.g. 12.50.' : ''}',
        );
        return null;
      case _Affinity.text:
        return value;
    }
  }

  static bool _isValidDate(String text) {
    final match = _dateFormat.firstMatch(text);
    if (match == null || DateTime.tryParse(text) == null) return false;
    int part(int group) => int.parse(match.group(group) ?? '0');
    final year = part(1), month = part(2), day = part(3);
    if (month < 1 || month > 12) return false;
    if (day < 1 || day > DateTime.utc(year, month + 1, 0).day) return false;
    return part(4) <= 23 && part(5) <= 59 && part(6) <= 59;
  }

  static String _delimiter(String content) {
    final end = content.indexOf('\n');
    final firstRow = end == -1 ? content : content.substring(0, end);
    var best = ',';
    var bestCount = ','.allMatches(firstRow).length;
    for (final candidate in [';', '\t']) {
      final count = candidate.allMatches(firstRow).length;
      if (count > bestCount) {
        best = candidate;
        bestCount = count;
      }
    }
    return best;
  }

  static Future<Set<String>> tableNames(DatabaseExecutor db) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'android_%'",
    );
    return {for (final row in rows) row['name'] as String};
  }

  Future<Map<String, _Column>> _schema(String table) async {
    final cached = _schemas[table];
    if (cached != null) return cached;
    final rows = await _db.rawQuery('PRAGMA table_info("$table")');
    final required = _requiredColumns[table] ?? const <String>{};
    return _schemas[table] = {
      for (final row in rows)
        row['name'] as String: _Column(
          name: row['name'] as String,
          affinity: _Affinity.of(row['type'] as String? ?? ''),
          required:
              required.contains(row['name']) ||
              (row['notnull'] == 1 &&
                  row['dflt_value'] == null &&
                  row['pk'] == 0),
        ),
    };
  }

  void _add(
    CsvImportError error,
    String message, {
    int? row,
    String? table,
    String? column,
  }) => _issues.add(
    CsvImportIssue(error, message, row: row, table: table, column: column),
  );

  Never _fail(CsvImportError error, String message) {
    _add(error, message);
    throw CsvImportException(List.unmodifiable(_issues));
  }

  void _throwIfAny() {
    if (_issues.isNotEmpty) {
      throw CsvImportException(List.unmodifiable(_issues));
    }
  }
}

enum _Affinity {
  integer,
  real,
  text;

  static _Affinity of(String declared) {
    final type = declared.toUpperCase();
    if (type.contains('INT')) return integer;
    if (type.contains('REAL') ||
        type.contains('FLOA') ||
        type.contains('DOUB')) {
      return real;
    }
    return text;
  }
}

class _Column {
  const _Column({
    required this.name,
    required this.affinity,
    required this.required,
  });

  final String name;
  final _Affinity affinity;
  final bool required;
}
