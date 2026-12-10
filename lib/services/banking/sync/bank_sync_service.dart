import 'dart:async';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../../../model/bank_connection.dart';
import '../../database/repositories/bank_sync_repository.dart';
import 'bank_balance_selector.dart';
import '../bank_account_data_source.dart';
import '../bank_consent_service.dart';
import '../banking_connection.dart';
import '../bank_institution_directory.dart';
import '../bank_institution.dart';
import '../bank_authorization_context.dart';
import '../banking_reference.dart';
import '../banking_request_context.dart';
import '../banking_exception.dart';
import 'bank_money.dart';
import 'bank_remote_transaction.dart';
import 'bank_sync_request.dart';
import 'bank_sync_result.dart';
import '../banking_transaction.dart';

class BankSyncLimits {
  final int pages;
  final int records;
  final int retries;
  final Duration timeout;
  final Duration manualInterval;
  final Duration backgroundInterval;

  const BankSyncLimits({
    this.pages = 100,
    this.records = 50000,
    this.retries = 3,
    this.timeout = const Duration(minutes: 3),
    this.manualInterval = const Duration(seconds: 15),
    this.backgroundInterval = const Duration(hours: 6),
  });
}

/// Fetches and validates a complete batch before a single local commit.
class BankSyncService {
  static const _maxHistoryAttempts = 6;
  static const _shorterHistoryDays = [89, 60, 30];
  static const _historyOverlapDays = 7;
  static const _fullHistoryInterval = Duration(days: 30);

  final BankAccountDataSource _accountData;
  final BankConsentService? _consent;
  final BankInstitutionDirectory _institutions;
  final String _providerId;
  final BankSyncRepository _repository;
  final BankAuthorizationContextReader _readContext;
  final BankSyncLimits limits;
  final Future<void> Function(Duration) _sleep;
  final double Function() _jitter;
  final DateTime Function() _clock;
  final Duration Function()? _elapsedOverride;
  final Stopwatch _monotonic = Stopwatch()..start();
  final Map<int, ({Future<BankSyncResult> future, bool hasPsuContext})>
  _running = {};
  final Map<(int, BankSyncTrigger), Duration> _lastAttempt = {};
  final Map<
    (int, String?, String?, bool),
    ({Duration until, DateTime persistedUntil})
  >
  _rateLimitedUntil = {};

  BankSyncService({
    required BankAccountDataSource accountData,
    BankConsentService? consent,
    required BankInstitutionDirectory institutions,
    required String providerId,
    required BankSyncRepository repository,
    required BankAuthorizationContextReader readContext,
    this.limits = const BankSyncLimits(),
    Future<void> Function(Duration)? sleep,
    double Function()? jitter,
    DateTime Function()? clock,
    Duration Function()? elapsed,
  }) : _accountData = accountData,
       _consent = consent,
       _institutions = institutions,
       _providerId = providerId,
       _repository = repository,
       _readContext = readContext,
       _sleep = sleep ?? Future<void>.delayed,
       _jitter = jitter ?? Random().nextDouble,
       _clock = clock ?? DateTime.now,
       _elapsedOverride = elapsed {
    if (limits.pages < 1 ||
        limits.records < 1 ||
        limits.retries < 0 ||
        limits.retries > 10 ||
        limits.timeout <= Duration.zero) {
      throw ArgumentError('Invalid bank sync limits');
    }
  }

  Future<BankSyncResult> syncAccount(
    int accountId, {
    BankSyncRequest request = const BankSyncRequest(),
  }) {
    final hasPsuContext =
        request.trigger == BankSyncTrigger.manual &&
        request.psuHeaders.isNotEmpty;
    final running = _running[accountId];
    if (running != null) {
      if (hasPsuContext && !running.hasPsuContext) {
        return running.future.then(
          (result) => result.completed
              ? result
              : syncAccount(accountId, request: request),
        );
      }
      return running.future;
    }
    final future = _sync(accountId, request);
    _running[accountId] = (future: future, hasPsuContext: hasPsuContext);
    unawaited(
      future.then<void>(
        (_) {
          _running.remove(accountId);
        },
        onError: (Object error, StackTrace stack) {
          _running.remove(accountId);
        },
      ),
    );
    return future;
  }

  Future<BankSyncSummary> syncConnection(
    int connectionId, {
    BankSyncRequest request = const BankSyncRequest(),
  }) async {
    final results = <BankSyncResult>[];
    for (final id in await _repository.accountIds(
      connectionId: connectionId,
      providerId: _providerId,
    )) {
      results.add(await syncAccount(id, request: request));
    }
    return BankSyncSummary(results);
  }

