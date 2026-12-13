import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sossoldi/services/banking/sync/bank_sync_result.dart';
import 'package:sossoldi/services/banking/sync/bank_sync_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../support/bank_sync_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late BankSyncHarness h;

  setUp(() async {
    h = BankSyncHarness(databaseFactoryFfi);
    await h.open();
    addTearDown(h.close);
  });

  void advance({int day = 9, int hour = 12}) {
    h.serverTime = h.localTime = DateTime.utc(2026, 9, day, hour);
    h.requests.clear();
  }

  Future<void> seed() async {
    expect((await h.service.syncAccount(1)).inserted, 1);
    advance();
  }

  final recent = bankRecord(
    reference: 'recent-valid',
    date: '2026-09-08',
    amount: '10',
  );
  Future<Map<String, Object?>> audit() async =>
      (await h.db.query('bankSyncAudit')).single;

  test(
    'empty extended history preserves and applies the valid recent feed once',
    () async {
      await seed();
      final before = await h.state();
      h.balanceType = 'ITAV';
      final strategies = <String?>[];
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions')) return null;
        final strategy = request.url.queryParameters['strategy'];
        strategies.add(strategy);
        return h.response({
          'transactions': strategy == 'longest' ? [] : [bankRecord(), recent],
        });
      };
      for (final day in [9, 10]) {
        advance(day: day);
        final result = await h.service.syncAccount(1);
        final state = await h.state();
        expect(result.status, BankSyncStatus.partial);
        expect(result.warnings, contains('extended_history_incomplete'));
        expect(state['checkpoint'], before['checkpoint']);
        expect(state['completedAt'], before['completedAt']);
        expect(state['fullHistoryAt'], before['fullHistoryAt']);
        expect(await h.transactions(), hasLength(2));
      }
      expect(strategies, [null, 'longest', null, 'longest']);
    },
  );

  test(
    'a page limit in optional history preserves the complete recent feed',
    () async {
      await seed();
      final before = await h.state();
      final pageLimit = const BankSyncLimits().pages;
      var extendedPages = 0;
      var recentPages = 0;
      h.balanceType = 'ITAV';
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions')) return null;
        final extended = request.url.queryParameters['strategy'] == 'longest';
        if (!extended) {
          recentPages++;
          return h.response({
            'transactions': [bankRecord(), recent],
          });
        }
        extendedPages++;
        return h.response({
          'transactions': extendedPages == 1 ? [bankRecord(), recent] : [],
          'continuation_key': 'older-page-$extendedPages',
        });
      };
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.partial);
      expect(result.warnings, contains('extended_history_incomplete'));
      expect((await h.state())['checkpoint'], before['checkpoint']);
      expect(await h.transactions(), hasLength(2));
      expect(recentPages, 1);
      expect(extendedPages, pageLimit);
    },
  );

  test(
    'an undated anonymous posting preserves existing rows and valid siblings',
    () async {
      final anonymous = bankRecord(
        reference: null,
        id: 'opaque-a',
        amount: '10',
      );
      h.pages = [
        [bankRecord(), anonymous],
      ];
      h.balance = '222.75';
      expect((await h.service.syncAccount(1)).inserted, 2);
      final before = await h.state();
      advance();
      final undated = {...anonymous}..remove('booking_date');
      h.pages = [
        [bankRecord(), undated, recent],
      ];
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.partial);
      expect(result.warnings, contains('undated_booked_records'));
      expect((await h.state())['checkpoint'], before['checkpoint']);
      expect(await h.transactions(), hasLength(3));
    },
  );

  for (final status in ['CNCL', 'RJCT']) {
    test(
      '$status with a reused reference preserves the unrelated booked projection',
      () async {
        await seed();
        h.balanceType = 'ITAV';
        h.balance = '232.75';
        h.pages = [
          [
            bankRecord(
              id: 'another-id',
              status: status,
              amount: '9',
              date: '2026-09-08',
              note: 'Unrelated request',
            ),
          ],
        ];
        final result = await h.service.syncAccount(1);
        expect(result.status, BankSyncStatus.partial);
        expect(result.cancelled, 0);
        expect(await h.transactions(), hasLength(1));
        final remote = (await h.db.query('bankRemoteTransaction')).single;
        expect(remote['remoteStatus'], 'BOOK');
        expect(remote['bankNote'], 'Synthetic purchase');
        expect(await h.total(), closeTo(232.75, 0.000001));
      },
    );
  }

  test(
    'a matching balance never authorizes rewriting contradictory postings',
    () async {
      h.pages = [
        [
          bankRecord(reference: 'borrowed-1', amount: '20', id: 'old-debit'),
          bankRecord(
            reference: 'borrowed-2',
            amount: '20',
            indicator: 'CRDT',
            id: 'old-credit',
          ),
        ],
      ];
      h.balanceMarker = 'borrowed-2';
      expect((await h.service.syncAccount(1)).inserted, 2);
      final before = await h.transactions();
      advance();
      h.pages = [
        [
          bankRecord(
            reference: 'borrowed-1',
            amount: '50',
            id: 'new-debit',
            date: '2026-09-08',
          ),
          bankRecord(
            reference: 'borrowed-2',
            amount: '50',
            indicator: 'CRDT',
            id: 'new-credit',
            date: '2026-09-08',
          ),
        ],
      ];
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.partial);
      expect(result.updated, 0);
      expect(result.inserted, 0);
      final after = await h.transactions();
      expect(after.map((row) => row['id']), before.map((row) => row['id']));
      expect(after.map((row) => row['amount']), [20, 20]);
      expect(await h.total(), closeTo(232.75, 0.000001));
    },
  );

  test(
    'an available balance with an older source timestamp preserves the newer value',
    () async {
      h.balanceType = 'ITAV';
      h.balance = '240.00';
      h.balanceTime = DateTime.utc(2026, 9, 7, 11);
      await seed();
      final initial = (await h.db.query('bankAccount')).single;
      expect(initial['availableBalance'], 240);
      h.resetService();
      h.balanceTime = DateTime.utc(2026, 9, 6, 11);
      h.balance = '180.00';
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.noChange);
      final after = (await h.db.query('bankAccount')).single;
      expect(after['availableBalance'], 240);
      expect(
        after['availableBalanceReadAt'],
        initial['availableBalanceReadAt'],
      );
    },
  );

  test(
    'a more precise same-day booked balance does not regress the sync',
    () async {
      h.pages = [
        [bankRecord(date: '2026-09-07')],
      ];
      var precise = false;
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/balances')) return null;
        return h.response({
          'balances': [
            {
              'name': 'Booked',
              'balance_type': 'ITBD',
              'balance_amount': {'amount': '232.75', 'currency': 'EUR'},
              'reference_date': '2026-09-07',
              'last_committed_transaction': 'ref-1',
              if (precise) 'last_change_date_time': '2026-09-07T11:00:00Z',
            },
          ],
        });
      };
      expect((await h.service.syncAccount(1)).inserted, 1);
      final before = await h.state();
      expect(before['balanceAt'], '2026-09-07T12:00:00.000Z');
      precise = true;
      for (final hour in [13, 14]) {
        advance(day: 7, hour: hour);
        final result = await h.service.syncAccount(1);
        expect(result.status, BankSyncStatus.noChange);
        expect(result.warnings, isEmpty);
        expect(
          (await h.state())['balanceObservedAt'],
          '2026-09-07T11:00:00.000Z',
        );
      }
    },
  );

  test(
    'JSON numeric compatibility validates the original decimal precision',
    () async {
      await seed();
      final before = await h.state();
      const amount = '10.0000000000000001';
      var numeric = false;
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions')) return null;
        final wire = h.response({
          'transactions': [
            bankRecord(),
            bankRecord(
              reference: 'precise',
              date: '2026-09-08',
              amount: amount,
            ),
          ],
        });
        if (!numeric) return wire;
        return http.Response(
          wire.body.replaceFirst('"$amount"', amount),
          200,
          headers: wire.headers,
        );
      };
      final exact = await h.service.syncAccount(1);
      expect(exact.status, BankSyncStatus.partial);
      expect(exact.warnings, ['invalid_financial_records']);
      expect(await h.state(), before);
      numeric = true;
      h.balanceMarker = 'precise';
      h.balance = '222.75';
      final rounded = await h.service.syncAccount(1);
      expect(rounded.status, BankSyncStatus.partial);
      expect(rounded.warnings, ['invalid_financial_records']);
      expect(await h.transactions(), hasLength(1));
    },
  );

  test('obsolete sync preserves the latest success in the audit', () async {
    await seed();
    final entered = Completer<void>();
    final blocked = Completer<http.Response>();
    h.intercept = (request) async {
      if (!request.url.path.endsWith('/transactions') || entered.isCompleted) {
        return null;
      }
      entered.complete();
      return blocked.future;
    };
    final old = h.service.syncAccount(1);
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      h.resetService();
      h.pages = [
        [bankRecord(), recent],
      ];
      h.balance = '222.75';
      h.balanceMarker = 'recent-valid';
      expect((await h.service.syncAccount(1)).inserted, 1);
      expect((await audit())['status'], 'success');
      final settled = await h.state();
      blocked.complete(
        h.response({
          'transactions': [bankRecord()],
        }),
      );
      final obsolete = await old;
      expect(obsolete.status, BankSyncStatus.partial);
      expect(obsolete.warnings, ['invalid_or_changed_sync_context']);
      expect((await audit())['status'], 'success');
      expect(await h.state(), settled);
      expect(await h.transactions(), hasLength(2));
    } finally {
      if (!blocked.isCompleted) {
        blocked.complete(h.response({'transactions': []}));
      }
      await old;
    }
  });

  test(
    'an old network failure cannot replace an audit-only partial sync',
    () async {
      await seed();
      final entered = Completer<void>();
      final blocked = Completer<http.Response>();
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions') ||
            entered.isCompleted) {
          return null;
        }
        entered.complete();
        return blocked.future;
      };
      final old = h.service.syncAccount(1);
      try {
        await entered.future.timeout(const Duration(seconds: 5));
        h.resetService();
        h.pages = [
          [
            bankRecord(),
            bankRecord(reference: 'undated')..remove('booking_date'),
          ],
        ];
        final before = await h.state();
        final partial = await h.service.syncAccount(1);
        expect(partial.warnings, contains('undated_booked_records'));
        expect(await h.state(), before);
        final currentAudit = await audit();

        blocked.complete(h.response({}, status: 401));
        expect((await old).warnings, ['api_authentication']);
        expect(await audit(), currentAudit);
      } finally {
        if (!blocked.isCompleted) {
          blocked.complete(h.response({'transactions': []}));
        }
        await old;
      }
    },
  );
  test(
    'a dated closing balance can reconcile a verified opening without a marker',
    () async {
      await seed();
      h.pages = [
        [bankRecord(), recent],
      ];
      h.intercept = (request) async => request.url.path.endsWith('/balances')
          ? h.response({
              'balances': [
                {
                  'name': 'Booked closing balance',
                  'balance_type': 'CLBD',
                  'balance_amount': {'amount': '222.75', 'currency': 'EUR'},
                  'reference_date': '2026-09-08',
                },
              ],
            })
          : null;
      final result = await h.service.syncAccount(1);
      expect(result.inserted, 1);
      expect(
        (await h.state())['balanceReferenceDay'],
        '2026-09-08T00:00:00.000Z',
      );
      expect((await h.state())['balanceMinor'], '22275');
      expect(await h.total(), 222.75);
    },
  );
}
