import 'package:flutter_test/flutter_test.dart';
import 'package:opal/services/bank/bank_redact.dart';

void main() {
  const alert = 'TK 0123xxx789 -45,000VND luc 10:21 02/12. '
      'SD: 1,234,567VND. ND: NGUYEN THI B chuyen tien';

  test('masks the account and the balance, keeps amount, time, recipient and note', () {
    expect(
      redactBankText(alert),
      'TK [account] -45,000VND luc 10:21 02/12. SD: [balance]. ND: NGUYEN THI B chuyen tien',
    );
  });

  for (final (input, expected) in [
    ('Số tài khoản: 9704xxxx1234 +500.000 VND', 'Số tài khoản: [account] +500.000 VND'),
    ('Số dư: 2.000.000 VND. Ref MB', 'Số dư: [balance]. Ref MB'),
    ('Avail bal USD 1,204.50 after \$12.00 at Cafe', 'Avail bal [balance] after \$12.00 at Cafe'),
    ('Đến tài khoản CTCP TM BÁCH HÓA XANH', 'Đến tài khoản CTCP TM BÁCH HÓA XANH'),
  ]) {
    test('masks labelled values only: $input', () {
      expect(redactBankText(input), expected);
    });
  }

  test("masks the owner's name regardless of case and accents", () {
    expect(
      redactBankText('TRAN CAO KHANG chuyen tien cho NGUYEN THI B', ownerName: 'Trần Cao Khang'),
      '[name] chuyen tien cho NGUYEN THI B',
    );
    expect(
      redactBankText('Người gửi: trần  cao khang.', ownerName: 'TRAN CAO KHANG'),
      'Người gửi: [name].',
    );
  });

  test('an empty owner name masks nothing extra', () {
    const text = 'TRAN CAO KHANG chuyen tien 45,000VND';
    expect(redactBankText(text), text);
    expect(redactBankText(text, ownerName: '  '), text);
  });

  test('the email patterns still mask', () {
    expect(redactBankText('contact user@example.com'), 'contact [email]');
    expect(redactBankText('paid with 4111 1111 1111 1111'), 'paid with [card]');
    expect(redactBankText('call 555-123-4567'), 'call [phone]');
    expect(redactBankText('ref 1234567890'), 'ref [number]');
  });

  test('caps the output at 4000 characters', () {
    expect(redactBankText('a' * 5000).length, 4000);
  });

  test('is idempotent', () {
    const dirty = '$alert\nuser@example.com 4111111111111111\nKính gửi: TRẦN CAO KHANG\n'
        'Số dư khả dụng: 9.876.543đ\nThe ATM 9816';
    final once = redactBankText(dirty, ownerName: 'Trần Cao Khang');
    expect(redactBankText(once, ownerName: 'Trần Cao Khang'), once);
  });
}