  Future<BankSyncSummary> syncAll({
    BankSyncRequest request = const BankSyncRequest(),
  }) async {
    final results = <BankSyncResult>[];
    for (final id in await _repository.accountIds(providerId: _providerId)) {
      results.add(await syncAccount(id, request: request));
    }
    return BankSyncSummary(results);
  }

  Future<BankMoney?> readAvailableBalance(
    int accountId, {
    required BankConnection connection,
    required List<String> requiredHeaders,
    required Map<String, String> psuHeaders,
  }) async {
    final context = await _repository.readContext(accountId);
    final current = context.connection;
    final authorization = await _readContext();
    final uid = context.account.ebAccountUid;
    if (current.id != connection.id ||
        current.remoteConnectionId == null ||
        current.remoteConnectionId != connection.remoteConnectionId ||
        current.status != BankConnectionStatus.active ||
        current.providerId != _providerId ||
        authorization.providerId != _providerId ||
        authorization.applicationId != current.applicationId ||
        uid == null ||
        current.validUntil?.isAfter(_clock().toUtc()) != true) {
      throw BankingException(
        providerId: _providerId,
        failure: BankingFailure.connectionExpired,
      );
    }
    final headers = BankSyncRequest(
      trigger: BankSyncTrigger.manual,
      psuHeaders: psuHeaders,
    ).headersFor(requiredHeaders);
    if (headers.isEmpty) throw const FormatException('Missing PSU context');
    final retryDelay = await _remainingCooldown(context, true);
    if (retryDelay != null) {
      throw BankingException(
        providerId: _providerId,
        failure: BankingFailure.rateLimited,
        retryAfter: retryDelay,
      );
    }
    try {
      final readAt = _clock().toUtc();
      final balances = await _accountData.getBalances(
        BankingAccountReference(providerId: _providerId, remoteId: uid),
        context: BankingRequestContext(psuHeaders: headers),
      );
      final latest = await _repository.readContext(accountId);
      if (latest.connection.id != current.id ||
          latest.connection.remoteConnectionId != current.remoteConnectionId ||
          latest.connection.applicationId != current.applicationId ||
          latest.connection.status != BankConnectionStatus.active ||
          latest.connection.validUntil?.isAfter(_clock().toUtc()) != true ||
          latest.account.ebAccountUid != uid ||
          latest.currency != context.currency) {
        throw BankingException(
          providerId: _providerId,
          failure: BankingFailure.connectionExpired,
        );
      }
      final latestAuthorization = await _readContext();
      if (!_sameAuthorization(authorization, latestAuthorization)) {
        throw BankingException(
          providerId: _providerId,
          failure: BankingFailure.authentication,
        );
      }
      final snapshot = selectAvailableSnapshot(
        balances,
        context.currency,
        readAt,
      );
      return snapshot == null
          ? null
          : await _repository.saveAvailableBalance(context, snapshot);
    } on BankingException catch (error) {
      final retryAfter = error.retryAfter;
      if (error.failure == BankingFailure.rateLimited && retryAfter != null) {
        await _saveCooldown(context, true, retryAfter);
      }
      rethrow;
    }
  }

  (int, String?, String?, bool) _cooldownKey(
    BankSyncContext context,
    bool interactive,
  ) => (
    context.account.id!,
    context.connection.remoteConnectionId,
    context.account.ebAccountUid,
    interactive,
  );

  Future<Duration?> _remainingCooldown(
    BankSyncContext context,
    bool interactive,
  ) async {
    final key = _cooldownKey(context, interactive);
    final elapsed = _elapsedOverride?.call() ?? _monotonic.elapsed;
    final cached = _rateLimitedUntil[key];
    if (cached != null && cached.until > elapsed) return cached.until - elapsed;
    final persisted = await _repository.readCooldown(context, interactive);
    if (persisted == null ||
        cached != null && !persisted.isAfter(cached.persistedUntil)) {
      return null;
    }
    final remaining = persisted.difference(_clock().toUtc());
    if (remaining <= Duration.zero) return null;
    _rateLimitedUntil[key] = (
      until: elapsed + remaining,
      persistedUntil: persisted,
    );
    return remaining;
  }

