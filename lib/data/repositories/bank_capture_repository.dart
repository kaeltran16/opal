import 'package:drift/drift.dart';

import '../../models/models.dart';
import '../db/database.dart';
import '../db/mappers.dart';

/// Reads/writes [BankCapture] verdicts and the entries they produce.
class BankCaptureRepository {
  BankCaptureRepository(this._db);

  final LoopDatabase _db;

  /// Writes [captures] and [entries] in one transaction.
  Future<void> record(List<BankCapture> captures, List<Entry> entries) =>
      _db.transaction(() async {
        for (final e in entries) {
          await _db.into(_db.entries).insert(e.toCompanion());
        }
        for (final c in captures) {
          await _db.into(_db.bankCaptures).insert(c.toCompanion());
        }
      });

  Future<List<BankCapture>> forCapture(String captureId) async {
    final q = _db.select(_db.bankCaptures)
      ..where((t) => t.captureId.equals(captureId))
      ..orderBy([(t) => OrderingTerm.asc(t.id)]);
    return (await q.get()).map((r) => r.toModel()).toList();
  }

  /// Rows with an entry and a counterparty, newest first.
  Future<List<BankCapture>> linkedToEntries() async {
    final q = _db.select(_db.bankCaptures)
      ..where((t) => t.entryId.isNotNull() & t.counterparty.isNotNull())
      ..orderBy([(t) => OrderingTerm.desc(t.capturedAt)]);
    return (await q.get()).map((r) => r.toModel()).toList();
  }

  SimpleSelectStatement<$BankCapturesTable, BankCaptureRow> _skipped(
          DateTime now) =>
      _db.select(_db.bankCaptures)
        ..where((t) =>
            t.isAdd.equals(false) &
            t.entryId.isNull() &
            t.capturedAt.isBiggerOrEqualValue(now.subtract(skippedRetention)))
        ..orderBy([(t) => OrderingTerm.desc(t.capturedAt)]);

  Stream<List<BankCapture>> watchSkipped(DateTime now) => _skipped(now)
      .watch()
      .map((rows) => rows.map((r) => r.toModel()).toList());

  Stream<int> watchUnseenSkipped(DateTime now) =>
      (_skipped(now)..where((t) => t.seen.equals(false)))
          .watch()
          .map((rows) => rows.length);

  Stream<DateTime?> watchLastCapture() {
    final q = _db.select(_db.bankCaptures)
      ..orderBy([(t) => OrderingTerm.desc(t.capturedAt)])
      ..limit(1);
    return q
        .watch()
        .map((rows) => rows.isEmpty ? null : rows.first.capturedAt);
  }

  Future<void> markSkippedSeen() => (_db.update(_db.bankCaptures)
        ..where((t) => t.isAdd.equals(false) & t.entryId.isNull()))
      .write(const BankCapturesCompanion(seen: Value(true)));

  /// Inserts [entry] and links it to the skip [id], so it leaves the list.
  Future<void> resolveSkip(String id, Entry entry) =>
      _db.transaction(() async {
        await _db.into(_db.entries).insert(entry.toCompanion());
        await (_db.update(_db.bankCaptures)..where((t) => t.id.equals(id)))
            .write(BankCapturesCompanion(entryId: Value(entry.id)));
      });

  /// Deletes unresolved skips older than [skippedRetention]; returns the count.
  Future<int> purgeSkipped(DateTime now) => (_db.delete(_db.bankCaptures)
        ..where((t) =>
            t.isAdd.equals(false) &
            t.entryId.isNull() &
            t.capturedAt.isSmallerThanValue(now.subtract(skippedRetention))))
      .go();
}
