import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sossoldi/services/banking/enable_banking/enable_banking_api.dart';
import 'package:sossoldi/services/banking/enable_banking/enable_banking_auth.dart';
import 'package:sossoldi/services/banking/enable_banking/enable_banking_config.dart';
import 'package:sossoldi/services/banking/enable_banking/enable_banking_credentials_service.dart';
import 'package:sossoldi/services/banking/enable_banking/enable_banking_credentials_store.dart';
import 'package:sossoldi/services/banking/enable_banking/enable_banking_exception.dart';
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

  void at(DateTime instant, {Duration? elapsed}) {
    h.localTime = h.serverTime = instant;
    if (elapsed != null) h.elapsed = elapsed;
    h.requests.clear();
  }

  Future<void> seed() async {
    expect((await h.service.syncAccount(1)).inserted, 1);
    at(DateTime.utc(2026, 9, 9, 12));
  }

  test(
    'disjoint history imports safe rows without advancing across the gap',
    () async {
      await seed();
      at(DateTime.utc(2026, 10, 15, 12));
      h.balanceType = 'ITAV';
      h.pages = [
        [bankRecord(reference: 'october', date: '2026-10-14', amount: '10')],
      ];
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.partial);
      expect(result.warnings, contains('history_overlap_missing'));
      final state = await h.state();
      expect(state['checkpoint'], startsWith('2026-09-06'));
      expect(state['completedAt'], startsWith('2026-09-07'));
      expect(state['fullHistoryAt'], startsWith('2026-09-07'));
      expect(state['historyFrom'], startsWith('2026-09-06'));
      expect(state['historyThrough'], startsWith('2026-09-06'));
      expect(await h.transactions(), hasLength(2));
    },
  );

  test(
    'a recent fallback leaves an older uncovered interval incomplete',
    () async {
      await seed();
      at(DateTime.utc(2026, 10, 15, 12));
      h.balanceType = 'ITAV';
      h.pages = [
        [
          bankRecord(
            reference: 'recent-only',
            date: '2026-10-14',
            amount: '10',
          ),
        ],
      ];
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions')) return null;
        if (request.url.queryParameters['strategy'] == 'longest') {
          return h.response({'error': 'PERIOD_INVALID'}, status: 422);
        }
        return null;
      };
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.partial);
      expect(
        result.warnings,
        containsAll(['shorter_history_fallback', 'history_overlap_missing']),
      );
      expect((await h.state())['checkpoint'], startsWith('2026-09-06'));
      expect((await h.state())['completedAt'], startsWith('2026-09-07'));
    },
  );

  test(
    'an empty unanchored first feed cannot freeze the opening at zero',
    () async {
      h.pages = [[]];
      h.balance = '0.00';
      h.balanceMarker = null;
      final first = await h.service.syncAccount(1);
      expect(first.warnings, contains('initial_balance_unverified'));
      expect(await h.db.query('bankSyncState'), isEmpty);
      at(DateTime.utc(2026, 9, 9, 12));
      h.pages = [
        [bankRecord()],
      ];
      h.balance = '232.75';
      h.balanceMarker = 'ref-1';
      final second = await h.service.syncAccount(1);
      expect(second.status, BankSyncStatus.success);
      expect(second.inserted, 1);
      expect(await h.transactions(), hasLength(1));
      expect((await h.state())['openingMinor'], '30589');
    },
  );

  test(
    'a changed description on an anonymous posting leaves unrelated postings importable',
    () async {
      h.balanceType = 'ITAV';
      h.pages = [
        [bankRecord(reference: null)],
      ];
      await seed();
      final before = await h.state();
      h.pages = [
        [
          bankRecord(
            reference: null,
            id: 'opaque-new',
            note: 'Refined merchant description',
          ),
          bankRecord(reference: 'new-valid', date: '2026-09-08'),
        ],
      ];
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.partial);
      expect(result.warnings, contains('ambiguous_transaction_identity'));
      expect(await h.transactions(), hasLength(2));
      expect((await h.state())['checkpoint'], before['checkpoint']);
    },
  );

  test(
    'duplicate references are isolated from independent booked postings',
    () async {
      await seed();
      final before = await h.state();
      h.pages = [
        [
          bankRecord(reference: 'dup', date: '2026-09-08', amount: '10'),
          bankRecord(reference: 'dup', date: '2026-09-08', amount: '20'),
          bankRecord(
            reference: 'independent',
            date: '2026-09-08',
            amount: '30',
          ),
        ],
      ];
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.partial);
      expect(result.warnings, contains('ambiguous_transaction_identity'));
      expect(await h.transactions(), hasLength(2));
      expect((await h.state())['checkpoint'], before['checkpoint']);
    },
  );

  test(
    'an unrelated malformed balance cannot block a usable booked balance',
    () async {
      await seed();
      h.pages = [
        [bankRecord(reference: 'new-valid', date: '2026-09-08', amount: '10')],
      ];
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/balances')) return null;
        return h.response({
          'balances': [
            {
              'name': 'Booked',
              'balance_amount': {'currency': 'EUR', 'amount': '222.75'},
              'balance_type': 'ITBD',
              'reference_date': '2026-09-09',
              'last_committed_transaction': 'new-valid',
            },
            {
              'name': 'Unrelated',
              'balance_amount': {'currency': 'USD', 'amount': '1'},
              'balance_type': 'OTHR',
              'reference_date': 'invalid',
            },
          ],
        });
      };
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.success);
      expect(result.inserted, 1);
      expect(await h.transactions(), hasLength(2));
    },
  );

  test(
    'on first import a temporary balance error leaves the opening unverified',
    () async {
      h.intercept = (request) async => request.url.path.endsWith('/balances')
          ? h.response({'error': 'ASPSP_ERROR'}, status: 503)
          : null;
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.success);
      expect(result.warnings, contains('bank_balance_fetch_failed'));
      expect(await h.transactions(), hasLength(1));
      expect((await h.state())['openingMinor'], isNull);
    },
  );

  test(
    'a balance rate limit preserves a fully retrieved transaction feed',
    () async {
      h.intercept = (request) async => request.url.path.endsWith('/balances')
          ? h.response({}, status: 429, headers: {'retry-after': '600'})
          : null;

      final result = await h.service.syncAccount(1);

      expect(result.inserted, 1);
      expect(result.status, BankSyncStatus.partial);
      expect(
        result.warnings,
        containsAll(['bank_balance_fetch_failed', 'api_rateLimited']),
      );
      expect((await h.state())['openingMinor'], isNull);
      expect((await h.state())['completedAt'], isNull);
      h.resetService();
      h.requests.clear();
      final retry = await h.service.syncAccount(1);
      expect(retry.warnings, ['api_rateLimited']);
      expect(h.requests, isEmpty);
      expect(await h.transactions(), hasLength(1));
    },
  );

  test(
    'initial default history imports provisionally until longest succeeds',
    () async {
      h.intercept = (request) async =>
          request.url.queryParameters['strategy'] == 'longest'
          ? h.response({'error': 'WRONG_TRANSACTIONS_PERIOD'}, status: 422)
          : null;

      final initial = await h.service.syncAccount(1);

      expect(initial.status, BankSyncStatus.partial);
      expect(initial.inserted, 1);
      expect(initial.warnings, contains('extended_history_incomplete'));
      final first = (await h.transactions()).single;
      expect((await h.state())['openingMinor'], isNull);
      expect((await h.state())['checkpoint'], isNull);

      at(DateTime.utc(2026, 9, 9, 12));
      h.intercept = null;
      h.pages = [
        [
          bankRecord(),
          bankRecord(reference: 'older', date: '2026-08-20', amount: '10'),
        ],
      ];
      final recovered = await h.service.syncAccount(1);
      expect(recovered.status, BankSyncStatus.success);
      expect(recovered.inserted, 1);
      expect((await h.transactions()).first, first);
      expect((await h.state())['openingMinor'], '31589');
      expect(await h.total(), closeTo(232.75, 0.000001));
    },
  );

  test(
    'longest can recover a legacy opening anchored to a shorter prefix',
    () async {
      await seed();
      await h.db.update('bankSyncState', {
        'fullHistoryAt': null,
        'strategy': 'default',
      });
      final first = (await h.transactions()).single;
      h.pages = [
        [
          bankRecord(),
          bankRecord(reference: 'older', date: '2026-08-20', amount: '10'),
        ],
      ];

      final result = await h.service.syncAccount(1);

      expect(result.inserted, 1);
      expect((await h.transactions()).first, first);
      expect((await h.state())['openingMinor'], '31589');
      expect(await h.total(), closeTo(232.75, 0.000001));
    },
  );

  test(
    'an extended prefix can reconcile even when longest succeeded before',
    () async {
      await seed();
      final first = (await h.transactions()).single;
      h.pages = [
        [
          bankRecord(),
          bankRecord(reference: 'older', date: '2026-08-20', amount: '10'),
        ],
      ];
      h.balance = '231.75';

      final mismatch = await h.service.syncAccount(1);
      expect(mismatch.status, BankSyncStatus.partial);
      expect(mismatch.warnings, contains('balance_mismatch'));
      expect(await h.transactions(), [first]);
      expect((await h.state())['openingMinor'], '30589');

      h.balance = '232.75';
      final recovered = await h.service.syncAccount(1);
      expect(recovered.inserted, 1);
      expect((await h.transactions()).first, first);
      expect((await h.state())['openingMinor'], '31589');
      expect(await h.total(), closeTo(232.75, 0.000001));
    },
  );

  test(
    'an available balance cannot validate an extension of the booked opening',
    () async {
      await seed();
      final earlier = bankRecord(
        reference: 'older',
        date: '2026-08-20',
        amount: '10',
      );
      final newer = bankRecord(
        reference: 'newer',
        date: '2026-09-08',
        amount: '20',
      );
      h.pages = [
        [bankRecord(), earlier, newer],
      ];
      h.balanceType = 'ITAV';
      h.balance = '212.75';

      final provisional = await h.service.syncAccount(1);
      expect(provisional.status, BankSyncStatus.partial);
      expect(provisional.inserted, 1);
      expect(provisional.warnings, contains('earlier_history_unverified'));
      expect((await h.state())['historyFrom'], startsWith('2026-09-06'));
      expect(await h.total(), closeTo(212.75, 0.000001));

      h.balanceType = 'ITBD';
      h.balanceMarker = 'newer';
      final recovered = await h.service.syncAccount(1);
      expect(recovered.inserted, 1);
      expect((await h.state())['historyFrom'], startsWith('2026-08-20'));
      expect((await h.state())['openingMinor'], '31589');
      expect(await h.total(), closeTo(212.75, 0.000001));
    },
  );

  test(
    'an unusable future value date does not block unrelated booked items',
    () async {
      final futureDate = bankRecord(reference: 'future', date: '2026-09-10')
        ..remove('booking_date')
        ..['value_date'] = '2026-09-10';
      h.pages = [
        [bankRecord(), futureDate],
      ];

      final result = await h.service.syncAccount(1);

      expect(result.status, BankSyncStatus.partial);
      expect(result.inserted, 1);
      expect(result.rejected, 1);
      expect(result.warnings, contains('future_booked_records'));
      expect((await h.state())['checkpoint'], isNull);
      expect((await h.state())['openingMinor'], isNull);
    },
  );

  test(
    'a dated closing balance can establish the opening after complete history',
    () async {
      h.intercept = (request) async => request.url.path.endsWith('/balances')
          ? h.response({
              'balances': [
                {
                  'name': 'Accounting balance',
                  'balance_amount': {'amount': '232.75', 'currency': 'EUR'},
                  'balance_type': 'CLBD',
                  'reference_date': '2026-09-06',
                },
              ],
            })
          : null;

      expect((await h.service.syncAccount(1)).inserted, 1);
      expect((await h.state())['openingMinor'], '30589');
      expect(await h.total(), closeTo(232.75, 0.000001));
    },
  );

  test(
    'an uncorroborated cancellation without a description leaves a booked entry intact',
    () async {
      await seed();
      h.balanceType = 'ITAV';
      h.pages = [
        [
          bankRecord(status: 'CNCL', note: ''),
          bankRecord(
            reference: 'independent',
            date: '2026-09-08',
            amount: '10',
          ),
        ],
      ];

      final result = await h.service.syncAccount(1);

      expect(result.status, BankSyncStatus.partial);
      expect(result.cancelled, 0);
      expect(result.inserted, 1);
      expect(await h.transactions(), hasLength(2));
      expect((await h.state())['checkpoint'], startsWith('2026-09-06'));
    },
  );

  test(
    'a net zero change cannot confirm two ambiguous cancellations',
    () async {
      final outgoing = bankRecord(reference: 'out', amount: '10');
      final incoming = bankRecord(
        reference: 'in',
        amount: '10',
        indicator: 'CRDT',
      );
      final anchor = bankRecord(reference: 'anchor', date: '2026-09-07');
      h.pages = [
        [outgoing, incoming, anchor],
      ];
      h.balanceMarker = 'anchor';
      expect((await h.service.syncAccount(1)).inserted, 3);
      final before = await h.transactions();

      at(DateTime.utc(2026, 9, 9, 12));
      h.pages = [
        [
          {...outgoing, 'status': 'CNCL', 'remittance_information': <String>[]},
          {...incoming, 'status': 'RJCT', 'remittance_information': <String>[]},
          anchor,
        ],
      ];

      final ambiguous = await h.service.syncAccount(1);
      expect(ambiguous.status, BankSyncStatus.partial);
      expect(ambiguous.cancelled, 0);
      expect(ambiguous.rejected, 2);
      expect(await h.transactions(), before);

      h.pages = [
        [
          {...outgoing, 'status': 'CNCL', 'remittance_information': <String>[]},
          incoming,
          anchor,
        ],
      ];
      h.balance = '242.75';
      final reconciled = await h.service.syncAccount(1);
      expect(reconciled.cancelled, 1);
      expect(await h.transactions(), hasLength(2));
      expect(await h.total(), closeTo(242.75, 0.000001));
    },
  );

  test('an ambiguous empty cursor cannot commit an incomplete feed', () async {
    h.intercept = (request) async => request.url.path.endsWith('/transactions')
        ? h.response({
            'transactions': [bankRecord()],
            'continuation_key': '',
          })
        : null;

    expect((await h.service.syncAccount(1)).completed, isFalse);
    expect(await h.transactions(), isEmpty);
    expect(await h.db.query('bankSyncState'), isEmpty);
  });

  test(
    'a future available snapshot does not poison subsequent balance reads',
    () async {
      h.balanceType = 'ITAV';
      h.balanceTime = DateTime.utc(2027, 1, 1);
      h.balance = '999.99';
      await h.service.syncAccount(1);
      final account = (await h.db.query('bankAccount')).single;
      expect(account['availableBalance'], isNull);

      at(DateTime.utc(2026, 9, 9, 12));
      h.balanceTime = null;
      h.balance = '232.75';
      await h.service.syncAccount(1);
      expect(
        (await h.db.query('bankAccount')).single['availableBalance'],
        232.75,
      );
    },
  );

  test(
    'refresh across UTC midnight uses the newest time from the pages',
    () async {
      at(DateTime.utc(2026, 9, 7, 23, 59, 59));
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions')) return null;
        final cursor = request.url.queryParameters['continuation_key'];
        if (cursor == null) {
          return h.response({
            'transactions': [bankRecord()],
            'continuation_key': 'next',
          });
        }
        h.serverTime = DateTime.utc(2026, 9, 8);
        return h.response({
          'transactions': [
            bankRecord(reference: 'valid-after-midnight', date: '2026-09-08'),
          ],
        });
      };
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.success);
      expect(result.rejected, 0);
      expect(await h.transactions(), hasLength(2));
    },
  );

  test(
    'the periodic history page limit falls back to the complete recent window',
    () async {
      h.resetService(
        limits: const BankSyncLimits(
          pages: 2,
          manualInterval: Duration.zero,
          backgroundInterval: Duration.zero,
        ),
      );
      await seed();
      at(DateTime.utc(2026, 10, 15, 12));
      h.pages = [
        [bankRecord(reference: 'recent-valid', date: '2026-10-14')],
        [],
        [bankRecord()],
      ];
      h.intercept = (request) async {
        if (request.url.path.endsWith('/transactions') &&
            request.url.queryParameters['strategy'] == null) {
          return h.response({'transactions': h.pages.first});
        }
        return null;
      };
      for (var i = 0; i < 2; i++) {
        h.requests.clear();
        final result = await h.service.syncAccount(1);
        expect(result.warnings, contains('extended_history_incomplete'));
        expect(
          h.requests
              .where((r) => r.url.path.endsWith('/transactions'))
              .map((r) => r.url.queryParameters['continuation_key']),
          [null, '1', null],
        );
        expect(await h.transactions(), hasLength(2));
        expect((await h.state())['checkpoint'], startsWith('2026-09-06'));
      }
    },
  );

  test(
    'an update to the available balance is reflected in the sync outcome',
    () async {
      await seed();
      h.balanceType = 'ITAV';
      h.balance = '240.00';
      expect((await h.service.syncAccount(1)).status, BankSyncStatus.success);
      final account = (await h.db.query('bankAccount', where: 'id = 1')).single;
      expect(account['availableBalance'], 240.0);
      expect(account['availableBalanceReadAt'], isNotNull);
    },
  );

  test(
    'a newer persisted cooldown is seen after the local cooldown expires',
    () async {
      final original = h.service;
      var retrySeconds = '60';
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions')) return null;
        return h.response(
          {'error': 'ASPSP_RATE_LIMIT_EXCEEDED'},
          status: 429,
          headers: {'retry-after': retrySeconds},
        );
      };
      final start = h.localTime;
      expect(
        (await original.syncAccount(1)).warnings,
        contains('api_rateLimited'),
      );
      h.resetService();
      at(
        start.add(const Duration(seconds: 61)),
        elapsed: const Duration(seconds: 61),
      );
      retrySeconds = '120';
      expect(
        (await h.service.syncAccount(1)).warnings,
        contains('api_rateLimited'),
      );
      final context = await h.repository.readContext(1);
      expect(
        await h.repository.readCooldown(context, false),
        h.localTime.add(const Duration(seconds: 120)),
      );
      h.intercept = null;
      h.requests.clear();
      expect(
        (await original.syncAccount(1)).status,
        BankSyncStatus.retryableFailure,
      );
      expect(
        h.requests.any((r) => r.url.path.endsWith('/transactions')),
        isFalse,
      );
    },
  );

  test(
    'an account details timestamp can time a complete page without HTTP Date',
    () async {
      h.intercept = (request) async =>
          request.url.path.endsWith('/transactions')
          ? h.response(
              {
                'transactions': [bankRecord()],
              },
              headers: {'date': ''},
            )
          : null;
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.success);
      expect(await h.transactions(), hasLength(1));
    },
  );

  test(
    'an implausible provider timestamp cannot poison the next checkpoint',
    () async {
      h.serverTime = DateTime.utc(2026, 10, 1, 12);
      h.pages = [
        [bankRecord(date: '2026-09-30')],
      ];
      expect(
        (await h.service.syncAccount(1)).warnings,
        contains('server_clock_changed'),
      );
      expect(await h.db.query('bankSyncState'), isEmpty);
      h.requests.clear();
      h.serverTime = h.localTime;
      h.pages = [
        [bankRecord()],
      ];
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.success);
      expect((await h.state())['checkpoint'], startsWith('2026-09-06'));
      expect(
        h.requests.any((r) => r.url.queryParameters['strategy'] == 'longest'),
        isTrue,
      );
    },
  );

  test(
    'latest sync result retains the rejection count stored in SQLite',
    () async {
      h.pages = [
        [bankRecord(indicator: 'INVALID')],
      ];
      final result = await h.service.syncAccount(1);
      expect(result.rejected, 1);
      final persisted = (await h.db.query('bankSyncAudit')).single;
      expect(persisted['rejected'], 1);
      expect((await h.repository.latestResults(1)).accounts.single.rejected, 1);
    },
  );
  test(
    'an uncorroborated replay cannot resurrect a cancelled posting',
    () async {
      await seed();
      h.balanceType = 'ITAV';
      h.balance = '305.89';
      h.pages = [
        [bankRecord(status: 'CNCL')],
      ];
      final cancelled = await h.service.syncAccount(1);
      expect(cancelled.cancelled, 1);
      expect(await h.transactions(), isEmpty);
      at(DateTime.utc(2026, 9, 10, 12));
      h.pages = [
        [bankRecord()],
      ];
      final replay = await h.service.syncAccount(1);
      expect(replay.status, BankSyncStatus.partial);
      expect(replay.inserted, 0);
      expect(await h.transactions(), isEmpty);
      expect(await h.total(), 305.89);
    },
  );

  test(
    'consent expiring during pagination prevents the ledger commit',
    () async {
      final start = h.serverTime;
      h.balanceTime = start.subtract(const Duration(hours: 1));
      final expires = start.add(const Duration(seconds: 1));
      await h.db.update('bankConnection', {
        'validUntil': expires.toIso8601String(),
      });
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions')) return null;
        if (request.url.queryParameters['continuation_key'] == null) {
          return h.response({
            'transactions': [bankRecord()],
            'continuation_key': 'next',
          });
        }
        at(start.add(const Duration(seconds: 2)));
        return h.response({'transactions': []});
      };
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.terminalFailure);
      expect(result.inserted, 0);
      expect(h.serverTime.isAfter(expires), isTrue);
      expect(await h.db.query('bankSyncState'), isEmpty);
      expect((await h.db.query('bankConnection')).single['status'], 'EXPIRED');
    },
  );

  test(
    'a read during credential replacement cannot keep the old JWT generation active',
    () async {
      final auth = _SyntheticSigner();
      final store = _ChangingStore();
      final api = EnableBankingApi(
        auth: auth,
        store: store,
        client: MockClient((request) async {
          expect(request.headers['authorization'], 'Bearer fake-next-app');
          return h.response({
            'kid': 'next-app',
            'name': 'Synthetic application',
            'active': true,
            'environment': 'PRODUCTION',
            'services': ['AIS'],
            'redirect_urls': [kEbRedirectUri],
          });
        }),
      );
      expect(await auth.getValidToken(store), 'fake-old-app');
      store.beforeSave = () async {
        expect(await auth.getValidToken(store), 'fake-old-app');
      };
      final credentials = EnableBankingCredentialsService(
        api: api,
        store: store,
      );
      await credentials.saveVerifiedCredentials(
        appId: 'next-app',
        privateKeyPem: 'synthetic',
      );
      expect((await store.readCredentials()).config.appId, 'next-app');
      expect(await auth.getValidToken(store), 'fake-next-app');
    },
  );
  test(
    'failure to extend a feed contradicted by a booked balance leaves the ledger intact',
    () async {
      await seed();
      h.resetService(
        limits: const BankSyncLimits(
          pages: 2,
          manualInterval: Duration.zero,
          backgroundInterval: Duration.zero,
        ),
      );
      h.balanceMarker = 'recent';
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions')) return null;
        if (request.url.queryParameters['strategy'] == 'longest') {
          return h.response({
            'transactions': [],
            'continuation_key':
                request.url.queryParameters['continuation_key'] == null
                ? '1'
                : '2',
          });
        }
        return h.response({
          'transactions': [
            bankRecord(),
            bankRecord(reference: 'recent', amount: '10', date: '2026-09-08'),
          ],
        });
      };
      final before = await h.state();
      final result = await h.service.syncAccount(1);
      expect(result.completed, isFalse);
      expect(await h.transactions(), hasLength(1));
      expect(await h.state(), before);
    },
  );

  test(
    'account response exceeding the byte limit is stopped before parsing',
    () async {
      final auth = _SyntheticSigner();
      final store = _ChangingStore();
      final chunk = Uint8List(1024 * 1024);
      var chunksRead = 0;
      final api = EnableBankingApi(
        auth: auth,
        store: store,
        client: MockClient.streaming((request, _) async {
          Stream<List<int>> body() async* {
            for (var index = 0; index < 20; index++) {
              chunksRead++;
              yield chunk;
            }
          }

          return http.StreamedResponse(body(), 200);
        }),
      );
      await expectLater(
        api.getTransactions('synthetic'),
        throwsA(
          isA<EnableBankingException>().having(
            (e) => e.message,
            'message',
            contains('byte limit'),
          ),
        ),
      );
      expect(chunksRead, 17);
    },
  );
  test(
    'a previously anonymous posting with a different description and a new reference cannot duplicate',
    () async {
      h.balanceType = 'ITAV';
      h.pages = [
        [bankRecord(reference: null)],
      ];
      await seed();
      final before = await h.transactions();
      h.pages = [
        [
          bankRecord(reference: 'new-reference', note: 'Refined description'),
          bankRecord(reference: 'independent', date: '2026-09-08'),
        ],
      ];
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.partial);
      expect(result.inserted, 1);
      expect((await h.transactions()).first, before.single);
      expect(await h.transactions(), hasLength(2));
      expect((await h.state())['checkpoint'], startsWith('2026-09-06'));
    },
  );
}

class _SyntheticSigner extends EnableBankingAuth {
  _SyntheticSigner() : super(now: () => DateTime.utc(2026, 9, 7));

  @override
  String buildJwt({
    required String appId,
    required String privateKeyPem,
    Duration ttl = const Duration(hours: 1),
  }) => 'fake-$appId';
}

class _ChangingStore extends EnableBankingCredentialsStore {
  late Future<void> Function() beforeSave;
  EnableBankingCredentials _current = const EnableBankingCredentials(
    config: EnableBankingConfig(
      appId: 'old-app',
      environment: EnableBankingEnvironment.production,
      redirectUri: kEbRedirectUri,
    ),
    privateKeyPem: 'synthetic',
  );

  @override
  Future<EnableBankingCredentials> readCredentials() async => _current;

  @override
  Future<void> saveCredentials({
    required String appId,
    required String privateKeyPem,
    required EnableBankingConfig config,
    int? expectedSetupRevision,
  }) async {
    await beforeSave();
    _current = EnableBankingCredentials(
      config: config,
      privateKeyPem: privateKeyPem,
    );
  }
}
