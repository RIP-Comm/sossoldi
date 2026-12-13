import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../../model/bank_account.dart';
import '../../../model/bank_connection.dart';
import '../../banking/sync/bank_balance_selector.dart';
import '../../banking/sync/bank_money.dart';
import '../../banking/sync/bank_remote_transaction.dart';
import '../../banking/sync/bank_sync_result.dart';
import '../sossoldi_database.dart';

class BankSyncContext {
  final BankAccount account;
  final BankConnection connection;
  final String currency;
  final DateTime? checkpoint;
  final DateTime? completedAt;
  final DateTime? fullHistoryAt;
  final DateTime? appliedAt;
  final String? primaryIdentificationHash;
  final int revision;
  final bool hasOpeningBalance;
  final (String, int, String)? _auditSnapshot;

  const BankSyncContext({
    required this.account,
    required this.connection,
    required this.currency,
    required this.checkpoint,
    required this.completedAt,
    this.fullHistoryAt,
    this.appliedAt,
    this.primaryIdentificationHash,
    required this.revision,
    required this.hasOpeningBalance,
    (String, int, String)? auditSnapshot,
  }) : _auditSnapshot = auditSnapshot;
}

class BankSyncRepository {
  final Future<Database> _database;

  BankSyncRepository({required SossoldiDatabase database})
    : _database = database.database;
  BankSyncRepository.withDatabase(Database database)
    : _database = Future.value(database);

  Future<List<int>> accountIds({
    required String providerId,
    int? connectionId,
  }) async {
    final db = await _database;
    final rows = await db.rawQuery(
      'SELECT a.id FROM bankAccount a JOIN bankConnection c ON c.id = a.ebConnectionId WHERE c.providerId = ? AND a.active = 1 AND a.deletedAt IS NULL${connectionId == null ? '' : ' AND a.ebConnectionId = ?'}',
      [providerId, ?connectionId],
    );
    return rows.map((row) => row['id'] as int).toList();
  }

  Future<BankSyncContext> readContext(int accountId) async {
    final db = await _database;
    return db.transaction((txn) => _context(txn, accountId));
  }

  Future<BankSyncContext> _context(DatabaseExecutor db, int accountId) async {
    final accounts = await db.query(
      'bankAccount',
      where:
          'id = ? AND active = 1 AND deletedAt IS NULL AND ebConnectionId IS NOT NULL',
      whereArgs: [accountId],
    );
    if (accounts.length != 1) {
      throw const FormatException('Account is not linked');
    }
    final account = BankAccount.fromJson(accounts.single);
    final connections = await db.query(
      'bankConnection',
      where: 'id = ?',
      whereArgs: [account.ebConnectionId],
    );
    if (connections.length != 1) {
      throw const FormatException('Connection is missing');
    }
    final currencies = await db.query('currency', where: 'mainCurrency = 1');
    if (currencies.length != 1) {
      throw const FormatException('Select one global currency before sync');
    }
    final currency = currencies.single['code'] as String;
    final states = await db.query(
      'bankSyncState',
      where: 'accountId = ?',
      whereArgs: [accountId],
    );
    final state = states.isEmpty ? null : states.single;
    if (state != null && state['currency'] != currency ||
        account.currencyCode != null && account.currencyCode != currency) {
      throw const FormatException(
        'Global currency differs from imported currency',
      );
    }
    final audit = (await db.query(
      'bankSyncAudit',
      where: 'accountId = ?',
      whereArgs: [accountId],
    )).singleOrNull;
    return BankSyncContext(
      account: account,
      connection: BankConnection.fromJson(connections.single),
      currency: currency,
      checkpoint: DateTime.tryParse(state?['checkpoint'] as String? ?? ''),
      completedAt: DateTime.tryParse(state?['completedAt'] as String? ?? ''),
      appliedAt: DateTime.tryParse(state?['appliedAt'] as String? ?? ''),
      primaryIdentificationHash:
          accounts.single['primaryIdentificationHash'] as String?,
      fullHistoryAt: DateTime.tryParse(
        state?['fullHistoryAt'] as String? ?? '',
      ),
      revision: state?['revision'] as int? ?? 0,
      hasOpeningBalance: state?['openingMinor'] != null,
      auditSnapshot: audit == null
          ? null
          : (
              audit['status'] as String,
              audit['rejected'] as int,
              audit['warnings'] as String,
            ),
    );
  }

