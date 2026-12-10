import 'dart:convert';
import 'dart:async';
import 'dart:io' show HttpDate, HttpException;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'enable_banking_auth.dart';
import 'enable_banking_config.dart';
import 'enable_banking_credentials_store.dart';
import 'enable_banking_exception.dart';
import 'models/aspsp.dart';
import 'models/eb_account.dart';
import 'models/eb_application.dart';
import 'models/eb_auth.dart';
import 'models/eb_balance.dart';
import 'models/eb_session.dart';
import 'models/eb_session_details.dart';
import 'models/eb_transactions_page.dart';

const _kBaseUrl = 'https://api.enablebanking.com';
const _maxAccountResponseBytes = 16 * 1024 * 1024;

// Keep decimal lexemes intact before jsonDecode converts JSON numbers into doubles.
final _jsonAmounts = RegExp(
  r'("(?:[^"\\]|\\.)*")(\s*:\s*)(-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?)|"(?:[^"\\]|\\.)*"',
);

String _formatDate(DateTime date) {
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

/// Thin REST client for the Enable Banking API.
///
/// Every request is authenticated with a fresh RS256 JWT (via [_auth]) and mapped onto the DTOs in `models/`; HTTP errors (status >= 400) become [EnableBankingException].
class EnableBankingApi {
  final EnableBankingAuth _auth;
  final EnableBankingCredentialsStore _store;
  final http.Client _client;
  final Duration _timeout;

  EnableBankingApi({
    required EnableBankingAuth auth,
    required EnableBankingCredentialsStore store,
    http.Client? client,
    Duration timeout = const Duration(seconds: 30),
  }) : _auth = auth,
       _store = store,
       _client = client ?? http.Client(),
       _timeout = timeout;

  Map<String, String> _headersForToken(String token) => {
    'Authorization': 'Bearer $token',
    'Content-Type': 'application/json',
    'Accept': 'application/json',
  };

  Future<Map<String, String>> _headers() async =>
      _headersForToken(await _auth.getValidToken(_store));

  void _check(http.Response response, {bool backgroundAccountRead = false}) {
    if (response.statusCode < 400) return;

    Map<String, dynamic>? body;
    try {
      body = jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      body = null;
    }
    final rawError = body?['error'];
    final code = switch (rawError) {
      String value => value,
      Map<String, dynamic> value =>
        _string(value['code']) ?? _string(value['error']),
      _ => _string(body?['code']) ?? _string(body?['error_code']),
    };
    final rawMessage =
        body?['message'] ??
        (rawError is Map<String, dynamic> ? rawError['message'] : null) ??
        body?['error_description'];
    final kind = _failureKind(response.statusCode, code);
    throw EnableBankingException(
      statusCode: response.statusCode,
      error: code,
      message: rawMessage is String ? rawMessage : null,
      suggestedHistoryFrom: _suggestedHistoryFrom(body?['detail']),
      kind: kind,
      retryAfter:
          _retryAfter(
            response,
            rateLimited: kind == EnableBankingFailureKind.rateLimited,
          ) ??
          (backgroundAccountRead &&
                  code?.toUpperCase() == 'ASPSP_RATE_LIMIT_EXCEEDED'
              ? const Duration(hours: 6)
              : null),
    );
  }

  DateTime? _suggestedHistoryFrom(Object? detail) {
    final raw = detail is Map<String, dynamic> ? detail['date_from'] : null;
    if (raw is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw)) {
      return null;
    }
    final day = DateTime.tryParse('${raw}T00:00:00Z');
    return day?.toIso8601String().substring(0, 10) == raw ? day : null;
  }

  Duration? _retryAfter(http.Response response, {required bool rateLimited}) {
    final value = response.headers['retry-after'];
    if (value == null) return null;
    final seconds = int.tryParse(value);
    if (seconds != null) return seconds < 0 ? null : Duration(seconds: seconds);
    try {
      final retryAt = HttpDate.parse(value);
      DateTime serverDate;
      try {
        serverDate = HttpDate.parse(response.headers['date'] ?? '');
      } on HttpException {
        return rateLimited ? null : const Duration(days: 365);
      }
      final delay = retryAt.difference(serverDate);
      return delay.isNegative ? Duration.zero : delay;
    } on HttpException {
      return null;
    }
  }

  String? _string(Object? value) => value is String ? value : null;

  EnableBankingFailureKind _failureKind(int statusCode, String? code) {
    if (statusCode == 429) return EnableBankingFailureKind.rateLimited;
    switch (code?.toUpperCase()) {
      case 'ASPSP_RATE_LIMIT_EXCEEDED':
        return EnableBankingFailureKind.rateLimited;
      case 'ASPSP_TIMEOUT':
        return EnableBankingFailureKind.timeout;
      case 'ASPSP_ERROR':
        return EnableBankingFailureKind.server;
      case 'EXPIRED_SESSION':
        return EnableBankingFailureKind.sessionExpired;
      case 'REVOKED_SESSION':
        return EnableBankingFailureKind.sessionRevoked;
      case 'CLOSED_SESSION':
        return EnableBankingFailureKind.sessionClosed;
    }
    return switch (statusCode) {
      400 => EnableBankingFailureKind.invalidRequest,
      401 || 403 => EnableBankingFailureKind.applicationAuthentication,
      404 => EnableBankingFailureKind.notFound,
      408 => EnableBankingFailureKind.timeout,
      >= 500 => EnableBankingFailureKind.server,
      _ => EnableBankingFailureKind.unknown,
    };
  }

  Future<http.Response> _request(Future<http.Response> request) async {
    try {
      return await request.timeout(_timeout);
    } on TimeoutException {
      throw const EnableBankingException(
        message: 'Enable Banking request timed out',
        kind: EnableBankingFailureKind.timeout,
      );
    } on http.ClientException catch (error) {
      throw EnableBankingException(
        message: error.message,
        kind: EnableBankingFailureKind.network,
      );
    }
  }

  Map<String, dynamic> _decodeObject(
    http.Response response, {
    bool exactAmounts = false,
  }) {
    try {
      final body = exactAmounts
          ? response.body.replaceAllMapped(_jsonAmounts, (match) {
              final key = match[1];
              if (key == null || jsonDecode(key) != 'amount') return match[0]!;
              return '$key${match[2]}"${match[3]}"';
            })
          : response.body;
      return jsonDecode(body) as Map<String, dynamic>;
    } catch (error) {
      throw EnableBankingException(
        statusCode: response.statusCode,
        message: 'Malformed Enable Banking response: $error',
        kind: EnableBankingFailureKind.invalidResponse,
      );
    }
  }

  Future<Map<String, dynamic>> _get(
    String path, [
    Map<String, String>? query,
  ]) async {
    final uri = Uri.parse('$_kBaseUrl$path').replace(
      queryParameters: query != null && query.isNotEmpty ? query : null,
    );
    final response = await _request(
      _client.get(uri, headers: await _headers()),
    );
    _check(response);
    return _decodeObject(response);
  }

  Future<Map<String, dynamic>> _getWithToken(String path, String token) async {
    final uri = Uri.parse('$_kBaseUrl$path');
    final response = await _request(
      _client.get(uri, headers: _headersForToken(token)),
    );
    _check(response);
    return _decodeObject(response);
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> body,
  ) async {
    final uri = Uri.parse('$_kBaseUrl$path');
    final response = await _request(
      _client.post(uri, headers: await _headers(), body: jsonEncode(body)),
    );
    _check(response);
    return _decodeObject(response);
  }

  Future<void> _delete(String path) async {
    final uri = Uri.parse('$_kBaseUrl$path');
    final response = await _request(
      _client.delete(uri, headers: await _headers()),
    );
    _check(response);
  }

  Future<List<Aspsp>> getAspsps({
    String? country,
    String psuType = 'personal',
  }) async {
    final json = await _get('/aspsps', {
      'country': ?country,
      'psu_type': psuType,
    });
    return (json['aspsps'] as List)
        .map((e) => Aspsp.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<EbApplication> getApplication() async {
    final json = await _get('/application');
    return EbApplication.fromJson(json);
  }

  /// Verifies a candidate app-id/key pair before it is persisted.
  Future<EbApplication> verifyApplicationCredentials({
    required String appId,
    required String privateKeyPem,
  }) async {
    final token = _auth.buildJwt(appId: appId, privateKeyPem: privateKeyPem);
    final json = await _getWithToken('/application', token);
    final application = EbApplication.fromJson(json);
    if (application.kid != appId) {
      throw const EnableBankingException(
        message: 'The application returned a different key ID',
      );
    }
    _auth.clearCache();
    return application;
  }

  Future<EbAuthorization> startAuthorization({
    required String aspspName,
    required String aspspCountry,
    required String state,
    required DateTime validUntil,
    String psuType = 'personal',
    String? language,
    String redirectUri = kEbRedirectUri,
    bool? transactionsExtendedHistory,
  }) async {
    validateEnableBankingRedirect(redirectUri);
    final json = await _post('/auth', {
      'access': {
        'valid_until': validUntil.toUtc().toIso8601String(),
        'balances': true,
        'transactions': true,
        'transactions_extended_history': ?transactionsExtendedHistory,
      },
      'aspsp': {'name': aspspName, 'country': aspspCountry},
      'state': state,
      'redirect_url': redirectUri,
      'psu_type': psuType,
      'language': ?language,
    });
    return EbAuthorization.fromJson(json);
  }

  Future<EbSession> createSession(String code) async {
    final json = await _post('/sessions', {'code': code});
    return EbSession.fromJson(json);
  }

  Future<EbSessionDetails> getSession(String sessionId) async {
    final json = await _get('/sessions/${Uri.encodeComponent(sessionId)}');
    return EbSessionDetails.fromJson(json);
  }

  Future<void> deleteSession(String sessionId) async {
    await _delete('/sessions/${Uri.encodeComponent(sessionId)}');
  }

  Future<http.Response> _readAccountResponse(http.Request request) async {
    final response = await _client.send(request);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > _maxAccountResponseBytes) {
        throw const EnableBankingException(
          message: 'Enable Banking response exceeds the byte limit',
          kind: EnableBankingFailureKind.invalidResponse,
        );
      }
      bytes.add(chunk);
    }
    return http.Response.bytes(
      bytes.takeBytes(),
      response.statusCode,
      headers: response.headers,
    );
  }

  Future<Map<String, dynamic>> _getAccountData(
    String path,
    Map<String, String> psuHeaders, {
    Map<String, String>? query,
    bool exactAmounts = false,
  }) async {
    if (psuHeaders.entries.any(
      (entry) =>
          !RegExp(r'^psu-[a-z0-9-]+$').hasMatch(entry.key.toLowerCase()) ||
          entry.value.trim().isEmpty ||
          entry.value.contains(RegExp(r'[\r\n]')),
    )) {
      throw const FormatException('Invalid PSU header');
    }
    final uri = Uri.parse('$_kBaseUrl$path').replace(queryParameters: query);
    final request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers.addAll({...await _headers(), ...psuHeaders});
    final response = await _request(_readAccountResponse(request));
    _check(response, backgroundAccountRead: psuHeaders.isEmpty);
    if (response.statusCode != 200) {
      throw EnableBankingException(
        statusCode: response.statusCode,
        message: 'Unexpected Enable Banking account response status',
        kind: EnableBankingFailureKind.invalidResponse,
      );
    }
    final json = _decodeObject(response, exactAmounts: exactAmounts);
    try {
      json['_server_date'] = HttpDate.parse(
        response.headers['date'] ?? '',
      ).toUtc().toIso8601String();
    } on HttpException {
      json.remove('_server_date');
    }
    return json;
  }

  Future<EbAccount> getAccount(
    String accountUid, {
    Map<String, String> psuHeaders = const {},
  }) async {
    final json = await _getAccountData(
      '/accounts/${Uri.encodeComponent(accountUid)}/details',
      psuHeaders,
    );
    return EbAccount.fromJson({...json, 'uid': json['uid'] ?? accountUid});
  }

  Future<List<EbBalance>> getBalances(
    String accountUid, {
    Map<String, String> psuHeaders = const {},
    bool allowPartial = false,
  }) async {
    final json = await _getAccountData(
      '/accounts/${Uri.encodeComponent(accountUid)}/balances',
      psuHeaders,
    );
    final balances = <EbBalance>[];
    final raw = json['balances'] as List;
    final serverTime = DateTime.tryParse(json['_server_date'] as String? ?? '');
    for (final entry in raw) {
      try {
        final balance = EbBalance.fromJson(entry as Map<String, dynamic>);
        if (serverTime != null &&
            const {
              'CLAV',
              'ITAV',
              'CLBD',
              'ITBD',
            }.contains(balance.balanceType)) {
          final observed = balance.lastChangeDateTime;
          if (observed != null &&
                  !observed.isBefore(
                    serverTime.add(const Duration(seconds: 1)),
                  ) ||
              balance.referenceDate?.isAfter(
                    serverTime.add(const Duration(hours: 14)),
                  ) ==
                  true) {
            throw const FormatException('Balance date is in the future');
          }
        }
        balances.add(balance);
      } on FormatException {
        if (!allowPartial) rethrow;
      } on TypeError {
        if (!allowPartial) rethrow;
      }
    }
    if (raw.isNotEmpty && balances.isEmpty) {
      throw const FormatException('No valid bank balances');
    }
    return balances;
  }

  /// Treats [dateFrom] and [dateTo] as calendar dates, preserving their year, month and day without timezone conversion.
  Future<EbTransactionsPage> getTransactions(
    String accountUid, {
    DateTime? dateFrom,
    DateTime? dateTo,
    String? continuationKey,
    String? transactionStatus,
    String? strategy,
    Map<String, String> psuHeaders = const {},
    bool collectRejectedRecords = false,
    bool forLedger = false,
  }) async {
    final json = await _getAccountData(
      '/accounts/${Uri.encodeComponent(accountUid)}/transactions',
      psuHeaders,
      exactAmounts: forLedger,
      query: {
        if (dateFrom != null) 'date_from': _formatDate(dateFrom),
        if (dateTo != null) 'date_to': _formatDate(dateTo),
        'continuation_key': ?continuationKey,
        'transaction_status': ?transactionStatus,
        'strategy': ?strategy,
      },
    );
    return EbTransactionsPage.fromJson(
      json,
      collectRejectedRecords: collectRejectedRecords,
      forLedger: forLedger,
    );
  }
}
