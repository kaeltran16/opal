/// On-device redaction of a bank alert before Pal sees it.
///
/// The device is the only redaction point: the Worker does not redact again.
/// The email patterns are copied from the receipt filters rather than imported,
/// because the email code is being removed.
library;

/// The longest text Pal's bank decision accepts.
const int kMaxBankTextChars = 4000;

final _email = RegExp(r'\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b');

// 13-19 digits, contiguous or grouped by single spaces/hyphens (Visa/MC/Amex)
final _card = RegExp(r'\b\d(?:[ -]?\d){12,18}\b');

// 3-3-4 with required separators; contiguous runs fall to _longNumber instead
final _phone = RegExp(r'(?:\+\d{1,3}[ .-]?)?\(?\d{3}\)?[ .-]\d{3}[ .-]\d{4}\b');

// 9+ contiguous digits. Amounts use separators, so they never form a run this long.
final _longNumber = RegExp(r'\b\d{9,}\b');

// spaces with at most one line break, since a label and its value can sit on
// separate lines
const _gap = r'[^\S\n]*(?:\n[^\S\n]*)?';

// a card's last four after a card word or mask (`ATM 9816`, `**** 4242`); not
// when a currency follows, so `thẻ 2000đ` stays an amount.
final _cardTail = RegExp(
  r'((?<!\p{L})(?:atm|visa|mastercard|jcb|amex|thẻ|card|ending in)'
  '[^\\S\\n]*[:#]?$_gap|[*x•]{2,}[ -]?)'
  r'\d{4}(?!\d|[.,]\d|[^\S\n]*(?:đ|₫|vnd|usd))',
  caseSensitive: false,
  unicode: true,
);

// labels that address the account holder. Beneficiary labels are left out: in
// a transfer they name the counterpart.
final _nameLabel = RegExp(
  r'(?<!\p{L})(?:kính gửi|người dùng|xin chào|chào|khách hàng|họ và tên|họ tên'
  '|dear|hello|hi)(?!\\p{L})[^\\S\\n]*[:,]?$_gap',
  caseSensitive: false,
  unicode: true,
);

// up to five Capitalised words, all on one line. Case-sensitive: with case
// folding, \p{Lu} would match lowercase too.
final _name = RegExp(
  r"\p{Lu}[\p{L}\p{M}'’.-]*(?:[^\S\n]+\p{Lu}[\p{L}\p{M}'’.-]*){0,4}",
  unicode: true,
);

final _address = RegExp(
  r'((?<!\p{L})(?:địa chỉ[^:\n]{0,30}:|(?:shipping|delivery|billing) address:?'
  '|ship to:|giao đến)$_gap)[^\\n]*\\S',
  caseSensitive: false,
  unicode: true,
);

// an account number, possibly masked (`0123xxx789`), after an account label.
// Needs a digit, and stops short of an amount (`TK 45,000`).
final _account = RegExp(
  r'((?<!\p{L})(?:stk|tk|tài khoản|tai khoan|account(?: no\.?| number)?|acct|a/c)'
  '(?!\\p{L})[^\\S\\n]*[:.#]?$_gap)'
  r'(?=[x*•]*\d)[\dx*•]{4,}(?![.,]\d)',
  caseSensitive: false,
  unicode: true,
);

// a balance figure, with its currency, after a balance label
final _balance = RegExp(
  r'((?<!\p{L})(?:số dư(?:[^\S\n]+(?:khả dụng|cuối kỳ|cuối|tk))?'
  r'|so du(?:[^\S\n]+(?:kha dung|cuoi ky|cuoi|tk))?|sdc|sd'
  r'|(?:available|avail\.?)[^\S\n]+(?:balance|bal)|balance|bal)'
  '(?!\\p{L})[^\\S\\n]*:?$_gap)'
  r'(?:(?:vnd|usd)[^\S\n]*|[$₫][^\S\n]*)?[+-]?\d(?:[.,]?\d)*'
  r'(?:[^\S\n]*(?:vnd|usd|đ|₫)(?!\p{L}))?',
  caseSensitive: false,
  unicode: true,
);