  Future<DateTime?> readCooldown(
    BankSyncContext context,
    bool interactive,
  ) async {
    final db = await _database;
    final rows = await db.query(
      'bankSyncCooldown',
      columns: ['untilEpochMilliseconds'],
      where:
          'accountId = ? AND interactive = ? AND sessionId = ? AND accountUid = ?',
      whereArgs: [
        context.account.id,
        interactive ? 1 : 0,
        context.connection.remoteConnectionId,
        context.account.ebAccountUid,
      ],
    );
    return rows.isEmpty
        ? null
        : DateTime.fromMillisecondsSinceEpoch(
            rows.single['untilEpochMilliseconds'] as int,
            isUtc: true,
          );
  }

  Future<void> saveCooldown(
    BankSyncContext context,
    bool interactive,
    DateTime until,
  ) async {
    final db = await _database;
    await db.rawInsert(
      '''
      INSERT OR REPLACE INTO bankSyncCooldown (accountId, interactive, sessionId, accountUid, untilEpochMilliseconds)
      SELECT a.id, ?, c.sessionId, a.ebAccountUid, ?
      FROM bankAccount a JOIN bankConnection c ON c.id = a.ebConnectionId
      WHERE a.id = ? AND a.ebAccountUid = ? AND a.active = 1 AND a.deletedAt IS NULL
        AND c.id = ? AND c.providerId = ? AND c.applicationId = ? AND c.sessionId = ? AND c.status = ?
        AND NOT EXISTS (
          SELECT 1 FROM bankSyncCooldown old
          WHERE old.accountId = a.id AND old.interactive = ?
            AND old.sessionId = c.sessionId AND old.accountUid = a.ebAccountUid
            AND old.untilEpochMilliseconds >= ?
        )
    ''',
      [
        interactive ? 1 : 0,
        until.millisecondsSinceEpoch,
        context.account.id,
        context.account.ebAccountUid,
        context.connection.id,
        context.connection.providerId,
        context.connection.applicationId,
        context.connection.remoteConnectionId,
        BankConnectionStatus.active.code,
        interactive ? 1 : 0,
        until.millisecondsSinceEpoch,
      ],
    );
  }

  Future<void> markConsentFailure(
    BankSyncContext expected,
    BankConnectionStatus status,
  ) async {
    final db = await _database;
    await db.update(
      'bankConnection',
      {'status': status.code},
      where:
          'id = ? AND providerId = ? AND sessionId = ? AND applicationId = ? AND status = ?',
      whereArgs: [
        expected.connection.id,
        expected.connection.providerId,
        expected.connection.remoteConnectionId,
        expected.connection.applicationId,
        BankConnectionStatus.active.code,
      ],
    );
  }

  Future<BankSyncSummary> latestResults(int connectionId) async {
    final db = await _database;
    final rows = await db.rawQuery(
      'SELECT audit.*, a.availableBalance IS NOT NULL AND a.availableBalanceReadAt IS NOT NULL AS hasAvailableBalance FROM bankSyncAudit audit JOIN bankAccount a ON a.id = audit.accountId WHERE a.ebConnectionId = ? AND a.deletedAt IS NULL AND a.active = 1',
      [connectionId],
    );
    return BankSyncSummary(
      rows.map((row) {
        final status = BankSyncStatus.values.firstWhere(
          (status) => status.name == row['status'],
          orElse: () => BankSyncStatus.terminalFailure,
        );
        final warnings = (jsonDecode(row['warnings'] as String) as List)
            .cast<String>();
        if (row['hasAvailableBalance'] == 1 &&
            (status == BankSyncStatus.success ||
                status == BankSyncStatus.noChange) &&
            warnings.remove('opening_balance_unverified')) {
          warnings.add('available_balance_used');
        }
        return BankSyncResult(
          accountId: row['accountId'] as int,
          status: status,
          rejected: row['rejected'] as int,
          warnings: warnings,
        );
      }),
    );
  }