  Future<void> _saveCooldown(
    BankSyncContext context,
    bool interactive,
    Duration delay,
  ) async {
    final key = _cooldownKey(context, interactive);
    final until = (_elapsedOverride?.call() ?? _monotonic.elapsed) + delay;
    if ((_rateLimitedUntil[key]?.until ?? Duration.zero) >= until) return;
    final persisted = _clock().toUtc().add(delay);
    _rateLimitedUntil[key] = (until: until, persistedUntil: persisted);
    try {
      await _repository.saveCooldown(context, interactive, persisted);
    } on DatabaseException {
      // The in-memory wait still applies when the local database cannot write.
    }
  }

  Future<T> _retry<T>(Future<T> Function() action, Stopwatch watch) async {
    var rateLimitRetried = false;
    for (var attempt = 0; ; attempt++) {
      final remaining = limits.timeout - watch.elapsed;
      if (remaining <= Duration.zero) throw TimeoutException('Sync deadline');
      try {
        return await action().timeout(remaining);
      } on BankingException catch (error) {
        if (!error.isRetryable || attempt >= limits.retries) rethrow;
        if (error.failure == BankingFailure.rateLimited) {
          if (error.retryAfter == null || rateLimitRetried) rethrow;
          rateLimitRetried = true;
        }
        final backoff = Duration(
          milliseconds: (500 * (1 << attempt) * (1 + _jitter())).round(),
        );
        final delay = error.retryAfter != null && error.retryAfter! > backoff
            ? error.retryAfter!
            : backoff;
        if (delay >= limits.timeout - watch.elapsed) rethrow;
        await _sleep(delay);
      }
    }
  }

  ({List<BankRemoteTransaction> items, int ambiguous}) _resolveBatchIdentities(
    List<BankRemoteTransaction> items,
  ) {
    final groups = <String, List<BankRemoteTransaction>>{};
    for (final item in items) {
      (groups[item.key] ??= []).add(item);
    }
    final resolved = <BankRemoteTransaction>[];
    var ambiguous = 0;
    for (final group in groups.values) {
      final first = group.first;
      if (group.length == 1) {
        resolved.add(first);
        continue;
      }
      if (first.entryReference != null) {
        final settled = group.where((item) => item.status != 'PDNG').toList();
        if (settled.length <= 1) {
          resolved.add(settled.isEmpty ? first : settled.single);
          continue;
        }
      } else if (group.every(
            (item) => item.status == 'BOOK' && item.transactionId != null,
          ) &&
          group.map((item) => item.transactionId).toSet().length ==
              group.length) {
        // A complete response with distinct rows supplies multiplicity, even if the opaque IDs rotate.
        group.sort(
          (left, right) => left.transactionId!.compareTo(right.transactionId!),
        );
        for (final (index, item) in group.indexed) {
          resolved.add(index == 0 ? item : item.withKey('${first.key}:$index'));
        }
        continue;
      }
      ambiguous += group.length;
    }
    return (items: resolved, ambiguous: ambiguous);
  }

  (BankingHistoryStrategy, DateTime?)? _historyFallback(
    BankingException error,
    DateTime? from,
    DateTime now,
    Set<(BankingHistoryStrategy, DateTime?)> tried,
  ) {
    if (tried.length >= _maxHistoryAttempts) return null;
    final today = DateTime.utc(now.year, now.month, now.day);
    final candidates = <(BankingHistoryStrategy, DateTime?)>[
      if (error.suggestedHistoryFrom case final suggested?
          when !suggested.isAfter(today) &&
              (from == null || suggested.isAfter(from)))
        (BankingHistoryStrategy.standard, suggested),
      if (error.tryShorterHistory)
        for (final days in _shorterHistoryDays)
          if (from == null ||
              today.subtract(Duration(days: days)).isAfter(from))
            (
              BankingHistoryStrategy.standard,
              today.subtract(Duration(days: days)),
            ),
      if (from != null) (BankingHistoryStrategy.longest, null),
      (BankingHistoryStrategy.standard, null),
    ];
    return candidates
        .where((candidate) => !tried.contains(candidate))
        .firstOrNull;
  }

  bool _sameAuthorization(
    BankAuthorizationContext first,
    BankAuthorizationContext second,
  ) =>
      first.providerId == second.providerId &&
      first.applicationId == second.applicationId &&
      first.credentialFingerprint == second.credentialFingerprint;

  Future<BankSyncResult> _failure(
    int id,
    BankSyncStatus status,
    String warning, {
    int rejected = 0,
    BankSyncContext? expected,
  }) async {
    final result = BankSyncResult(
      accountId: id,
      status: status,
      rejected: rejected,
      warnings: [warning],
    );
    try {
      if (expected != null) {
        await _repository.recordFailure(result, expected: expected);
      }
    } on DatabaseException {
      return BankSyncResult(
        accountId: id,
        status: BankSyncStatus.terminalFailure,
        rejected: rejected,
        warnings: [warning, 'audit_write_failed'],
      );
    }
    return result;
  }

