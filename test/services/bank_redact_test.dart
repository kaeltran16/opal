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

  // real alert layouts, with synthetic digits
  for (final (what, owners, input, expected) in [
    (
      'a dot-masked card and an available limit',
      ['Nguyen Van A'],
      '- VND 190,162\nCredit card: 4 .... .... 1234\nAvailable limit: VND43,728,534\n'
          'Payment at Shopee on 02/12/2026 at 22:12:35',
      '- VND 190,162\nCredit card: [card]\nAvailable limit: [balance]\n'
          'Payment at Shopee on 02/12/2026 at 22:12:35',
    ),
    (
      'an OTP and a card masked past its BIN',
      ['Nguyen Van A'],
      'OTP for online transaction\n123456 is your OTP for transaction with card 411111******1234. '
          'This OTP will last for 03 minutes.',
      'OTP for online transaction\n[otp] is your OTP for transaction with card [card]. '
          'This OTP will last for 03 minutes.',
    ),
    (
      'a code after its label, in Vietnamese or English',
      <String>[],
      'Ma OTP: 4821. Mã OTP là 55012345. Your verification code is 90817.',
      'Ma OTP: [otp]. Mã OTP là [otp]. Your verification code is [otp].',
    ),
    (
      'no amount, date or time beside a code word',
      <String>[],
      'Code VND 50000. OTP 45,000. 20000 VND code. OTP 02/12/2026',
      'Code VND 50000. OTP 45,000. 20000 VND code. OTP 02/12/2026',
    ),
    (
      'a credit limit',
      <String>[],
      'Credit limit 50,000,000 VND. Available credit limit: VND1,000',
      'Credit limit [balance]. Available credit limit: [balance]',
    ),
    (
      'a masked account, a balance and the owner',
      ['Nguyen Van A'],
      '- VND 10,000\nAccount: 12xxxxx3456\nBalance: VND 1,234,567\nNGUYEN VAN A. Ma tham chieu 123456',
      '- VND 10,000\nAccount: [account]\nBalance: [balance]\n[name]. Ma tham chieu 123456',
    ),
    (
      'the bank account name beside a nickname',
      ['Kai', 'Nguyen Van A'],
      '- VND 10,000\nNGUYEN VAN A chuyen tien',
      '- VND 10,000\n[name] chuyen tien',
    ),
    (
      'a nickname that is part of the bank account name',
      ['Nguyen', 'Nguyen Van A'],
      'NGUYEN VAN A chuyen tien',
      '[name] chuyen tien',
    ),
  ]) {
    test('masks $what, once and for all', () {
      final once = redactBankText(input, ownerNames: owners);
      expect(once, expected);
      expect(redactBankText(once, ownerNames: owners), expected);
    });
  }

  test("masks the owner's name regardless of case and accents", () {
    expect(
      redactBankText('TRAN CAO KHANG chuyen tien cho NGUYEN THI B', ownerNames: ['Trần Cao Khang']),
      '[name] chuyen tien cho NGUYEN THI B',
    );
    expect(
      redactBankText('Người gửi: trần  cao khang.', ownerNames: ['TRAN CAO KHANG']),
      'Người gửi: [name].',
    );
  });

  test('a blank owner name masks nothing extra', () {
    const text = 'TRAN CAO KHANG chuyen tien 45,000VND';
    expect(redactBankText(text), text);
    expect(redactBankText(text, ownerNames: ['', '  ']), text);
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
    final once = redactBankText(dirty, ownerNames: ['Trần Cao Khang']);
    expect(redactBankText(once, ownerNames: ['Trần Cao Khang']), once);
  });
}