  Future<void> recordFailure(
    BankSyncResult result, {
    BankSyncContext? expected,
  }) async {
    final db = await _database;
    if (expected == null) {
      await _audit(db, result);
      return;
    }
    await db.transaction((txn) async {
      final BankSyncContext actual;
      try {
        actual = await _context(txn, result.accountId);
      } on FormatException {
        return;
      }
      if (_sameContext(actual, expected) &&
          actual._auditSnapshot == expected._auditSnapshot) {
        await _audit(txn, result);
      }
    });
  }

  bool _sameContext(BankSyncContext actual, BankSyncContext expected) =>
      actual.connection.providerId == expected.connection.providerId &&
      actual.connection.id == expected.connection.id &&
      actual.revision == expected.revision &&
      actual.currency == expected.currency &&
      actual.account.ebAccountUid == expected.account.ebAccountUid &&
      actual.connection.remoteConnectionId ==
          expected.connection.remoteConnectionId &&
      actual.connection.applicationId == expected.connection.applicationId;

  Future<BankMoney?> saveAvailableBalance(
    BankSyncContext expected,
    BankBalanceSnapshot snapshot,
  ) async {
    final db = await _database;
    final accountId = expected.account.id!;
    return db.transaction((txn) async {
      final actual = await _context(txn, accountId);
      if (actual.account.ebAccountUid != expected.account.ebAccountUid ||
          actual.connection.id != expected.connection.id ||
          actual.connection.remoteConnectionId !=
              expected.connection.remoteConnectionId ||
          actual.connection.applicationId !=
              expected.connection.applicationId ||
          actual.connection.status != BankConnectionStatus.active ||
          actual.currency != expected.currency) {
        return null;
      }
      await _writeAvailableBalance(txn, accountId, snapshot);
      final money = actual.account.availableBalance;
      if (money == null) return snapshot.money;
      final rows = await txn.query(
        bankAccountTable,
        columns: [BankAccountFields.availableBalance],
        where: 'id = ?',
        whereArgs: [accountId],
      );
      final stored = rows.single[BankAccountFields.availableBalance] as num;
      return BankMoney.parse(
        stored.toStringAsFixed(snapshot.money.scale),
        actual.currency,
      );
    });
  }