/// Masks the account holder's details in a bank alert: their [ownerName],
/// account and card numbers, balance figures, emails, phones and long numbers.
///
/// The transaction amount, its time, the counterpart's name and the transfer
/// note are kept, as they are what Pal reads. The result is capped at
/// [kMaxBankTextChars]. Idempotent.
String redactBankText(String text, {String ownerName = ''}) {
  final out = _redactNames(_maskOwner(text, ownerName)
      .replaceAllMapped(_account, (m) => '${m[1]}[account]')
      .replaceAllMapped(_balance, (m) => '${m[1]}[balance]')
      .replaceAll(_email, '[email]')
      .replaceAll(_card, '[card]')
      .replaceAllMapped(_cardTail, (m) => '${m[1]}[card]')
      .replaceAll(_phone, '[phone]')
      .replaceAll(_longNumber, '[number]')
      .replaceAllMapped(_address, (m) => '${m[1]}[address]'));
  return out.length <= kMaxBankTextChars ? out : out.substring(0, kMaxBankTextChars);
}

String _redactNames(String input) {
  final out = StringBuffer();
  var last = 0;
  for (final label in _nameLabel.allMatches(input)) {
    if (label.start < last) continue;
    final name = _name.matchAsPrefix(input, label.end);
    if (name == null) continue;
    out
      ..write(input.substring(last, label.end))
      ..write('[name]');
    last = name.end;
  }
  out.write(input.substring(last));
  return out.toString();
}

const _accented = {
  'a': 'àáạảãâầấậẩẫăằắặẳẵ',
  'e': 'èéẹẻẽêềếệểễ',
  'i': 'ìíịỉĩ',
  'o': 'òóọỏõôồốộổỗơờớợởỡ',
  'u': 'ùúụủũưừứựửữ',
  'y': 'ỳýỵỷỹ',
  'd': 'đ',
};

final _baseLetter = {
  for (final MapEntry(key: base, value: variants) in _accented.entries)
    for (final v in variants.split('')) v: base,
};

bool _isCombiningMark(int unit) => unit >= 0x0300 && unit <= 0x036F;

/// [text] lowercased with Vietnamese accents stripped, and for each folded code
/// unit the index in [text] it came from.
({String folded, List<int> from}) _fold(String text) {
  final folded = StringBuffer();
  final from = <int>[];
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (_isCombiningMark(unit)) continue;
    final lower = String.fromCharCode(unit).toLowerCase();
    final base = _baseLetter[lower] ?? lower;
    folded.write(base);
    from.addAll(List.filled(base.length, i));
  }
  return (folded: folded.toString(), from: from);
}

/// Replaces [ownerName] in [text] with `[name]`, matched regardless of case,
/// accents and spacing.
String _maskOwner(String text, String ownerName) {
  final pattern = _namePattern(ownerName);
  if (pattern == null) return text;
  final (:folded, :from) = _fold(text);
  final out = StringBuffer();
  var last = 0;
  for (final m in pattern.allMatches(folded)) {
    final start = from[m.start];
    out
      ..write(text.substring(last, start))
      ..write('[name]');
    last = m.end < from.length ? from[m.end] : text.length;
  }
  out.write(text.substring(last));
  return out.toString();
}

/// Whether [text] names [name] as whole words, regardless of case, accents
/// and spacing.
bool mentionsName(String text, String name) =>
    _namePattern(name)?.hasMatch(_fold(text).folded) ?? false;

/// Matches [name] as whole words in folded text; null for a blank name.
RegExp? _namePattern(String name) {
  final words = _fold(name).folded.split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  if (words.isEmpty) return null;
  return RegExp(
    '(?<![\\p{L}\\p{N}])${words.map(RegExp.escape).join(r'\s+')}(?![\\p{L}\\p{N}])',
    unicode: true,
  );
}