  Future<BankSyncResult> _sync(int accountId, BankSyncRequest request) async {
    final watch = Stopwatch()..start();
    BankSyncContext? startedContext;
    Future<BankSyncResult> failure(
      int id,
      BankSyncStatus status,
      String warning, {
      int rejected = 0,
    }) => _failure(
      id,
      status,
      warning,
      rejected: rejected,
      expected: startedContext,
    );
    final interactive =
        request.trigger == BankSyncTrigger.manual &&
        request.psuHeaders.isNotEmpty;
    try {
      final context = await _repository.readContext(accountId);
      startedContext = context;
      final authorization = await _readContext();
      if (context.connection.providerId != _providerId ||
          authorization.providerId != _providerId ||
          context.connection.status != BankConnectionStatus.active ||
          context.connection.remoteConnectionId == null ||
          context.account.ebAccountUid == null ||
          authorization.applicationId != context.connection.applicationId) {
        return failure(
          accountId,
          BankSyncStatus.terminalFailure,
          'consent_or_credentials_unavailable',
        );
      }
      final scale = BankMoney.scales[context.currency];
      if (scale == null || scale > 2) {
        return failure(
          accountId,
          BankSyncStatus.terminalFailure,
          'unsupported_global_currency_precision',
        );
      }
      final interval = request.trigger == BankSyncTrigger.manual
          ? limits.manualInterval
          : limits.backgroundInterval;
      final key = (accountId, request.trigger);
      final last = _lastAttempt[key];
      final elapsed = _elapsedOverride?.call() ?? _monotonic.elapsed;
      if (await _remainingCooldown(context, interactive) != null) {
        return BankSyncResult(
          accountId: accountId,
          status: BankSyncStatus.retryableFailure,
          warnings: const ['api_rateLimited'],
        );
      }
      if (last != null && elapsed - last < interval) {
        return BankSyncResult(
          accountId: accountId,
          status: BankSyncStatus.skipped,
          warnings: const ['throttled'],
        );
      }
      final completedAt = context.completedAt;
      final now = _clock().toUtc();
      if (request.trigger == BankSyncTrigger.background &&
          completedAt != null &&
          !completedAt.isAfter(now) &&
          now.difference(completedAt) < interval) {
        return BankSyncResult(
          accountId: accountId,
          status: BankSyncStatus.skipped,
          warnings: const ['not_due'],
        );
      }
      _lastAttempt[key] = elapsed;
      final banks = await _retry(
        () => _institutions.getInstitutions(
          country: context.connection.institutionCountry,
          customerType: context.connection.psuType == 'business'
              ? BankingCustomerType.business
              : BankingCustomerType.personal,
        ),
        watch,
      );
      final matches = banks
          .where(
            (bank) =>
                bank.providerId == _providerId &&
                bank.name == context.connection.institutionName &&
                bank.country == context.connection.institutionCountry,
          )
          .toList();
      if (matches.length != 1) {
        return failure(
          accountId,
          BankSyncStatus.terminalFailure,
          'bank_metadata_unavailable',
        );
      }
      final requiredHeaders = matches.single.requiredPsuHeaders;
      Map<String, String> psuHeaders;
      try {
        psuHeaders = request.headersFor(requiredHeaders);
      } on FormatException {
        return failure(
          accountId,
          BankSyncStatus.partial,
          'manual_context_required',
        );
      }
      final headers = BankingRequestContext(psuHeaders: psuHeaders);
      final reference = BankingAccountReference(
        providerId: _providerId,
        remoteId: context.account.ebAccountUid!,
      );
      final details = await _retry(
        () => _accountData.getAccount(reference, context: headers),
        watch,
      );
      if (details.reference != reference) {
        return failure(
          accountId,
          BankSyncStatus.terminalFailure,
          'account_identity_mismatch',
        );
      }
      if (details.currency != context.currency) {
        return failure(
          accountId,
          BankSyncStatus.terminalFailure,
          'account_currency_mismatch',
        );
      }
      final primary = BankRemoteTransaction.normalizeId(
        details.reference.primaryIdentityKey,
      );
      if (context.primaryIdentificationHash != null && primary != null
          ? context.primaryIdentificationHash != primary
          : details.reference.identityKeys.isNotEmpty &&
                !details.reference.identityKeys.contains(
                  context.account.identificationHash,
                )) {
        return failure(
          accountId,
          BankSyncStatus.terminalFailure,
          'account_identity_mismatch',
        );
      }
      final warnings = <String>[];
      var strategy = BankingHistoryStrategy.longest;
      DateTime? dateFrom;
      final checkpoint = context.checkpoint;
      final fullHistoryAt = context.fullHistoryAt;
      if (checkpoint != null && checkpoint.isAfter(now)) {
        warnings.add('future_checkpoint_reset');
      } else if (checkpoint != null &&
          fullHistoryAt != null &&
          now.difference(fullHistoryAt) < _fullHistoryInterval) {
        strategy = BankingHistoryStrategy.standard;
        dateFrom = DateTime.utc(
          checkpoint.year,
          checkpoint.month,
          checkpoint.day - _historyOverlapDays,
        );
      }
      final recentFrom = checkpoint == null || checkpoint.isAfter(now)
          ? null
          : DateTime.utc(
              checkpoint.year,
              checkpoint.month,
              checkpoint.day - _historyOverlapDays,
            );
      final triedHistory = <(BankingHistoryStrategy, DateTime?)>{};
      _SyncBatch? recent;
      var recentCanApply = false;
      var extendedIncomplete = false;
      DateTime? latestRemoteTime = details.serverTime;
      var latestRemoteElapsed = watch.elapsed;

      Future<BankSyncResult> apply(
        _SyncBatch batch, {
        bool historyIncomplete = false,
      }) async {
        final serverTime = batch.serverTime;
        final estimatedServerTime = (latestRemoteTime ?? serverTime).add(
          watch.elapsed - latestRemoteElapsed,
        );
        if (context.connection.validUntil?.isAfter(estimatedServerTime) !=
            true) {
          await _repository.markConsentFailure(
            context,
            BankConnectionStatus.expired,
          );
          return failure(
            accountId,
            BankSyncStatus.terminalFailure,
            'consent_expired',
          );
        }
        final latestAuthorization = await _readContext();
        if (!_sameAuthorization(authorization, latestAuthorization)) {
          return failure(
            accountId,
            BankSyncStatus.terminalFailure,
            'credentials_changed',
          );
        }
        return _repository.commit(
          context,
          batch.items,
          serverTime: serverTime,
          strategy: batch.strategy == BankingHistoryStrategy.longest
              ? 'longest'
              : 'default',
          requestedFrom: batch.from,
          requiredPsuHeaders: requiredHeaders,
          balance: batch.balance,
          primaryIdentificationHash: primary,
          deferredRecords: batch.deferred,
          historyIncomplete: historyIncomplete || batch.coverageGap,
          balanceRateLimited: batch.balanceRateLimited,
          availableBalance: batch.available,
          warnings: [
            ...batch.warnings,
            if (historyIncomplete) 'extended_history_incomplete',
          ],
        );
      }

      bool canRetryRecent() =>
          strategy == BankingHistoryStrategy.longest &&
          recentFrom != null &&
          !triedHistory.contains((BankingHistoryStrategy.standard, recentFrom));
      while (true) {
        triedHistory.add((strategy, dateFrom));
        try {
          final fetched = <BankRemoteTransaction>[];
          final seenKeys = <String>{};
          String? continuation;
          DateTime? serverTime;
          var rejected = 0;
          var deferred = 0;
          var rawCount = 0;
          var pageIndex = 0;
          while (true) {
            if (pageIndex >= limits.pages) {
              throw const BankSyncIntegrityException('page_limit');
            }
            final BankingTransactionsPage page;
            try {
              page = await _retry(
                () => _accountData.getTransactions(
                  reference,
                  query: BankingTransactionQuery(
                    dateFrom: dateFrom,
                    cursor: continuation,
                    strategy: strategy,
                    context: headers,
                    collectRejectedRecords: true,
                    forLedger: true,
                  ),
                ),
                watch,
              );
            } on BankingException catch (error) {
              if (pageIndex != 0 ||
                  error.failure != BankingFailure.unsupportedHistoryPeriod) {
                rethrow;
              }
              final fallback = _historyFallback(
                error,
                dateFrom,
                now,
                triedHistory,
              );
              if (fallback == null) rethrow;
              (strategy, dateFrom) = fallback;
              triedHistory.add(fallback);
              warnings.add(switch (fallback) {
                (BankingHistoryStrategy.longest, _) =>
                  'extended_history_recovery',
                (BankingHistoryStrategy.standard, null) =>
                  'bank_default_history_fallback',
                _ => 'shorter_history_fallback',
              });
              continue;
            }
            pageIndex++;
            if (page.serverTime != null) {
              final observed = page.serverTime!.toUtc();
              final baseline = details.serverTime ?? serverTime;
              if (baseline != null &&
                  observed.difference(baseline).abs() >
                      limits.timeout + const Duration(minutes: 1)) {
                throw const BankSyncIntegrityException('server_clock_changed');
              }
              if (serverTime == null || observed.isAfter(serverTime)) {
                serverTime = observed;
              }
              if (latestRemoteTime?.isBefore(observed) != false) {
                latestRemoteTime = observed;
                latestRemoteElapsed = watch.elapsed;
              }
            }
            rawCount +=
                page.rawRecords ??
                (page.transactions.length + page.rejectedRecords);
            if (rawCount > limits.records) {
              throw const BankSyncIntegrityException('record_limit');
            }
            rejected += page.rejectedRecords;
            for (final transaction in page.transactions) {
              if (const {
                    BankingTransactionStatus.other,
                    BankingTransactionStatus.held,
                    BankingTransactionStatus.scheduled,
                  }.contains(transaction.status) ||
                  (transaction.status == BankingTransactionStatus.pending &&
                      BankRemoteTransaction.normalizeId(transaction.entryId) ==
                          null)) {
                continue;
              }
              if (transaction.status == BankingTransactionStatus.booked &&
                  transaction.bookingDate == null &&
                  transaction.valueDate == null &&
                  transaction.transactionDate == null) {
                deferred++;
                continue;
              }
              try {
                final item = BankRemoteTransaction.fromTransaction(
                  transaction,
                  context.currency,
                );
                fetched.add(item);
              } on FormatException {
                if (transaction.status == BankingTransactionStatus.pending) {
                  continue;
                }
                rejected++;
              }
            }
            continuation = page.nextCursor;
            if (continuation == null) break;
            if (!seenKeys.add(continuation)) {
              throw const BankSyncIntegrityException('continuation_cycle');
            }
          }
          serverTime ??= details.serverTime;
          if (serverTime == null) {
            throw const BankSyncIntegrityException('missing_server_clock');
          }
          final validUntil = context.connection.validUntil;
          final localClockPlausible =
              context.connection.createdAt?.isAfter(now) != true &&
              validUntil?.isAfter(now) == true;
          if (localClockPlausible &&
              serverTime.difference(now).abs() > const Duration(days: 2)) {
            throw const BankSyncIntegrityException('server_clock_changed');
          }
          if (rejected > 0 && recentCanApply && recent != null) {
            return await apply(recent, historyIncomplete: true);
          }
          if (rejected > 0) {
            return failure(
              accountId,
              BankSyncStatus.partial,
              'invalid_financial_records',
              rejected: rejected,
            );
          }
          final resolved = _resolveBatchIdentities(fetched);
          final items = resolved.items;
          final serverDay = DateTime.utc(
            serverTime.year,
            serverTime.month,
            serverTime.day,
          );
          final datedRecords = items.length;
          items.removeWhere(
            (item) => item.status == 'BOOK' && item.date.isAfter(serverDay),
          );
          final futureRecords = datedRecords - items.length;
          if (deferred > 0) warnings.add('undated_booked_records');
          if (futureRecords > 0) warnings.add('future_booked_records');
          deferred += futureRecords;
          if (resolved.ambiguous > 0) {
            warnings.add('ambiguous_transaction_identity');
          }
          deferred += resolved.ambiguous;
          final booked = items.where((item) => item.status == 'BOOK');
          final overlapMissing =
              checkpoint != null &&
              booked.isNotEmpty &&
              !booked.any((item) => !item.date.isAfter(checkpoint));
          final coverageGap =
              overlapMissing &&
              (dateFrom == null ||
                  dateFrom.isAfter(checkpoint) ||
                  warnings.contains('shorter_history_fallback'));
          final initialHistoryIncomplete =
              fullHistoryAt == null &&
              strategy != BankingHistoryStrategy.longest;
          if (overlapMissing) warnings.add('history_overlap_missing');
          final balanceReadAt = _clock().toUtc();
          BankBalanceSnapshot? balance;
          BankBalanceSnapshot? available;
          var balanceReadFailed = false;
          var balanceRateLimited = false;
          var zeroWithoutAnchor = false;
          try {
            final balances = await _retry(
              () => _accountData.getBalances(reference, context: headers),
              watch,
            );
            if (deferred == 0) {
              balance = selectBankBalance(
                balances,
                items,
                context.currency,
                serverTime,
                hasVerifiedOpening: context.hasOpeningBalance,
                completeHistory:
                    strategy == BankingHistoryStrategy.longest &&
                    dateFrom == null &&
                    !coverageGap &&
                    !extendedIncomplete,
              );
            }
            zeroWithoutAnchor =
                items.isNotEmpty &&
                booked.isEmpty &&
                hasUnanchoredZeroBookedBalance(balances, context.currency);
            available = selectAvailableSnapshot(
              balances,
              context.currency,
              balanceReadAt,
            );
          } on BankingException catch (error) {
            if (error.failure == BankingFailure.rateLimited &&
                booked.isNotEmpty) {
              if (error.retryAfter case final delay?) {
                await _saveCooldown(context, interactive, delay);
              }
              balanceRateLimited = true;
              warnings.add('api_rateLimited');
            } else if (error.failure != BankingFailure.unavailable &&
                error.failure != BankingFailure.invalidResponse) {
              rethrow;
            }
            balanceReadFailed = true;
            warnings.add('bank_balance_fetch_failed');
          }
          final extended = (BankingHistoryStrategy.longest, null);
          final hasBookedTransactions = booked.isNotEmpty;
          if (!hasBookedTransactions &&
              balance == null &&
              context.revision == 0 &&
              available == null &&
              !zeroWithoutAnchor &&
              deferred == 0) {
            return failure(
              accountId,
              BankSyncStatus.partial,
              'initial_balance_unverified',
            );
          }
          if (balance == null) {
            warnings.add(
              available != null
                  ? 'available_balance_used'
                  : context.hasOpeningBalance
                  ? 'no_comparable_booked_balance'
                  : 'bank_balance_unavailable',
            );
          }
          final batch = _SyncBatch(
            items: items,
            serverTime: serverTime,
            strategy: strategy,
            from: dateFrom,
            balance: balance,
            available: available,
            deferred: deferred,
            coverageGap: coverageGap,
            balanceRateLimited: balanceRateLimited,
            warnings: List.of(warnings),
          );
          final retained = recent;
          if (retained != null) {
            final byKey = {for (final item in items) item.key: item};
            if (items.isEmpty ||
                deferred > 0 ||
                retained.items.any((item) {
                  final extendedItem = byKey[item.key];
                  return extendedItem == null ||
                      extendedItem.status != item.status ||
                      extendedItem.fingerprintKey != item.fingerprintKey;
                })) {
              if (recentCanApply) {
                return await apply(retained, historyIncomplete: true);
              }
              throw const BankSyncIntegrityException('balance_mismatch');
            }
          }
          if (items.isEmpty && canRetryRecent()) {
            strategy = BankingHistoryStrategy.standard;
            dateFrom = recentFrom;
            extendedIncomplete = true;
            continue;
          }
          if (!extendedIncomplete &&
              deferred == 0 &&
              balance == null &&
              !balanceReadFailed &&
              context.hasOpeningBalance &&
              dateFrom != null &&
              triedHistory.length < _maxHistoryAttempts &&
              !triedHistory.contains(extended)) {
            recent = batch;
            recentCanApply = true;
            (strategy, dateFrom) = extended;
            warnings
              ..clear()
              ..add('extended_history_recovery');
            continue;
          }
          try {
            return await apply(
              batch,
              historyIncomplete: extendedIncomplete || initialHistoryIncomplete,
            );
          } on BankSyncIntegrityException catch (error) {
            if (dateFrom == null ||
                error.code != 'balance_mismatch' ||
                triedHistory.length >= _maxHistoryAttempts ||
                triedHistory.contains(extended)) {
              rethrow;
            }
            recent = batch;
            recentCanApply = false;
            (strategy, dateFrom) = extended;
            warnings
              ..clear()
              ..add('extended_history_recovery');
          }
        } on BankSyncIntegrityException catch (error) {
          if (!const {
            'page_limit',
            'record_limit',
            'continuation_cycle',
            'missing_server_clock',
            'server_clock_changed',
          }.contains(error.code)) {
            rethrow;
          }
          if (recentCanApply && recent != null) {
            return await apply(recent, historyIncomplete: true);
          }
          if (!canRetryRecent()) rethrow;
          strategy = BankingHistoryStrategy.standard;
          dateFrom = recentFrom;
          extendedIncomplete = true;
        } on BankingException catch (error) {
          if (recentCanApply &&
              recent != null &&
              error.failure == BankingFailure.rateLimited) {
            if (error.retryAfter case final delay?) {
              await _saveCooldown(context, interactive, delay);
            }
            return await apply(recent, historyIncomplete: true);
          }
          if (recentCanApply &&
              recent != null &&
              error.failure == BankingFailure.rejected) {
            return await apply(recent, historyIncomplete: true);
          }
          if (!const {
            BankingFailure.unavailable,
            BankingFailure.invalidResponse,
            BankingFailure.unsupportedHistoryPeriod,
          }.contains(error.failure)) {
            rethrow;
          }
          if (recentCanApply && recent != null) {
            return await apply(recent, historyIncomplete: true);
          }
          if (!canRetryRecent()) rethrow;
          strategy = BankingHistoryStrategy.standard;
          dateFrom = recentFrom;
          extendedIncomplete = true;
        } on TimeoutException {
          if (!recentCanApply || recent == null) rethrow;
          return await apply(recent, historyIncomplete: true);
        }
      }
    } on BankSyncIntegrityException catch (error) {
      return failure(
        accountId,
        const {
              'page_limit',
              'record_limit',
              'continuation_cycle',
              'missing_server_clock',
              'server_clock_changed',
            }.contains(error.code)
            ? BankSyncStatus.retryableFailure
            : BankSyncStatus.partial,
        error.code,
      );
    } on BankingException catch (error) {
      final retryAfter = error.retryAfter;
      if (error.failure == BankingFailure.rateLimited &&
          retryAfter != null &&
          startedContext != null) {
        await _saveCooldown(startedContext, interactive, retryAfter);
      }
      if (startedContext != null) {
        var status = switch (error.failure) {
          BankingFailure.connectionExpired => BankConnectionStatus.expired,
          BankingFailure.connectionRevoked || BankingFailure.connectionClosed =>
            BankConnectionStatus.reauthRequired,
          _ => null,
        };
        if (error.failure == BankingFailure.notFound) {
          status = await _confirmedConsentFailure(startedContext);
        }
        if (status != null) {
          await _repository.markConsentFailure(startedContext, status);
        }
      }
      return failure(
        accountId,
        error.isRetryable
            ? BankSyncStatus.retryableFailure
            : BankSyncStatus.terminalFailure,
        error.failure == BankingFailure.notFound
            ? 'account_not_found'
            : 'api_${error.failure.name}',
      );
    } on TimeoutException {
      return failure(
        accountId,
        BankSyncStatus.retryableFailure,
        'operation_timeout',
      );
    } on FormatException {
      return failure(
        accountId,
        BankSyncStatus.partial,
        'invalid_or_changed_sync_context',
      );
    } on TypeError {
      return failure(
        accountId,
        BankSyncStatus.partial,
        'invalid_response_schema',
      );
    } on DatabaseException {
      return failure(
        accountId,
        BankSyncStatus.retryableFailure,
        'database_commit_failed',
      );
    } finally {
      watch.stop();
    }
  }

