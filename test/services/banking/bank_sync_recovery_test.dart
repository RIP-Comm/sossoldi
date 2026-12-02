import 'package:flutter_test/flutter_test.dart';
import 'package:sossoldi/model/bank_account.dart';
import 'package:sossoldi/model/bank_account_link.dart';
import 'package:sossoldi/services/banking/sync/bank_sync_result.dart';
import 'package:sossoldi/services/database/repositories/bank_connection_repository.dart';
import 'package:sossoldi/services/database/repositories/bank_reconciliation_exception.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../support/bank_sync_harness.dart';

const draft = BankAccount(
  name: 'Synthetic account',
  symbol: 'wallet',
  color: 0,
  startingValue: 0,
  active: true,
  countNetWorth: true,
  mainAccount: false,
  order: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late BankSyncHarness h;
  late BankConnectionRepository connections;

  setUp(() async {
    h = BankSyncHarness(databaseFactoryFfi);
    await h.open();
    connections = BankConnectionRepository.withDatabase(h.db);
    addTearDown(h.close);
  });

  void advance() {
    h.serverTime = h.localTime = DateTime.utc(2026, 9, 9, 12);
    h.requests.clear();
  }

  Future<void> seed() async {
    expect((await h.service.syncAccount(1)).inserted, 1);
    advance();
  }

  Future<int> stage(String id, {int? renew}) async =>
      (await connections.stageConnection(
        providerId: 'enable_banking',
        authorizationId: 'authorization-$id',
        applicationId: 'synthetic-app',
        institutionName: 'Synthetic Bank',
        institutionCountry: 'IT',
        remoteConnectionId: 'session-$id',
        validUntil: DateTime.utc(2026, 12, 1),
        psuType: 'personal',
        reconnectConnectionId: renew,
      )).id!;

  BankAccountLink link(String id, {BankAccount? target = draft}) =>
      BankAccountLink(
        uid: 'uid-$id',
        primaryIdentificationHash: 'primary-$id',
        identificationHashes: {'primary-$id', 'shared-secondary'},
        newAccount: target,
      );

  test(
    'shared secondary hashes never block new accounts with different primaries',
    () async {
      final first = await stage('a');
      final second = await stage('b');
      await connections.activateStagedConnection(first, [link('a')]);
      await connections.activateStagedConnection(second, [
        link('b'),
        link('c'),
      ]);
      expect(
        (await h.db.query(
          'bankAccount',
          orderBy: 'id',
        )).map((row) => row['primaryIdentificationHash']),
        [null, 'primary-a', 'primary-b', 'primary-c'],
      );
      final duplicate = await stage('duplicate');
      await expectLater(
        connections.activateStagedConnection(duplicate, [link('a')]),
        throwsA(
          isA<BankReconciliationException>().having(
            (error) => error.failure,
            'failure',
            BankReconciliationFailure.alreadyLinked,
          ),
        ),
      );
    },
  );

  test(
    'renewal cannot bind a distinct primary to an existing account solely by an alias',
    () async {
      await seed();
      final history = await h.transactions();
      await h.db.update('bankAccount', {
        'primaryIdentificationHash': 'primary-a',
        'identificationHash': 'primary-a',
        'identificationHashes': '["primary-a","shared-secondary"]',
      }, where: 'id = 1');
      await stage('b', renew: 1);
      await expectLater(
        connections.activateStagedConnection(1, [
          link('b', target: draft.copy(id: 1)),
        ]),
        throwsA(isA<BankReconciliationException>()),
      );
      expect(
        (await h.db.query('bankAccount')).single['ebAccountUid'],
        'synthetic-uid-1',
      );
      expect(await h.transactions(), history);
      await connections.activateStagedConnection(1, [link('b')]);
      expect(
        (await h.db.query(
          'bankAccount',
          where: "ebAccountUid = 'uid-b'",
        )).single['id'],
        isNot(1),
      );
      expect(await h.transactions(), history);
    },
  );

  test(
    'account details verify the legacy primary before renewing by it',
    () async {
      await h.db.update('bankAccount', {
        'identificationHash': 'alias',
        'identificationHashes': '["alias","primary-a"]',
      }, where: 'id = 1');
      h.intercept = (request) async => request.url.path.endsWith('/details')
          ? h.response({
              'currency': 'EUR',
              'identification_hash': 'primary-a',
              'identification_hashes': ['alias', 'primary-a'],
            })
          : null;
      await seed();
      final history = await h.transactions();
      expect(
        (await h.db.query('bankAccount')).single['primaryIdentificationHash'],
        'primary-a',
      );
      await stage('renewal', renew: 1);
      await connections.activateStagedConnection(1, [link('a', target: null)]);
      expect((await h.db.query('bankAccount')).single['ebAccountUid'], 'uid-a');
      expect(await h.transactions(), history);
      h.intercept = (request) async => request.url.path.endsWith('/details')
          ? h.response({
              'currency': 'EUR',
              'identification_hash': 'primary-b',
              'identification_hashes': ['primary-a', 'primary-b'],
            })
          : null;
      expect(
        (await h.service.syncAccount(1)).warnings,
        contains('account_identity_mismatch'),
      );
      expect(await h.transactions(), history);
    },
  );

  test(
    'intraday marker for one of several postings cannot establish an opening balance',
    () async {
      h.pages = [
        [bankRecord(), bankRecord(reference: 'later', amount: '10')],
      ];
      h.balanceTime = DateTime.utc(2026, 9, 6, 12);
      expect((await h.service.syncAccount(1)).inserted, 2);
      expect((await h.state())['openingMinor'], isNull);
      advance();
      h.balanceTime = DateTime.utc(2026, 9, 9, 11);
      h.balanceMarker = 'later';
      h.balance = '222.75';
      expect((await h.service.syncAccount(1)).status, BankSyncStatus.success);
      expect((await h.state())['openingMinor'], '30589');
      expect(await h.total(), closeTo(222.75, 0.000001));
    },
  );

  test(
    'a balance with a same-day reference date and matching marker is usable without a time',
    () async {
      h.pages = [
        [bankRecord(date: '2026-09-07')],
      ];
      h.intercept = (request) async => request.url.path.endsWith('/balances')
          ? h.response({
              'balances': [
                {
                  'name': 'Interim booked balance',
                  'balance_amount': {'amount': '232.75', 'currency': 'EUR'},
                  'balance_type': 'ITBD',
                  'reference_date': '2026-09-07',
                  'last_committed_transaction': 'ref-1',
                },
              ],
            })
          : null;
      expect((await h.service.syncAccount(1)).inserted, 1);
      expect((await h.state())['balanceAt'], h.serverTime.toIso8601String());
      expect(await h.total(), closeTo(232.75, 0.000001));
    },
  );

  test(
    'reused entry reference without corroboration cannot overwrite a booked row',
    () async {
      await seed();
      final before = await h.transactions();
      final state = await h.state();
      h.balanceType = 'ITAV';
      h.pages = [
        [
          bankRecord(
            id: 'temporary-1',
            date: '2026-09-08',
            amount: '10',
            note: 'Second purchase',
          ),
        ],
      ];
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.partial);
      expect(result.warnings, contains('ambiguous_transaction_identity'));
      expect(await h.transactions(), before);
      expect(await h.state(), state);
    },
  );

  test(
    'a malformed unreferenced pending is discarded and booked wins across pages',
    () async {
      await seed();
      final malformed = bankRecord(reference: ' ', status: 'PDNG')
        ..remove('credit_debit_indicator');
      final pending = bankRecord(
        reference: 'card',
        status: 'PDNG',
        amount: '10',
      );
      final booked = bankRecord(
        reference: 'card',
        id: 'later',
        date: '2026-09-08',
        amount: '10.50',
      );
      h.pages = [
        [bankRecord(), malformed, pending],
        [booked],
      ];
      h.balanceMarker = 'card';
      h.balance = '222.25';
      expect((await h.service.syncAccount(1)).inserted, 1);
      h.pages = [
        [booked],
        [bankRecord(), pending, malformed],
      ];
      expect((await h.service.syncAccount(1)).status, BankSyncStatus.noChange);
      expect(await h.total(), closeTo(222.25, 0.000001));
    },
  );

  test(
    'a pending snapshot never removes a previously booked projection',
    () async {
      await seed();
      final before = await h.transactions();
      h.balanceType = 'ITAV';
      h.pages = [
        [bankRecord(status: 'PDNG')],
      ];
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.noChange);
      expect(result.cancelled, 0);
      expect(await h.transactions(), before);
      h.pages = [
        [bankRecord()],
      ];
      expect((await h.service.syncAccount(1)).inserted, 0);
      expect(await h.transactions(), before);
    },
  );

  test(
    'an unambiguous fingerprint can acquire a reference without changing its local ID or note',
    () async {
      final posting = bankRecord(reference: null, id: 'opaque-a', amount: '10');
      h.pages = [
        [bankRecord(), posting],
      ];
      h.balance = '222.75';
      expect((await h.service.syncAccount(1)).inserted, 2);
      final id = (await h.transactions()).last['id'];
      await h.db.update(
        'transaction',
        {'note': 'Personal note'},
        where: 'id = ?',
        whereArgs: [id],
      );
      final before = await h.transactions();
      advance();
      h.pages = [
        [
          bankRecord(),
          {
            ...posting,
            'entry_reference': 'new-ref',
            'transaction_id': 'opaque-b',
          },
        ],
      ];
      expect((await h.service.syncAccount(1)).status, BankSyncStatus.noChange);
      expect(await h.transactions(), before);
      expect(
        (await h.db.query(
          'bankRemoteTransaction',
          where: 'localTransactionId = ?',
          whereArgs: [id],
        )).single['entryReference'],
        'new-ref',
      );
    },
  );

  test(
    'distinct opaque rows with equal fingerprints retain multiplicity and local deletion',
    () async {
      await seed();
      final first = bankRecord(
        reference: null,
        id: 'opaque-a',
        date: '2026-09-08',
        amount: '10',
      );
      final second = {...first, 'transaction_id': 'opaque-b'};
      h.balanceMarker = 'last';
      h.balance = '231.75';
      final last = bankRecord(
        reference: 'last',
        date: '2026-09-08',
        indicator: 'CRDT',
        amount: '19',
      );
      h.pages = [
        [bankRecord(), first],
        [second, last],
      ];
      expect((await h.service.syncAccount(1)).inserted, 3);
      final ledger = await h.db.query(
        'bankRemoteTransaction',
        where: 'entryReference IS NULL',
        orderBy: 'remoteKey',
      );
      await h.db.delete(
        'transaction',
        where: 'id = ?',
        whereArgs: [ledger.last['localTransactionId']],
      );
      final before = await h.transactions();
      h.pages = [
        [last, second],
        [first, bankRecord()],
      ];
      expect((await h.service.syncAccount(1)).status, BankSyncStatus.noChange);
      expect(await h.transactions(), before);
    },
  );

  test(
    'an uncorroborated extra copy of a fallback fingerprint cannot inflate the ledger',
    () async {
      await seed();
      final before = await h.transactions();
      final first = bankRecord(
        reference: null,
        id: 'opaque-a',
        date: '2026-09-08',
        amount: '10',
      );
      h.pages = [
        [bankRecord(), first],
        [
          {...first, 'transaction_id': 'opaque-b'},
        ],
      ];
      h.balanceType = 'ITAV';
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.partial);
      expect(result.warnings, contains('ambiguous_transaction_identity'));
      expect(await h.transactions(), before);
    },
  );

  test(
    'a temporary balances failure preserves the verified opening and imports safe postings',
    () async {
      await seed();
      final opening = (await h.state())['openingMinor'];
      h.pages = [
        [
          bankRecord(),
          bankRecord(reference: 'new', date: '2026-09-08', amount: '10'),
        ],
      ];
      h.intercept = (request) async => request.url.path.endsWith('/balances')
          ? h.response({'error': 'ASPSP_ERROR'}, status: 503)
          : null;
      final result = await h.service.syncAccount(1);
      expect(result.inserted, 1);
      expect(result.warnings, contains('bank_balance_fetch_failed'));
      expect((await h.state())['openingMinor'], opening);
      expect(await h.total(), closeTo(222.75, 0.000001));
    },
  );

  test(
    'an undated posting is deferred without holding valid siblings or moving the checkpoint',
    () async {
      await seed();
      final before = await h.state();
      final dated = bankRecord(
        reference: 'dated',
        date: '2026-09-08',
        amount: '10',
      );
      final undated = bankRecord(reference: 'undated', amount: '1')
        ..remove('booking_date');
      h.pages = [
        [bankRecord(), dated, undated],
      ];
      final result = await h.service.syncAccount(1);
      expect(result.status, BankSyncStatus.partial);
      expect(result.rejected, 1);
      expect(result.inserted, 1);
      expect(result.warnings, contains('undated_booked_records'));
      expect((await h.state())['checkpoint'], before['checkpoint']);
      expect((await h.state())['completedAt'], before['completedAt']);
      expect((await h.service.syncAccount(1)).inserted, 0);
      h.pages = [
        [
          bankRecord(),
          dated,
          {...undated, 'booking_date': '2026-09-08'},
        ],
      ];
      h.balanceMarker = 'undated';
      h.balance = '221.75';
      expect((await h.service.syncAccount(1)).inserted, 1);
      expect((await h.state())['checkpoint'], '2026-09-08T00:00:00.000Z');
      expect(await h.total(), closeTo(221.75, 0.000001));
    },
  );

  test(
    'ledger accepts numeric amounts and already negative debits without flipping signs twice',
    () async {
      await seed();
      final numeric = bankRecord(reference: 'numeric', date: '2026-09-08');
      numeric['transaction_amount'] = {'amount': 10.25, 'currency': 'EUR'};
      h.pages = [
        [
          bankRecord(),
          bankRecord(reference: 'signed', date: '2026-09-08', amount: '-10.25'),
          numeric,
        ],
      ];
      h.balanceMarker = 'numeric';
      h.balance = '212.25';
      expect((await h.service.syncAccount(1)).inserted, 2);
      expect((await h.transactions()).skip(1).map((row) => row['type']), [
        'OUT',
        'OUT',
      ]);
      expect(await h.total(), closeTo(212.25, 0.000001));
    },
  );

  test(
    'history period error retries the supplied feasible date before widening',
    () async {
      await seed();
      final dates = <String?>[];
      h.balanceMarker = 'new';
      h.balance = '222.75';
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions')) return null;
        final date = request.url.queryParameters['date_from'];
        dates.add(date);
        if (date == '2026-09-01') {
          return h.response({
            'transactions': [
              bankRecord(),
              bankRecord(reference: 'new', date: '2026-09-08', amount: '10'),
            ],
          });
        }
        return h.response({
          'error': 'WRONG_TRANSACTIONS_PERIOD',
          'detail': {'date_from': '2026-09-01'},
        }, status: 422);
      };
      expect((await h.service.syncAccount(1)).inserted, 1);
      expect(dates, ['2026-08-30', '2026-09-01']);
      expect(await h.total(), closeTo(222.75, 0.000001));
    },
  );

  test(
    'PERIOD_INVALID is retried and a standard fallback does not mark full history',
    () async {
      final dates = <String?>[];
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions')) return null;
        final date = request.url.queryParameters['date_from'];
        dates.add(date);
        if (date != null) return h.response({'transactions': h.pages.single});
        return h.response({
          'code': 'PERIOD_INVALID',
          'detail': 'dateFrom=2026-06-01, dateTo=2026-09-07',
        }, status: 422);
      };
      expect((await h.service.syncAccount(1)).inserted, 1);
      expect(dates, [null, '2026-06-10']);
      expect((await h.state())['fullHistoryAt'], isNull);
      advance();
      h.intercept = null;
      expect((await h.service.syncAccount(1)).completed, isTrue);
      expect(
        h.requests
            .singleWhere(
              (request) => request.url.path.endsWith('/transactions'),
            )
            .url
            .queryParameters['strategy'],
        'longest',
      );
      expect(
        (await h.state())['fullHistoryAt'],
        h.serverTime.toIso8601String(),
      );
    },
  );

  test(
    'an available-only response can recover a cancellation outside the overlap immediately',
    () async {
      final older = bankRecord(
        reference: 'older',
        date: '2026-08-15',
        amount: '10',
      );
      h.pages = [
        [bankRecord(), older],
      ];
      h.balance = '222.75';
      expect((await h.service.syncAccount(1)).inserted, 2);
      advance();
      h.balanceType = 'ITAV';
      h.balance = '232.75';
      h.intercept = (request) async {
        if (!request.url.path.endsWith('/transactions')) return null;
        return h.response({
          'transactions': [
            bankRecord(),
            if (request.url.queryParameters['strategy'] == 'longest')
              {...older, 'status': 'CNCL'},
          ],
        });
      };
      final result = await h.service.syncAccount(1);
      expect(result.cancelled, 1);
      expect(result.warnings, contains('extended_history_recovery'));
      expect(await h.total(), closeTo(232.75, 0.000001));
    },
  );
}
