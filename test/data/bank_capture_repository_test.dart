import 'package:clock/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opal/data/db/database.dart';
import 'package:opal/data/repositories/repositories.dart';
import 'package:opal/models/models.dart';

final _now = DateTime(2026, 12, 2, 12);

BankCapture _capture(
  String id, {
  String captureId = 'c1',
  bool add = false,
  DateTime? at,
  String? entryId,
  String? counterparty,
}) =>
    BankCapture(
      id: id,
      captureId: captureId,
      capturedAt: at ?? _now,
      text: 'text $id',
      add: add,
      reason: add ? null : 'looks like an OTP',
      title: 'Coffee',
      amount: 4.5,
      category: 'Food',
      occurredAt: at ?? _now,
      counterparty: counterparty,
      entryId: entryId,
    );

Entry _entry(String id) => Entry(
      id: id,
      timestamp: _now,
      type: EntryType.money,
      title: 'Coffee',
      amount: -4.5,
      category: 'Food',
      source: EntrySource.bank,
    );

void main() {
  late LoopDatabase db;
  late BankCaptureRepository repo;
  late EntryRepository entries;

  setUp(() {
    db = LoopDatabase.forTesting(NativeDatabase.memory());
    repo = BankCaptureRepository(db);
    entries = EntryRepository(db);
  });
  tearDown(() => db.close());

  test('an entry with source bank round-trips', () async {
    await entries.insert(_entry('e1'));
    final all = await entries.getAll();
    expect(all.single.source, EntrySource.bank);
  });

  test('record stores entries and rows together, found by capture id', () async {
    await repo.record(
        [_capture('r1', add: true, entryId: 'e1', counterparty: 'CAFE')],
        [_entry('e1')]);

    expect((await entries.getAll()).map((e) => e.id), ['e1']);
    final rows = await repo.forCapture('c1');
    expect(rows.single.entryId, 'e1');
    expect(rows.single.add, isTrue);
    expect(await repo.forCapture('other'), isEmpty);
  });

  test('record is all or nothing when an entry insert fails', () async {
    await entries.insert(_entry('e1'));

    // e2 inserts fine, then e1 collides: without a transaction e2 would stay
    await expectLater(
        repo.record([_capture('r1', add: true, entryId: 'e2')],
            [_entry('e2'), _entry('e1')]),
        throwsA(anything));

    expect(await repo.forCapture('c1'), isEmpty);
    expect((await entries.getAll()).map((e) => e.id), ['e1']);
  });

  test('skipped list keeps 29 days, drops 31, and purge matches', () async {
    await withClock(Clock.fixed(_now), () async {
      await repo.record([
        _capture('old', at: _now.subtract(const Duration(days: 31))),
        _capture('recent', at: _now.subtract(const Duration(days: 29))),
      ], []);

      final listed = await repo.watchSkipped(_now).first;
      expect(listed.map((c) => c.id), ['recent']);

      expect(await repo.purgeSkipped(_now), 1);
      expect((await repo.forCapture('c1')).map((c) => c.id), ['recent']);
    });
  });

  test('purge keeps rows linked to an entry however old', () async {
    final old = _now.subtract(const Duration(days: 90));
    await repo.record(
        [_capture('r1', add: true, at: old, entryId: 'e1', counterparty: 'X')],
        [_entry('e1')]);

    expect(await repo.purgeSkipped(_now), 0);
    expect(await repo.forCapture('c1'), hasLength(1));
  });

  test('resolveSkip moves a skip from the list to linkedToEntries', () async {
    await repo.record([_capture('s1', counterparty: 'NGUYEN')], []);
    expect(await repo.linkedToEntries(), isEmpty);

    await repo.resolveSkip('s1', _entry('e9'));

    expect(await repo.watchSkipped(_now).first, isEmpty);
    final linked = await repo.linkedToEntries();
    expect(linked.single.entryId, 'e9');
    expect((await entries.getAll()).single.id, 'e9');
  });

  test('linkedToEntries needs a counterparty and lists newest first', () async {
    await repo.record([
      _capture('a',
          captureId: 'a',
          add: true,
          entryId: 'e1',
          counterparty: 'A',
          at: _now.subtract(const Duration(days: 2))),
      _capture('b',
          captureId: 'b',
          add: true,
          entryId: 'e2',
          counterparty: 'B',
          at: _now),
      _capture('c', captureId: 'c', add: true, entryId: 'e3'),
    ], [
      _entry('e1'),
      _entry('e2'),
      _entry('e3'),
    ]);

    expect((await repo.linkedToEntries()).map((c) => c.id), ['b', 'a']);
  });

  test('markSkippedSeen drops the unseen count to zero', () async {
    await repo.record([_capture('s1'), _capture('s2', captureId: 'c2')], []);
    expect(await repo.watchUnseenSkipped(_now).first, 2);

    await repo.markSkippedSeen();

    expect(await repo.watchUnseenSkipped(_now).first, 0);
    expect((await repo.watchSkipped(_now).first), hasLength(2));
  });

  test('watchLastCapture is the newest capture time, null when none', () async {
    expect(await repo.watchLastCapture().first, isNull);
    await repo.record([
      _capture('a', at: _now.subtract(const Duration(hours: 5))),
      _capture('b', captureId: 'c2', at: _now),
    ], []);
    expect(await repo.watchLastCapture().first, _now);
  });
}