  Future<BankConnectionStatus?> _confirmedConsentFailure(
    BankSyncContext context,
  ) async {
    final consent = _consent;
    if (consent == null) return null;
    try {
      final reference = BankingConnectionReference(
        providerId: context.connection.providerId,
        remoteId: context.connection.remoteConnectionId!,
      );
      final connection = await consent.getConnection(reference);
      if (connection.reference != reference) return null;
      return switch (connection.status) {
        BankingConnectionStatus.expired => BankConnectionStatus.expired,
        BankingConnectionStatus.cancelled ||
        BankingConnectionStatus.closed ||
        BankingConnectionStatus.invalid ||
        BankingConnectionStatus.revoked => BankConnectionStatus.reauthRequired,
        _ => null,
      };
    } on BankingException catch (error) {
      return switch (error.failure) {
        BankingFailure.connectionExpired => BankConnectionStatus.expired,
        BankingFailure.notFound ||
        BankingFailure.connectionRevoked ||
        BankingFailure.connectionClosed => BankConnectionStatus.reauthRequired,
        _ => null,
      };
    } catch (_) {
      // An inconclusive session check must not invalidate the other accounts.
      return null;
    }
  }
}

class _SyncBatch {
  final List<BankRemoteTransaction> items;
  final DateTime serverTime;
  final BankingHistoryStrategy strategy;
  final DateTime? from;
  final BankBalanceSnapshot? balance;
  final BankBalanceSnapshot? available;
  final int deferred;
  final bool coverageGap;
  final bool balanceRateLimited;
  final List<String> warnings;

  const _SyncBatch({
    required this.items,
    required this.serverTime,
    required this.strategy,
    required this.from,
    required this.balance,
    required this.available,
    required this.deferred,
    required this.coverageGap,
    required this.balanceRateLimited,
    required this.warnings,
  });
}
