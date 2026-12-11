import 'package:csv/csv.dart';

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
  const SossoldiCsvReader._();

  static const tableNameColumn = 'table_name';

  static Map<String, List<CsvImportRow>> read(String content) {
    final rows = const CsvToListConverter().convert(content);

    if (rows.isEmpty) {
      throw Exception('CSV file is empty');
    }

    // First row contains headers
    final headers = rows.first.map((e) => e.toString()).toList();
    final tableIndex = headers.indexOf(tableNameColumn);

    if (tableIndex == -1) {
      throw Exception('CSV file missing table_name column');
    }

    // Group rows by table
    final data = <String, List<CsvImportRow>>{};
    for (var i = 1; i < rows.length; i++) {
      final values = <String, Object?>{};
      for (var j = 0; j < headers.length; j++) {
        // Skip the table_name column
        if (j == tableIndex) continue;
        final value = rows[i][j];
        // Convert empty strings to null
        if (value != '') values[headers[j]] = value;
      }
      final table = rows[i][tableIndex].toString();
      data.putIfAbsent(table, () => []).add(CsvImportRow(i + 1, values));
    }
    return data;
  }
}