  Future<bool> _writeAvailableBalance(
    DatabaseExecutor db,
    int accountId,
    BankBalanceSnapshot snapshot,
  ) async {
    final time = snapshot.at.microsecondsSinceEpoch;
    final row = (await db.query(
      bankAccountTable,
      where: 'id = ?',
      whereArgs: [accountId],
    )).single;
    final oldAmount = row[BankAccountFields.availableBalance] as num?;
    final oldReadAt = row[BankAccountFields.availableBalanceReadAt] as int?;
    final previousObserved = DateTime.tryParse(
      row[BankAccountFields.availableBalanceObservedAt] as String? ?? '',
    );
    final previousDay = DateTime.tryParse(
      row[BankAccountFields.availableBalanceReferenceDay] as String? ?? '',
    );
    final day =
        snapshot.referenceDay ??
        (snapshot.observedAt == null
            ? null
            : _bankDay(snapshot.observedAt!.toIso8601String()));
    final source = snapshot.observedAt;
    final olderSource =
        previousDay != null &&
        (day == null ||
            day.isBefore(previousDay) ||
            day == previousDay &&
                previousObserved != null &&
                (source == null || source.isBefore(previousObserved)));
    final newerSource =
        day != null &&
        previousDay != null &&
        (day.isAfter(previousDay) ||
            day == previousDay &&
                source != null &&
                (previousObserved == null || source.isAfter(previousObserved)));
    if (oldAmount != null &&
        (olderSource ||
            (!newerSource && oldReadAt != null && time <= oldReadAt))) {
      return false;
    }
    if (oldAmount != null &&
        previousObserved != null &&
        source == previousObserved &&
        oldAmount != snapshot.money.projection) {
      return false;
    }
    await db.update(
      bankAccountTable,
      {
        BankAccountFields.availableBalance: snapshot.money.projection,
        BankAccountFields.availableBalanceReadAt: time,
        BankAccountFields.availableBalanceObservedAt: source?.toIso8601String(),
        BankAccountFields.availableBalanceReferenceDay: day?.toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [accountId],
    );
    return oldAmount != snapshot.money.projection;
  }

  Future<void> _audit(DatabaseExecutor db, BankSyncResult result) async {
    await db.insert('bankSyncAudit', {
      'accountId': result.accountId,
      'status': result.status.name,
      'rejected': result.rejected,
      'warnings': jsonEncode(result.warnings),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Network I/O is complete before this transaction begins.
  Future<BankSyncResult> commit(
    BankSyncContext expected,
    List<BankRemoteTransaction> items, {
    required DateTime? serverTime,
    required String strategy,
    required List<String> requiredPsuHeaders,
    DateTime? requestedFrom,
    int deferredRecords = 0,
    bool historyIncomplete = false,
    bool balanceRateLimited = false,
    String? primaryIdentificationHash,
    BankBalanceSnapshot? balance,
    BankBalanceSnapshot? availableBalance,
    List<String> warnings = const [],
  }) async {
    final db = await _database;
    final accountId = expected.account.id!;
    return db.transaction((txn) async {
      var bookedBalance = balance;
      final actual = await _context(txn, accountId);
      if (!_sameContext(actual, expected) ||
          actual.connection.status != BankConnectionStatus.active) {
        throw const FormatException('Sync context changed before commit');
      }
      if (serverTime != null &&
          (actual.connection.validUntil == null ||
              !actual.connection.validUntil!.isAfter(serverTime))) {
        throw const FormatException('Consent expired before commit');
      }
      final appliedAt = actual.appliedAt ?? actual.completedAt;
      if (appliedAt != null &&
          (serverTime == null || serverTime.isBefore(appliedAt))) {
        throw const BankSyncIntegrityException('server_clock_regressed');
      }
      final keys = <String>{};
      for (final item in items) {
        if (!keys.add(item.key)) {
          throw const FormatException('Ambiguous remote transaction identity');
        }
      }
      await txn.delete(
        'bankRemoteTransaction',
        where:
            "accountId = ? AND remoteStatus = 'PDNG' AND entryReference IS NULL AND localTransactionId IS NULL AND localDeleted = 0 AND noteOverridden = 0 AND localCategory IS NULL",
        whereArgs: [accountId],
      );
      final oldRows = await txn.query(
        'bankRemoteTransaction',
        where: 'accountId = ?',
        whereArgs: [accountId],
      );
      final old = {for (final row in oldRows) row['remoteKey'] as String: row};
      final postedFingerprints = <String, int>{};
      for (final item in items) {
        if (item.status == 'BOOK') {
          postedFingerprints.update(
            item.fingerprintKey,
            (count) => count + 1,
            ifAbsent: () => 1,
          );
        }
      }
      // Relabel a lone matching fingerprint without touching its local projection or edits.
      final promoted = <String>{};
      for (final item in items) {
        if (item.entryReference == null &&
            item.key != item.fingerprintKey &&
            !old.containsKey(item.key) &&
            (!actual.hasOpeningBalance || bookedBalance == null)) {
          throw const BankSyncIntegrityException(
            'ambiguous_transaction_identity',
          );
        }
        final fingerprint = item.fingerprintKey;
        if (item.status != 'BOOK' ||
            item.entryReference == null ||
            old.containsKey(item.key) ||
            keys.contains(fingerprint) ||
            old.containsKey('$fingerprint:1') ||
            postedFingerprints[fingerprint] != 1 ||
            old[fingerprint]?['remoteStatus'] != 'BOOK') {
          continue;
        }
        old[item.key] = old.remove(fingerprint)!;
        promoted.add(fingerprint);
        await txn.update(
          'bankRemoteTransaction',
          {'remoteKey': item.key},
          where: 'accountId = ? AND remoteKey = ?',
          whereArgs: [accountId, fingerprint],
        );
      }
      var coverageFrom = requestedFrom;
      if (coverageFrom == null &&
          bookedBalance != null &&
          items.any(
            (item) =>
                item.status == 'BOOK' &&
                item.entryReference != null &&
                old[item.key]?['remoteStatus'] == 'BOOK',
          )) {
        // An overlapping booked item anchors a feed whose oldest date the bank chose.
        for (final item in items) {
          if (item.status == 'BOOK' &&
              (coverageFrom == null || item.date.isBefore(coverageFrom))) {
            coverageFrom = item.date;
          }
        }
      }
      final oldState = await txn.query(
        'bankSyncState',
        where: 'accountId = ?',
        whereArgs: [accountId],
      );
      var staleBalance = false;
      if (bookedBalance != null) {
        final previous = oldState.singleOrNull;
        final previousAt = DateTime.tryParse(
          previous?['balanceAt'] as String? ?? '',
        );
        final previousDay =
            DateTime.tryParse(
              previous?['balanceReferenceDay'] as String? ?? '',
            ) ??
            (previousAt == null
                ? null
                : _bankDay(previousAt.toIso8601String()));
        final previousObserved = DateTime.tryParse(
          previous?['balanceObservedAt'] as String? ?? '',
        );
        final day =
            bookedBalance.referenceDay ??
            _bankDay(bookedBalance.at.toIso8601String());
        final observed = bookedBalance.observedAt;
        if (previousDay != null &&
            (day.isBefore(previousDay) ||
                day == previousDay &&
                    previousObserved != null &&
                    (observed == null ||
                        observed.isBefore(previousObserved)))) {
          bookedBalance = null;
          staleBalance = true;
        }
      }
      final coveredFrom = coverageFrom;
      final missingAnonymous = <(DateTime, String)>{
        for (final row in oldRows)
          if (row['entryReference'] == null &&
              row['remoteStatus'] == 'BOOK' &&
              (coveredFrom == null ||
                  !_bankDay(row['bankDate'] as String).isBefore(coveredFrom)) &&
              !keys.contains(row['remoteKey']) &&
              !promoted.contains(row['remoteKey']))
            (_bankDay(row['bankDate'] as String), row['amountMinor'] as String),
      };
      var ambiguous = missingAnonymous.isNotEmpty;
      var locallyDeferred = 0;
      final accepted = <BankRemoteTransaction>[];
      final cancellationsNeedingBalance = <String>{};
      for (final item in items) {
        final previous = old[item.key];
        final previousStatus = previous?['remoteStatus'];
        if (item.status == 'PDNG' &&
            previous != null &&
            previousStatus != 'PDNG') {
          continue;
        }
        final sameValues = previous != null && _sameBankValues(previous, item);
        final terminal = previousStatus == 'CNCL' || previousStatus == 'RJCT';
        final newStatus = item.status;
        final cancelled = newStatus == 'CNCL' || newStatus == 'RJCT';
        final weakCancellation =
            previousStatus == 'BOOK' && cancelled && item.note.isEmpty;
        final contradictory =
            (previousStatus == 'BOOK' &&
                (!sameValues ||
                    cancelled &&
                        item.note.isNotEmpty &&
                        previous['bankNote'] != item.note)) ||
            weakCancellation &&
                (!actual.hasOpeningBalance ||
                    bookedBalance == null ||
                    item.money.minorUnits == BigInt.zero) ||
            terminal &&
                newStatus == 'BOOK' &&
                (!sameValues ||
                    !actual.hasOpeningBalance ||
                    bookedBalance == null);
        final unidentified =
            previous == null &&
            missingAnonymous.isNotEmpty &&
            (item.entryReference == null ||
                missingAnonymous.contains((
                  item.date,
                  item.money.minorUnits.toString(),
                )));
        if (contradictory || unidentified) {
          locallyDeferred++;
          ambiguous = true;
          continue;
        }
        if (weakCancellation) cancellationsNeedingBalance.add(item.key);
        accepted.add(item);
      }
      final unresolvedOverlap =
          requestedFrom == null &&
          actual.checkpoint != null &&
          accepted.any(
            (item) =>
                item.status == 'BOOK' && item.date.isAfter(actual.checkpoint!),
          ) &&
          !accepted.any((item) {
            final row = old[item.key];
            return item.status == 'BOOK' &&
                !item.date.isAfter(actual.checkpoint!) &&
                row != null &&
                row['remoteStatus'] == 'BOOK' &&
                _sameBankValues(row, item);
          });
      var unresolved =
          deferredRecords > 0 ||
          ambiguous ||
          historyIncomplete ||
          unresolvedOverlap ||
          cancellationsNeedingBalance.length > 1;
      final priorHistoryFrom = DateTime.tryParse(
        oldState.singleOrNull?['historyFrom'] as String? ?? '',
      );
      final earlierHistoryNeedsBalance =
          actual.hasOpeningBalance &&
          priorHistoryFrom != null &&
          (bookedBalance == null || unresolved);
      var deferredEarlier = 0;
      if (earlierHistoryNeedsBalance) {
        accepted.removeWhere((item) {
          final earlier =
              item.status == 'BOOK' &&
              !old.containsKey(item.key) &&
              item.date.isBefore(priorHistoryFrom);
          if (earlier) deferredEarlier++;
          return earlier;
        });
        unresolved = unresolved || deferredEarlier > 0;
        locallyDeferred += deferredEarlier;
      }
      if (unresolved) {
        accepted.removeWhere((item) {
          if (cancellationsNeedingBalance.contains(item.key)) {
            locallyDeferred++;
            ambiguous = true;
            return true;
          }
          return item.status == 'BOOK' &&
              const {'CNCL', 'RJCT'}.contains(old[item.key]?['remoteStatus']);
        });
      }
      final resultWarnings = <String>[
        ...warnings,
        if (ambiguous && !warnings.contains('ambiguous_transaction_identity'))
          'ambiguous_transaction_identity',
        if (staleBalance) 'stale_booked_balance',
        if (deferredEarlier > 0) 'earlier_history_unverified',
        if (unresolvedOverlap && !warnings.contains('history_overlap_missing'))
          'history_overlap_missing',
      ];
      if (deferredRecords > 0 ||
          ambiguous ||
          unresolved && !actual.hasOpeningBalance) {
        bookedBalance = null;
      }
      if (unresolved &&
          accepted.every((item) {
            final row = old[item.key];
            return row != null &&
                row['remoteStatus'] == item.status &&
                row['amountMinor'] == item.money.minorUnits.toString() &&
                _bankDay(row['bankDate'] as String) == item.date &&
                row['bankNote'] == item.note;
          }) &&
          promoted.isEmpty) {
        final result = BankSyncResult(
          accountId: accountId,
          status: BankSyncStatus.partial,
          rejected: deferredRecords + locallyDeferred,
          warnings: resultWarnings,
        );
        if (availableBalance != null) {
          await _writeAvailableBalance(txn, accountId, availableBalance);
        }
        await _audit(txn, result);
        return result;
      }
      var inserted = 0;
      var updated = 0;
      var cancelled = 0;
      final now = (serverTime ?? DateTime.now().toUtc()).toIso8601String();
      for (final item in accepted) {
        final previous = old[item.key];
        final localId = previous?['localTransactionId'] as int?;
        if (previous != null &&
            (previous['remoteStatus'] == 'CNCL' ||
                previous['remoteStatus'] == 'RJCT') &&
            item.status != 'BOOK') {
          continue;
        }
        final values = <String, Object?>{
          'accountId': accountId,
          'remoteKey': item.key,
          'entryReference': item.entryReference,
          'remoteTransactionId': item.transactionId,
          'remoteStatus': item.status,
          'currency': item.money.currency,
          'amountMinor': item.money.minorUnits.toString(),
          'projectedAmount': item.money.projection.abs(),
          'bankDate': item.date.toIso8601String(),
          'bankNote': item.note,
        };
        if (previous == null) {
          await txn.insert('bankRemoteTransaction', values);
        } else {
          await txn.update(
            'bankRemoteTransaction',
            values,
            where: 'accountId = ? AND remoteKey = ?',
            whereArgs: [accountId, item.key],
          );
        }
        if (item.status != 'BOOK') {
          if (localId != null) {
            await txn.delete(
              'transaction',
              where: 'id = ?',
              whereArgs: [localId],
            );
            cancelled++;
          }
          continue;
        }
        if (previous?['localDeleted'] == 1) continue;
        final note = previous?['noteOverridden'] == 1
            ? (previous?['localNote'])
            : item.note;
        final projection = <String, Object?>{
          'amount': item.money.projection.abs(),
          'date': item.date.toIso8601String(),
          'type': item.money.minorUnits.isNegative ? 'OUT' : 'IN',
          'note': note,
          'updatedAt': now,
        };
        if (localId == null) {
          final id = await txn.insert('transaction', {
            ...projection,
            'idBankAccount': accountId,
            'idCategory': previous?['localCategory'],
            'recurring': 0,
            'createdAt': now,
          });
          await txn.update(
            'bankRemoteTransaction',
            {'localTransactionId': id},
            where: 'accountId = ? AND remoteKey = ?',
            whereArgs: [accountId, item.key],
          );
          inserted++;
        } else {
          final changed =
              previous!['amountMinor'] != values['amountMinor'] ||
              previous['bankDate'] != values['bankDate'] ||
              previous['bankNote'] != values['bankNote'] ||
              previous['remoteStatus'] != values['remoteStatus'];
          if (changed) {
            await txn.update(
              'transaction',
              projection,
              where: 'id = ?',
              whereArgs: [localId],
            );
            updated++;
          }
        }
      }
      var checkpoint = actual.checkpoint;
      if (checkpoint != null &&
          serverTime != null &&
          checkpoint.isAfter(serverTime)) {
        checkpoint = null;
      }
      DateTime? historyFrom;
      DateTime? historyThrough;
      for (final item in accepted) {
        if (item.status != 'BOOK') continue;
        if (historyFrom == null || item.date.isBefore(historyFrom)) {
          historyFrom = item.date;
        }
        if (historyThrough == null || item.date.isAfter(historyThrough)) {
          historyThrough = item.date;
        }
        if (checkpoint == null || item.date.isAfter(checkpoint)) {
          checkpoint = item.date;
        }
      }
      final state = <String, Object?>{
        if (oldState.isNotEmpty) ...oldState.single,
        'accountId': accountId,
        'currency': actual.currency,
        'revision': actual.revision + 1,
        'appliedAt': serverTime?.toIso8601String(),
        if (!unresolved) ...{
          'checkpoint': checkpoint?.toIso8601String(),
          if (!balanceRateLimited) 'completedAt': serverTime?.toIso8601String(),
          if (strategy == 'longest' &&
              requestedFrom == null &&
              serverTime != null &&
              (actual.checkpoint == null || historyThrough != null))
            'fullHistoryAt': serverTime.toIso8601String(),
          'historyFrom': _historyBound(
            oldState.singleOrNull?['historyFrom'],
            historyFrom,
            earliest: true,
          ),
          'historyThrough': _historyBound(
            oldState.singleOrNull?['historyThrough'],
            historyThrough,
            earliest: false,
          ),
        },
        'strategy': strategy,
        'requiredPsuHeaders': jsonEncode(requiredPsuHeaders),
      };
      if (bookedBalance != null) {
        var total = BankMoney.fromMinor('0', actual.currency);
        final ledger = await txn.query(
          'bankRemoteTransaction',
          where: 'accountId = ? AND remoteStatus = ?',
          whereArgs: [accountId, 'BOOK'],
        );
        for (final row in ledger) {
          if (DateTime.parse(
            row['bankDate'] as String,
          ).isAfter(bookedBalance.at)) {
            throw const FormatException(
              'Balance precedes imported transactions',
            );
          }
          total =
              total +
              BankMoney.fromMinor(
                row['amountMinor'] as String,
                actual.currency,
              );
        }
        final opening = bookedBalance.money - total;
        if (actual.hasOpeningBalance &&
            oldState.single['openingMinor'] != opening.minorUnits.toString() &&
            (unresolved ||
                strategy != 'longest' ||
                requestedFrom != null ||
                !_canReconcileEarlierHistory(
                  oldState.single,
                  old,
                  accepted,
                  opening,
                ))) {
          throw const BankSyncIntegrityException('balance_mismatch');
        }
        state.addAll({
          'balanceMinor': bookedBalance.money.minorUnits.toString(),
          'balanceAt': bookedBalance.at.toIso8601String(),
          'balanceObservedAt': bookedBalance.observedAt?.toIso8601String(),
          'balanceReferenceDay':
              (bookedBalance.referenceDay ??
                      _bankDay(bookedBalance.at.toIso8601String()))
                  .toIso8601String(),
          'openingMinor': opening.minorUnits.toString(),
          'projectedOpening': opening.projection,
        });
      }
      await txn.insert(
        'bankSyncState',
        state,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      final learnedPrimary = actual.primaryIdentificationHash == null
          ? primaryIdentificationHash
          : null;
      if (learnedPrimary != null) {
        await txn.delete(
          'bankAccountIdentity',
          where:
              'connectionId = ? AND bankAccountId = ? AND identificationHash <> ?',
          whereArgs: [actual.connection.id, accountId, learnedPrimary],
        );
      }
      await txn.update(
        'bankAccount',
        {
          'currencyCode': actual.currency,
          if (!unresolved && !balanceRateLimited)
            'lastSyncAt': serverTime?.toIso8601String(),
          if (learnedPrimary != null) ...{
            'primaryIdentificationHash': learnedPrimary,
            'identificationHash': learnedPrimary,
          },
          if (bookedBalance != null) 'startingValue': state['projectedOpening'],
        },
        where: 'id = ?',
        whereArgs: [accountId],
      );
      final availableChanged =
          availableBalance != null &&
          await _writeAvailableBalance(txn, accountId, availableBalance);
      final balanceChanged =
          bookedBalance != null &&
          (oldState.isEmpty ||
              oldState.single['balanceMinor'] != state['balanceMinor']);
      final result = BankSyncResult(
        accountId: accountId,
        status: unresolved || balanceRateLimited
            ? BankSyncStatus.partial
            : inserted + updated + cancelled == 0 &&
                  !balanceChanged &&
                  !availableChanged
            ? BankSyncStatus.noChange
            : BankSyncStatus.success,
        rejected: deferredRecords + locallyDeferred,
        inserted: inserted,
        updated: updated,
        cancelled: cancelled,
        warnings: resultWarnings,
      );
      await _audit(txn, result);
      return result;
    });
  }

  bool _sameBankValues(Map<String, Object?> row, BankRemoteTransaction item) =>
      row['amountMinor'] == item.money.minorUnits.toString() &&
      _bankDay(row['bankDate'] as String) == item.date;

  bool _canReconcileEarlierHistory(
    Map<String, Object?> state,
    Map<String, Map<String, Object?>> previous,
    List<BankRemoteTransaction> accepted,
    BankMoney opening,
  ) {
    final historyFrom = state['historyFrom'] as String?;
    final balanceAt = state['balanceReferenceDay'] ?? state['balanceAt'];
    if (historyFrom == null || balanceAt is! String) {
      return false;
    }
    final priorStart = _bankDay(historyFrom);
    final priorBalanceDay = _bankDay(balanceAt);
    final fetched = {for (final item in accepted) item.key: item};
    for (final entry in previous.entries) {
      if (entry.value['remoteStatus'] != 'BOOK') continue;
      final item = fetched[entry.key];
      if (item == null ||
          item.status != 'BOOK' ||
          !_sameBankValues(entry.value, item)) {
        return false;
      }
    }
    var earlierTotal = BigInt.zero;
    for (final item in accepted) {
      if (item.status != 'BOOK' ||
          previous[item.key]?['remoteStatus'] == 'BOOK') {
        continue;
      }
      if (previous.containsKey(item.key)) return false;
      if (item.date.isBefore(priorStart)) {
        earlierTotal += item.money.minorUnits;
      } else if (!item.date.isAfter(priorBalanceDay)) {
        return false;
      }
    }
    return (opening.minorUnits + earlierTotal).toString() ==
        state['openingMinor'];
  }

  String? _historyBound(
    Object? stored,
    DateTime? incoming, {
    required bool earliest,
  }) {
    final previous = DateTime.tryParse(stored as String? ?? '');
    if (incoming == null) return previous?.toIso8601String();
    if (previous == null ||
        (earliest ? incoming.isBefore(previous) : incoming.isAfter(previous))) {
      return incoming.toIso8601String();
    }
    return previous.toIso8601String();
  }

  DateTime _bankDay(String raw) {
    final date = DateTime.parse(raw);
    return DateTime.utc(date.year, date.month, date.day);
  }
}
