/// How long a skipped capture stays in the Bank capture list.
const skippedRetention = Duration(days: 30);

/// One Pal verdict on a captured bank notification. A capture can hold
/// several (one per transaction in the text), sharing [captureId].
class BankCapture {
  const BankCapture({
    required this.id,
    required this.captureId,
    required this.capturedAt,
    required this.text,
    required this.add,
    required this.title,
    required this.occurredAt,
    this.reason,
    this.amount,
    this.category,
    this.counterparty,
    this.entryId,
    this.seen = false,
  });

  final String id;
  final String captureId;
  final DateTime capturedAt;

  /// The redacted text Pal saw.
  final String text;

  /// True when Pal chose to add; false for a skip.
  final bool add;
  final String? reason;
  final String title;

  /// Signed: negative = expense, positive = income. Null when unreadable.
  final double? amount;
  final String? category;
  final DateTime occurredAt;
  final String? counterparty;

  /// The money entry this verdict produced or was resolved into.
  final String? entryId;
  final bool seen;

  @override
  String toString() => 'BankCapture(id: $id, add: $add, title: $title)';
}
