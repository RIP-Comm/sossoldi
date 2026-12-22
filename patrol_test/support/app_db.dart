import 'dart:async';

import 'package:sossoldi/model/base_entity.dart';
import 'package:sossoldi/services/database/sossoldi_database.dart';
import 'package:sqflite/sqflite.dart';

/// Checks and cleanup for journeys, on the app's own SQLite database.
class AppDb {
  AppDb._();

  static const _poll = Duration(milliseconds: 250);

  static Future<Database> get _db => SossoldiDatabase.instance.database;

  /// Rows of [table] matching [where]. Soft-deleted rows (`deletedAt` set,
  /// on the tables that have it) are left out unless [includeDeleted].
  static Future<int> count(
    String table,
    Map<String, Object?> where, {
    bool includeDeleted = false,
  }) async {
    final columns = await _columns(table);
    final (sql, args) = _filter(table, columns, where);
    final softDelete =
        !includeDeleted && columns.contains(BaseEntityFields.deletedAt)
        ? ' AND `${BaseEntityFields.deletedAt}` IS NULL'
        : '';
    final rows = await (await _db).rawQuery(
      'SELECT COUNT(*) AS n FROM `$table` WHERE $sql$softDelete',
      args,
    );

    return rows.single['n']! as int;
  }

  /// Every row of [table], soft-deleted ones included. Separate from the
  /// filtered calls on purpose: an empty filter there is refused as a likely
  /// mistake.
  static Future<List<Map<String, Object?>>> allRows(String table) async {
    await _columns(table);
    return (await _db).rawQuery('SELECT * FROM `$table`');
  }

  static Future<bool> exists(
    String table,
    Map<String, Object?> where, {
    bool includeDeleted = false,
  }) async => await count(table, where, includeDeleted: includeDeleted) > 0;

  /// Hard-deletes the matching rows and returns how many went. Journeys
  /// rarely need it: the app's data is wiped before every run.
  static Future<int> delete(String table, Map<String, Object?> where) async {
    final (sql, args) = _filter(table, await _columns(table), where);
    return (await _db).rawDelete('DELETE FROM `$table` WHERE $sql', args);
  }

  static Future<void> waitUntilExists(
    String table,
    Map<String, Object?> where, {
    Duration timeout = const Duration(seconds: 10),
    bool includeDeleted = false,
  }) => _waitFor(
    'a row in $table matching $where',
    () async => await count(table, where, includeDeleted: includeDeleted) > 0,
    timeout,
  );

  /// Waits until no matching row is left. A soft-deleted row counts as
  /// gone unless [includeDeleted].
  static Future<void> waitUntilGone(
    String table,
    Map<String, Object?> where, {
    Duration timeout = const Duration(seconds: 10),
    bool includeDeleted = false,
  }) => _waitFor(
    'no row in $table matching $where',
    () async => await count(table, where, includeDeleted: includeDeleted) == 0,
    timeout,
  );

  /// Polls until [check] is true or the deadline passes. An error (a locked
  /// database, a query racing a migration) is kept and polling goes on:
  /// only the deadline ends the wait.
  static Future<void> _waitFor(
    String what,
    Future<bool> Function() check,
    Duration timeout,
  ) async {
    final deadline = DateTime.now().add(timeout);
    Object? lastError;
    while (true) {
      try {
        if (await check()) {
          return;
        }

        lastError = null;
      } catch (error) {
        // An ArgumentError is a mistake in the test, not a race: no retry.
        if (error is ArgumentError) {
          rethrow;
        }

        lastError = error;
      }

      if (DateTime.now().isAfter(deadline)) {
        throw TimeoutException(
          'Waited ${timeout.inSeconds}s for $what'
          '${lastError == null ? '' : ', last error: $lastError'}',
          timeout,
        );
      }

      await Future<void>.delayed(_poll);
    }
  }

  static Future<Set<String>> _columns(String table) async {
    final info = await (await _db).rawQuery("PRAGMA table_info('$table')");
    if (info.isEmpty) {
      throw ArgumentError.value(table, 'table', 'no such table');
    }

    return {for (final row in info) row['name']! as String};
  }

  static (String, List<Object?>) _filter(
    String table,
    Set<String> columns,
    Map<String, Object?> where,
  ) {
    if (where.isEmpty) {
      throw ArgumentError('An empty filter matches every row of $table');
    }

    final unknown = where.keys.where((c) => !columns.contains(c)).toList();
    if (unknown.isNotEmpty) {
      throw ArgumentError(
        'No column $unknown in $table. Columns: ${columns.join(', ')}',
      );
    }

    final clauses = <String>[];
    final args = <Object?>[];
    where.forEach((column, value) {
      if (value == null) {
        clauses.add('`$column` IS NULL');
      } else {
        clauses.add('`$column` = ?');
        args.add(value is bool ? (value ? 1 : 0) : value);
      }
    });

    return (clauses.join(' AND '), args);
  }
}
