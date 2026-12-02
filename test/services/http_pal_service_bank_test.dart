import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:opal/models/models.dart';
import 'package:opal/services/pal/http_pal_service.dart';
import 'package:opal/services/pal/pal_service.dart';
import 'package:opal/util/format.dart';

HttpPalService _service(MockClient client) => HttpPalService(
      baseUrl: 'https://x.test',
      httpClient: client,
      tokens: TokenProvider(token: () async => 't', clear: () async {}),
      context: PalContextSource(
        chat: () async => {},
        review: (_, _) async => {},
        insights: (_) async => {},
        suggest: (_, _) async => {},
        postWorkout: (_) async => {},
        resolveRoutineTitle: (_) async => null,
      ),
    );

final _capturedAt = DateTime.utc(2026, 12, 2, 3, 21);

BankCaptureContext _context() => BankCaptureContext(
      text: 'TK [account] -45,000VND ND: NGUYEN THI B',
      capturedAt: _capturedAt,
      currency: Currency.vnd,
      recentEntries: [
        Entry(
          id: 'e1',
          timestamp: DateTime.utc(2026, 12, 2, 1),
          type: EntryType.money,
          title: 'Lunch',
          amount: -60000,
          category: 'Food & Drink',
          source: EntrySource.manual,
        ),
      ],
      recipients: const [
        RecipientHistory(name: 'NGUYEN THI B', title: 'Coffee cart', category: 'Food & Drink', deleted: false),
        RecipientHistory(name: 'NGUYEN THI B', title: 'Transfer', category: null, deleted: true),
      ],
    );

Map<String, Object?> _tx(Map<String, Object?> fields) => {
      'decision': 'add',
      'reason': null,
      'title': 'Coffee cart',
      'amount': 45000,
      'direction': 'expense',
      'category': 'Food & Drink',
      'at': '2026-12-02T03:20:00.000Z',
      'counterparty': 'NGUYEN THI B',
      ...fields,
    };

void main() {
  test('posts the decision body to /v1/bank/decide', () async {
    late http.Request sent;
    final client = MockClient((req) async {
      sent = req;
      return http.Response(jsonEncode({'transactions': [_tx({})]}), 200);
    });
    await _service(client).decideBankCapture(_context());

    expect(sent.method, 'POST');
    expect(sent.url.path, '/v1/bank/decide');
    expect(jsonDecode(sent.body), {
      'text': 'TK [account] -45,000VND ND: NGUYEN THI B',
      'capturedAt': '2026-12-02T03:21:00.000Z',
      'utcOffsetMinutes': 0,
      'currency': 'VND',
      'recentEntries': [
        {'title': 'Lunch', 'amount': -60000, 'category': 'Food & Drink', 'at': '2026-12-02T01:00:00.000Z'},
      ],
      'recipients': [
        {'name': 'NGUYEN THI B', 'title': 'Coffee cart', 'category': 'Food & Drink', 'deleted': false},
        {'name': 'NGUYEN THI B', 'title': 'Transfer', 'category': null, 'deleted': true},
      ],
    });
  });

  test('maps expense to a negative amount and income to a positive one', () async {
    final client = MockClient((_) async => http.Response(
          jsonEncode({
            'transactions': [
              _tx({}),
              _tx({'title': 'Refund', 'amount': 120000, 'direction': 'income', 'category': null, 'counterparty': null}),
            ],
          }),
          200,
        ));
    final verdicts = await _service(client).decideBankCapture(_context());

    expect(verdicts, hasLength(2));
    final expense = verdicts[0];
    expect(expense.add, isTrue);
    expect(expense.title, 'Coffee cart');
    expect(expense.amount, -45000);
    expect(expense.category, 'Food & Drink');
    expect(expense.at, DateTime.utc(2026, 12, 2, 3, 20));
    expect(expense.counterparty, 'NGUYEN THI B');
    expect(verdicts[1].amount, 120000);
    expect(verdicts[1].category, isNull);
    expect(verdicts[1].counterparty, isNull);
  });

  test('maps a skip with its reason and a missing amount', () async {
    final client = MockClient((_) async => http.Response(
          jsonEncode({
            'transactions': [
              _tx({'decision': 'skip', 'reason': 'looks like an OTP', 'title': '', 'amount': null}),
            ],
          }),
          200,
        ));
    final skip = (await _service(client).decideBankCapture(_context())).single;

    expect(skip.add, isFalse);
    expect(skip.reason, 'looks like an OTP');
    expect(skip.amount, isNull);
  });

  test('a non-2xx answer throws PalException', () async {
    final client = MockClient((_) async => http.Response('{"error":"bad"}', 502));
    await expectLater(
      _service(client).decideBankCapture(_context()),
      throwsA(isA<PalException>().having((e) => e.statusCode, 'statusCode', 502)),
    );
  });
}
