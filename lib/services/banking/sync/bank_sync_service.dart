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
  final Map<(int, String?, String?, bool), Duration> _rateLimitedUntil = {};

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
      final money = selectAvailableBalance(balances, context.currency);
      if (money != null) {
        await _repository.saveAvailableBalance(
          context,
          BankBalanceSnapshot(money, readAt),
        );
      }
      return money;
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
    if (cached != null) return cached > elapsed ? cached - elapsed : null;
    final persisted = await _repository.readCooldown(context, interactive);
    final remaining = persisted?.difference(_clock().toUtc());
    if (remaining == null || remaining <= Duration.zero) return null;
    _rateLimitedUntil[key] = elapsed + remaining;
    return remaining;
  }

  Future<void> _saveCooldown(
    BankSyncContext context,
    bool interactive,
    Duration delay,
  ) async {
    final key = _cooldownKey(context, interactive);
    final until = (_elapsedOverride?.call() ?? _monotonic.elapsed) + delay;
    if ((_rateLimitedUntil[key] ?? Duration.zero) >= until) return;
    _rateLimitedUntil[key] = until;
    try {
      await _repository.saveCooldown(
        context,
        interactive,
        _clock().toUtc().add(delay),
      );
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

  List<BankRemoteTransaction> _resolveBatchIdentities(
    List<BankRemoteTransaction> items,
  ) {
    final groups = <String, List<BankRemoteTransaction>>{};
    for (final item in items) {
      (groups[item.key] ??= []).add(item);
    }
    final resolved = <BankRemoteTransaction>[];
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
      throw const BankSyncIntegrityException('ambiguous_transaction_identity');
    }
    return resolved;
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

  Future<BankSyncResult> _failure(
    int id,
    BankSyncStatus status,
    String warning, {
    int rejected = 0,
  }) async {
    final result = BankSyncResult(
      accountId: id,
      status: status,
      rejected: rejected,
      warnings: [warning],
    );
    try {
      await _repository.recordFailure(result);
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
        return _failure(
          accountId,
          BankSyncStatus.terminalFailure,
          'consent_or_credentials_unavailable',
        );
      }
      final scale = BankMoney.scales[context.currency];
      if (scale == null || scale > 2) {
        return _failure(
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
        return _failure(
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
        return _failure(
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
        return _failure(
          accountId,
          BankSyncStatus.terminalFailure,
          'account_identity_mismatch',
        );
      }
      if (details.currency != context.currency) {
        return _failure(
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
        return _failure(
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
      final triedHistory = <(BankingHistoryStrategy, DateTime?)>{};
      while (true) {
        triedHistory.add((strategy, dateFrom));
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
            return _failure(
              accountId,
              BankSyncStatus.retryableFailure,
              'page_limit',
            );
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
            serverTime ??= page.serverTime;
            if (page.serverTime!.difference(serverTime!).abs() >
                limits.timeout + const Duration(minutes: 1)) {
              return _failure(
                accountId,
                BankSyncStatus.retryableFailure,
                'server_clock_changed',
              );
            }
          }
          rawCount +=
              page.rawRecords ??
              (page.transactions.length + page.rejectedRecords);
          if (rawCount > limits.records) {
            return _failure(
              accountId,
              BankSyncStatus.retryableFailure,
              'record_limit',
            );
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
            return _failure(
              accountId,
              BankSyncStatus.retryableFailure,
              'continuation_cycle',
            );
          }
        }
        if (serverTime != null) {
          final serverDay = DateTime.utc(
            serverTime.year,
            serverTime.month,
            serverTime.day,
          );
          rejected += fetched
              .where(
                (item) => item.status == 'BOOK' && item.date.isAfter(serverDay),
              )
              .length;
        }
        if (rejected > 0) {
          return _failure(
            accountId,
            BankSyncStatus.partial,
            'invalid_financial_records',
            rejected: rejected,
          );
        }
        final items = _resolveBatchIdentities(fetched);
        if (deferred > 0) warnings.add('undated_booked_records');
        if (context.checkpoint != null &&
            items.isNotEmpty &&
            !items.any((item) => !item.date.isAfter(context.checkpoint!))) {
          warnings.add('history_overlap_missing');
        }
        final balanceReadAt = _clock().toUtc();
        BankBalanceSnapshot? balance;
        BankMoney? available;
        var balanceReadFailed = false;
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
            );
          }
          available = selectAvailableBalance(balances, context.currency);
        } on BankingException catch (error) {
          if (!context.hasOpeningBalance ||
              error.failure != BankingFailure.unavailable) {
            rethrow;
          }
          balanceReadFailed = true;
          warnings.add('bank_balance_fetch_failed');
        }
        final extended = (BankingHistoryStrategy.longest, null);
        if (deferred == 0 &&
            balance == null &&
            !balanceReadFailed &&
            context.hasOpeningBalance &&
            dateFrom != null &&
            triedHistory.length < _maxHistoryAttempts &&
            !triedHistory.contains(extended)) {
          (strategy, dateFrom) = extended;
          warnings.add('extended_history_recovery');
          continue;
        }
        final hasBookedTransactions = items.any(
          (item) => item.status == 'BOOK',
        );
        if (!hasBookedTransactions && balance != null) {
          warnings.add('empty_account_history_unverified');
        }
        if (balance == null) {
          if (!hasBookedTransactions &&
              context.revision == 0 &&
              available == null &&
              deferred == 0) {
            return _failure(
              accountId,
              BankSyncStatus.partial,
              'initial_balance_unverified',
            );
          }
          warnings.add(
            available != null
                ? 'available_balance_used'
                : context.hasOpeningBalance
                ? 'no_comparable_booked_balance'
                : 'bank_balance_unavailable',
          );
        }
        if (serverTime == null) {
          return _failure(
            accountId,
            BankSyncStatus.retryableFailure,
            'missing_server_clock',
          );
        }
        if (context.connection.validUntil == null ||
            !context.connection.validUntil!.isAfter(serverTime)) {
          await _repository.markConsentFailure(
            context,
            BankConnectionStatus.expired,
          );
          return _failure(
            accountId,
            BankSyncStatus.terminalFailure,
            'consent_expired',
          );
        }
        if (watch.elapsed >= limits.timeout) {
          throw TimeoutException('Sync deadline');
        }
        final latestAuthorization = await _readContext();
        if (latestAuthorization.providerId != authorization.providerId ||
            latestAuthorization.applicationId != authorization.applicationId) {
          return _failure(
            accountId,
            BankSyncStatus.terminalFailure,
            'credentials_changed',
          );
        }
        try {
          return await _repository.commit(
            context,
            items,
            serverTime: serverTime,
            strategy: strategy == BankingHistoryStrategy.longest
                ? 'longest'
                : 'default',
            requestedFrom: dateFrom,
            requiredPsuHeaders: requiredHeaders,
            balance: balance,
            primaryIdentificationHash: primary,
            deferredRecords: deferred,
            availableBalance: available == null
                ? null
                : BankBalanceSnapshot(available, balanceReadAt),
            warnings: warnings,
          );
        } on BankSyncIntegrityException catch (error) {
          if (dateFrom == null ||
              error.code != 'balance_mismatch' ||
              triedHistory.length >= _maxHistoryAttempts ||
              triedHistory.contains(extended)) {
            rethrow;
          }
          // A booked balance mismatch can expose a correction outside the overlap.
          dateFrom = null;
          strategy = BankingHistoryStrategy.longest;
          warnings
            ..clear()
            ..add('extended_history_recovery');
        }
      }
    } on BankSyncIntegrityException catch (error) {
      return _failure(accountId, BankSyncStatus.partial, error.code);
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
      return _failure(
        accountId,
        error.isRetryable
            ? BankSyncStatus.retryableFailure
            : BankSyncStatus.terminalFailure,
        error.failure == BankingFailure.notFound
            ? 'account_not_found'
            : 'api_${error.failure.name}',
      );
    } on TimeoutException {
      return _failure(
        accountId,
        BankSyncStatus.retryableFailure,
        'operation_timeout',
      );
    } on FormatException {
      return _failure(
        accountId,
        BankSyncStatus.partial,
        'invalid_or_changed_sync_context',
      );
    } on TypeError {
      return _failure(
        accountId,
        BankSyncStatus.partial,
        'invalid_response_schema',
      );
    } on DatabaseException {
      return _failure(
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
