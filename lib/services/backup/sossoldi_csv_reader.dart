import 'package:csv/csv.dart';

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
