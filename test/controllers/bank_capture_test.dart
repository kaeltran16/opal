import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:opal/controllers/bank_capture.dart';
import 'package:opal/controllers/providers.dart';
import 'package:opal/data/db/database.dart';
import 'package:opal/main.dart' show markRelayWritesUpdated;
import 'package:opal/models/models.dart';
import 'package:opal/services/services.dart';

/// A PalService whose `decideBankCapture` answers through [decide].
class _FakePal implements PalService {
  _FakePal(this.decide);

  final FutureOr<List<BankVerdict>> Function(BankCaptureContext context) decide;
  final contexts = <BankCaptureContext>[];

  @override
  Future<List<BankVerdict>> decideBankCapture(BankCaptureContext context) async {
    contexts.add(context);
    return decide(context);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _channel = MethodChannel('opal/watch.bank-test');

final _capturedAt = DateTime.now().subtract(const Duration(minutes: 1));

BankVerdict _coffee(BankCaptureContext c) =>
    BankVerdict(add: true, title: 'Coffee', amount: -45000, category: 'Food', at: c.capturedAt);

BankVerdict _otp(BankCaptureContext c) =>
    BankVerdict(add: false, reason: 'looks like an OTP', title: '', at: c.capturedAt);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  late LoopDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'settings.displayName': 'Nguyen Van A'});
    prefs = await SharedPreferences.getInstance();
    db = LoopDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
  });

  ProviderContainer engine(PalService pal, {Duration? timeout}) {
    final c = ProviderContainer(overrides: [
      loopDatabaseProvider.overrideWithValue(db),
      palServiceProvider.overrideWithValue(pal),
      sharedPreferencesProvider.overrideWithValue(prefs),
      if (timeout != null)
        bankCaptureProvider.overrideWith((ref) => BankCapturePipeline(ref, decideTimeout: timeout)),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  BankCapturePipeline pipeline(PalService pal) => engine(pal).read(bankCaptureProvider);

  Future<List<Entry>> entries() => engine(_FakePal((_) => [])).read(entryRepositoryProvider).getAll();

  Future<int> captureRows() async => (await db.select(db.bankCaptures).get()).length;

  test('an add writes a bank entry and replies what was added', () async {
    final reply = await pipeline(_FakePal((c) => [_coffee(c)]))
        .capture(id: 'cap-1', text: 'Chi 45,000 VND tai Coffee', capturedAt: _capturedAt);

    expect(reply, {WatchKeys.type: WatchKeys.bank, WatchKeys.line: 'Added: Coffee \$45,000'});
    final saved = await entries();
    expect(saved, hasLength(1));
    expect(saved.single.amount, -45000);
    expect(saved.single.source, EntrySource.bank);
    expect(saved.single.sourceRef, 'cap-1');
    expect(saved.single.type, EntryType.money);
  });

  test('a skip writes no entry and replies the reason', () async {
    final reply = await pipeline(_FakePal((c) => [_otp(c)]))
        .capture(id: 'cap-1', text: 'Your OTP is 123456', capturedAt: _capturedAt);

    expect(reply, {WatchKeys.type: WatchKeys.bank, WatchKeys.line: 'Skipped: looks like an OTP'});
    expect(await entries(), isEmpty);
    expect(await captureRows(), 1);
  });

  test('several transactions reply one line each', () async {
    final reply = await pipeline(_FakePal((c) => [_coffee(c), _otp(c)]))
        .capture(id: 'cap-1', text: 'two alerts', capturedAt: _capturedAt);

    expect(reply[WatchKeys.line], 'Added: Coffee \$45,000\nSkipped: looks like an OTP');
  });

  test('a text that redacts to nothing replies without error or asking Pal', () async {
    final pal = _FakePal((c) => [_coffee(c)]);

    final reply = await pipeline(pal).capture(id: 'cap-1', text: '   ', capturedAt: _capturedAt);

    expect(reply, {WatchKeys.type: WatchKeys.bank, WatchKeys.line: 'Nothing to capture'});
    expect(pal.contexts, isEmpty);
  });

  test('the same capture id twice asks Pal once, writes once and replies the same', () async {
    final pal = _FakePal((c) => [_coffee(c), _otp(c)]);
    final p = pipeline(pal);

    final first = await p.capture(id: 'cap-1', text: 'Coffee 45,000', capturedAt: _capturedAt);
    final second = await p.capture(id: 'cap-1', text: 'Coffee 45,000', capturedAt: _capturedAt);

    expect(second, first);
    expect(pal.contexts, hasLength(1));
    expect(await entries(), hasLength(1));
    expect(await captureRows(), 2);
  });

  test('the same capture id sent together still asks Pal once', () async {
    final pal = _FakePal((c) => [_coffee(c)]);
    final p = pipeline(pal);

    final replies = await Future.wait([
      p.capture(id: 'cap-1', text: 'Coffee 45,000', capturedAt: _capturedAt),
      p.capture(id: 'cap-1', text: 'Coffee 45,000', capturedAt: _capturedAt),
    ]);

    expect(replies[1], replies[0]);
    expect(pal.contexts, hasLength(1));
    expect(await entries(), hasLength(1));
  });

  test('two captures sent together run one after the other', () async {
    final gates = <Completer<List<BankVerdict>>>[];
    final pal = _FakePal((_) {
      final gate = Completer<List<BankVerdict>>();
      gates.add(gate);
      return gate.future;
    });
    final p = pipeline(pal);

    final first = p.capture(id: 'cap-1', text: 'Coffee 45,000', capturedAt: _capturedAt);
    final second = p.capture(id: 'cap-2', text: 'Tea 30,000', capturedAt: _capturedAt);
    await pumpEventQueue();
    expect(pal.contexts.map((c) => c.text), ['Coffee 45,000']);

    gates[0].complete([_coffee(pal.contexts[0])]);
    await first;
    await pumpEventQueue();
    expect(pal.contexts.map((c) => c.text), ['Coffee 45,000', 'Tea 30,000']);

    gates[1].complete([_otp(pal.contexts[1])]);
    expect((await second)[WatchKeys.line], 'Skipped: looks like an OTP');
  });

  test('Pal reads the redacted text, never the raw one', () async {
    final pal = _FakePal((c) => [_coffee(c)]);

    await pipeline(pal).capture(
      id: 'cap-1',
      text: 'NGUYEN VAN A: TK 0123456789 -45,000 VND to NGUYEN THI B',
      capturedAt: _capturedAt,
    );

    final text = pal.contexts.single.text;
    expect(text, isNot(contains('NGUYEN VAN A')));
    expect(text, isNot(contains('0123456789')));
    expect(text, contains('NGUYEN THI B'));
    expect(text, contains('45,000'));
  });

  test('Pal reads money entries from 6 hours before the capture on', () async {
    final repo = engine(_FakePal((_) => [])).read(entryRepositoryProvider);
    Entry entry(String title, Duration before, {EntryType type = EntryType.money, double? amount = -10}) =>
        Entry(
          id: title,
          timestamp: _capturedAt.subtract(before),
          type: type,
          title: title,
          amount: amount,
          source: EntrySource.manual,
        );
    await repo.insert(entry('too old', const Duration(hours: 7)));
    await repo.insert(entry('lunch', const Duration(hours: 5)));
    await repo.insert(entry('run', const Duration(hours: 1), type: EntryType.move, amount: null));
    await repo.insert(entry('tea', const Duration(minutes: 30)));
    final pal = _FakePal((c) => [_coffee(c)]);

    await pipeline(pal).capture(id: 'cap-1', text: 'Coffee 45,000', capturedAt: _capturedAt);

    expect(pal.contexts.single.recentEntries.map((e) => e.title), ['tea', 'lunch']);
  });

  test('Pal reads the history of recipients the text names, as the entries read now', () async {
    final c = engine(_FakePal((_) => []));
    final entryRepo = c.read(entryRepositoryProvider);
    Entry spend(String id, String title) => Entry(
          id: id,
          timestamp: _capturedAt.subtract(const Duration(days: 2)),
          type: EntryType.money,
          title: title,
          amount: -20000,
          category: 'Food',
          source: EntrySource.bank,
        );
    BankCapture row(String id, String entryId, String counterparty, int daysAgo) => BankCapture(
          id: id,
          captureId: 'old-$id',
          capturedAt: _capturedAt.subtract(Duration(days: daysAgo)),
          text: 'old',
          add: true,
          title: 'stored $id',
          amount: -20000,
          category: 'Food',
          occurredAt: _capturedAt.subtract(Duration(days: daysAgo)),
          counterparty: counterparty,
          entryId: entryId,
        );
    await c.read(bankCaptureRepositoryProvider).record([
      row('r1', 'e1', 'NGUYEN THI B', 3),
      row('r2', 'e2', 'NGUYEN THI B', 2),
      row('r3', 'e3', 'TRAN VAN C', 1),
    ], [
      spend('e1', 'Coffee cart'),
      spend('e2', 'Coffee cart'),
      spend('e3', 'Rent'),
    ]);
    await entryRepo.upsert(spend('e1', 'Morning coffee').copyWith(category: 'Treats'));
    await entryRepo.deleteById('e2');
    final pal = _FakePal((c) => [_coffee(c)]);

    await pipeline(pal).capture(id: 'cap-1', text: 'Chuyen 20,000 den nguyễn thị b', capturedAt: _capturedAt);

    final recipients = pal.contexts.single.recipients;
    expect(
      recipients.map((r) => (r.name, r.title, r.category, r.deleted)),
      [
        ('NGUYEN THI B', 'stored r2', 'Food', true),
        ('NGUYEN THI B', 'Morning coffee', 'Treats', false),
      ],
    );
  });

  test("the owner's name is no counterparty, so transfers naming only them share no history",
      () async {
    await prefs.setString('settings.displayName', 'Kai');
    await prefs.setString('settings.bankAccountName', 'Nguyen Van A');
    BankVerdict transfer(BankCaptureContext c, String counterparty) => BankVerdict(
        add: true, title: 'Transfer', amount: -10000, at: c.capturedAt, counterparty: counterparty);
    final pal = _FakePal((c) => [
          transfer(c, '[name]'),
          transfer(c, 'NGUYỄN  VĂN A.'),
          transfer(c, 'kai'),
          transfer(c, 'TRAN THI KAI'),
        ]);
    final p = pipeline(pal);

    await p.capture(
        id: 'cap-1', text: '- VND 10,000\nNGUYEN VAN A chuyen tien', capturedAt: _capturedAt);
    await p.capture(
        id: 'cap-2', text: '- VND 20,000\nNGUYEN VAN A chuyen tien, Kai', capturedAt: _capturedAt);

    expect(pal.contexts.last.text, '- VND 20,000\n[name] chuyen tien, [name]');
    expect(pal.contexts.last.recipients, isEmpty);
    final rows = await engine(pal).read(bankCaptureRepositoryProvider).forCapture('cap-1');
    expect(rows.map((r) => r.counterparty), [null, null, null, 'TRAN THI KAI']);
  });

  test('Pal failing replies an error and writes nothing', () async {
    final reply = await pipeline(_FakePal((_) => throw const PalException('offline')))
        .capture(id: 'cap-1', text: 'Coffee 45,000', capturedAt: _capturedAt);

    expect(reply[WatchKeys.error], isA<String>());
    expect(await entries(), isEmpty);
    expect(await captureRows(), 0);
  });

  test('Pal too slow replies an error and writes nothing, even if it answers later', () async {
    final late = Completer<List<BankVerdict>>();
    final pal = _FakePal((_) => late.future);
    final p = engine(pal, timeout: const Duration(milliseconds: 20)).read(bankCaptureProvider);

    final reply = await p.capture(id: 'cap-1', text: 'Coffee 45,000', capturedAt: _capturedAt);
    late.complete([_coffee(pal.contexts.single)]);
    await pumpEventQueue();

    expect(reply[WatchKeys.error], isA<String>());
    expect(await entries(), isEmpty);
    expect(await captureRows(), 0);
  });

  test('a relay write refreshes open entry and bank capture views', () async {
    final c = engine(_FakePal((_) => []));
    var entryEmits = 0;
    var skipEmits = 0;
    final subs = [
      c.read(entryRepositoryProvider).watchAll().listen((_) => entryEmits++),
      c.read(bankCaptureRepositoryProvider).watchSkipped(DateTime.now()).listen((_) => skipEmits++),
    ];
    addTearDown(() => Future.wait(subs.map((s) => s.cancel())));
    await pumpEventQueue();
    expect((entryEmits, skipEmits), (1, 1));

    markRelayWritesUpdated(db);
    await pumpEventQueue();

    expect((entryEmits, skipEmits), (2, 2));
  });

  group('drainBankQueue', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;
    late List<Map<String, Object?>> queue;

    setUp(() {
      calls = [];
      queue = [];
      messenger.setMockMethodCallHandler(_channel, (call) async {
        calls.add(call);
        return call.method == 'bankQueue' ? queue : null;
      });
    });

    tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    Map<String, Object?> item(String id, String text) => {
          WatchKeys.id: id,
          WatchKeys.text: text,
          WatchKeys.date: _capturedAt.millisecondsSinceEpoch,
        };

    test('captures each queued item and acks only those that did not fail', () async {
      queue = [item('ok', 'Coffee 45,000'), item('bad', 'fail')];
      final pal = _FakePal((c) => c.text == 'fail' ? throw const PalException('boom') : [_coffee(c)]);

      await drainBankQueue(pipeline(pal), channel: _channel);

      final acks = calls.where((c) => c.method == 'bankDone').map((c) => c.arguments);
      expect(acks, [
        {WatchKeys.id: 'ok'},
      ]);
      expect(pal.contexts.map((c) => c.text), ['Coffee 45,000', 'fail']);
      expect((await entries()).single.sourceRef, 'ok');
    });

    test('hands Pal the queued capture time in local time', () async {
      queue = [item('ok', 'Coffee 45,000')];
      final pal = _FakePal((c) => [_coffee(c)]);

      await drainBankQueue(pipeline(pal), channel: _channel);

      final at = pal.contexts.single.capturedAt;
      expect(at.isUtc, isFalse);
      expect(at.millisecondsSinceEpoch, _capturedAt.millisecondsSinceEpoch);
    });

    test('purges skips older than 30 days', () async {
      final now = DateTime.now();
      BankCapture skip(String id, int daysAgo) => BankCapture(
            id: id,
            captureId: id,
            capturedAt: now.subtract(Duration(days: daysAgo)),
            text: 'otp',
            add: false,
            reason: 'looks like an OTP',
            title: '',
            occurredAt: now.subtract(Duration(days: daysAgo)),
          );
      final c = engine(_FakePal((_) => []));
      await c.read(bankCaptureRepositoryProvider).record([skip('old', 31), skip('recent', 29)], []);

      await drainBankQueue(c.read(bankCaptureProvider), channel: _channel);

      final left = await db.select(db.bankCaptures).get();
      expect(left.map((r) => r.id), ['recent']);
    });

    test('does nothing without a native side', () async {
      messenger.setMockMethodCallHandler(_channel, null);
      final pal = _FakePal((c) => [_coffee(c)]);

      await drainBankQueue(pipeline(pal), channel: _channel);

      expect(pal.contexts, isEmpty);
    });
  });
}
