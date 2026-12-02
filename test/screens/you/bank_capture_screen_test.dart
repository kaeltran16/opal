import 'package:clock/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:opal/controllers/providers.dart';
import 'package:opal/data/db/database.dart';
import 'package:opal/data/repositories/repositories.dart';
import 'package:opal/data/seed/seed_data.dart';
import 'package:opal/models/models.dart';
import 'package:opal/router.dart';
import 'package:opal/screens/entry/new_entry_sheet.dart';
import 'package:opal/screens/you/bank_capture_screen.dart';
import 'package:opal/services/pal/mock_pal_service.dart';
import 'package:opal/theme/theme.dart';

import '../../support/flush_provider_timers.dart';
import '../../support/golden_harness.dart' show appRouter, bootApp;

final _now = DateTime(2026, 9, 28, 9, 30);

BankCapture _skip(
  String id, {
  required Duration ago,
  required String reason,
  required String title,
  double? amount,
}) {
  final at = _now.subtract(ago);
  return BankCapture(
    id: id,
    captureId: 'cap-$id',
    capturedAt: at,
    text: 'redacted $id',
    add: false,
    reason: reason,
    title: title,
    amount: amount,
    occurredAt: at,
  );
}

final _otp = _skip('otp', ago: const Duration(hours: 5), reason: 'looks like an OTP', title: 'OTP');
final _repeat = _skip('repeat',
    ago: const Duration(hours: 1),
    reason: 'repeats an entry',
    title: 'Highlands Coffee',
    amount: -4.5);

/// Boots the app on Bank capture with [skips] already recorded.
Future<(BankCaptureRepository, EntryRepository)> _pump(WidgetTester tester, List<BankCapture> skips) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final db = LoopDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final repo = BankCaptureRepository(db);
  await repo.record(skips, const []);

  await tester.pumpWidget(ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      loopDatabaseProvider.overrideWithValue(db),
      palServiceProvider.overrideWithValue(MockPalService(latency: Duration.zero, seed: 0)),
    ],
    child: MaterialApp.router(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, extensions: [AppColors.light()]),
      routerConfig: createRouter(initialLocation: '/you/bank'),
    ),
  ));
  await tester.pumpAndSettle();
  return (repo, EntryRepository(db));
}

void _bankTest(String name, Future<void> Function(WidgetTester tester) body) {
  testWidgets(name, (tester) async {
    await withClock(Clock.fixed(_now), () async {
      await body(tester);
      await flushProviderTimers(tester);
    });
  });
}

/// A drift stream's first value. Its query only completes on real time, which
/// a widget test's fake clock never advances on its own.
Future<T> _first<T>(WidgetTester tester, Stream<T> stream) async =>
    (await tester.runAsync(() => stream.first)) as T;

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  _bankTest('lists the skips newest first with their reasons and marks them seen',
      (tester) async {
    final (repo, _) = await _pump(tester, [_otp, _repeat]);

    expect(find.text('Skipped'), findsOneWidget);
    expect(find.text('Looks like an OTP'), findsOneWidget);
    expect(find.text('Repeats an entry'), findsOneWidget);
    expect(find.text('\$4.50'), findsOneWidget);
    expect(find.text('No amount'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Highlands Coffee')).dy,
        lessThan(tester.getTopLeft(find.text('OTP')).dy));
    expect(find.text('Today, 8:30 AM'), findsOneWidget);
    expect(await _first(tester, repo.watchUnseenSkipped(_now)), 0);
  });

  _bankTest('with no skips there is no skipped section and no captures yet',
      (tester) async {
    await _pump(tester, const []);

    expect(find.text('Skipped'), findsNothing);
    expect(find.text('Add anyway'), findsNothing);
    expect(find.text('No captures yet'), findsOneWidget);
    expect(find.text('Capture every alert'), findsOneWidget);
  });

  _bankTest('Back Tap steps cover the share sheet and clipboard, with no link while unset',
      (tester) async {
    await _pump(tester, const []);

    expect(backTapShortcutUrl, isEmpty);
    expect(find.text('Catch one it missed'), findsOneWidget);
    expect(find.textContaining('share sheet'), findsOneWidget);
    expect(find.textContaining('clipboard'), findsOneWidget);
    expect(find.text('Add the shortcut'), findsNothing);
  });

  _bankTest('the bank account name saves as typed and shows again on return', (tester) async {
    await _pump(tester, const []);
    final field = find.widgetWithText(TextField, 'As your bank writes it');
    await tester.ensureVisible(field);

    await tester.enterText(find.byType(TextField), 'Nguyen Van A');
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(SettingsRepository(prefs).bankAccountName, 'Nguyen Van A');

    final router = GoRouter.of(tester.element(find.byType(BankCaptureScreen)));
    router.go('/you');
    await tester.pumpAndSettle();
    expect(find.byType(BankCaptureScreen), findsNothing);
    router.go('/you/bank');
    await tester.pumpAndSettle();

    expect(find.widgetWithText(TextField, 'Nguyen Van A'), findsOneWidget);
  });

  _bankTest('Add anyway opens the sheet pre-filled; Add logs a bank entry and the item leaves',
      (tester) async {
    final (repo, entries) = await _pump(tester, [_otp, _repeat]);

    await _tap(tester, find.bySemanticsLabel('Add anyway: Highlands Coffee'));
    expect(find.byType(NewEntrySheet), findsOneWidget);
    final sheet = find.byType(NewEntrySheet);
    expect(find.descendant(of: sheet, matching: find.text('4.50')), findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('Highlands Coffee')), findsOneWidget);

    await _tap(tester, find.text('Add'));

    expect(find.byType(NewEntrySheet), findsNothing);
    expect(find.text('Highlands Coffee'), findsNothing);
    expect(find.text('OTP'), findsOneWidget);
    final skipped = await _first(tester, repo.watchSkipped(_now));
    expect(skipped.map((s) => s.id), ['otp']);
    final entry = (await entries.getAll()).single;
    expect(entry.source, EntrySource.bank);
    expect(entry.title, 'Highlands Coffee');
    expect(entry.amount, closeTo(-4.5, 1e-9));
    expect(entry.timestamp, _repeat.occurredAt);
    expect((await repo.forCapture('cap-repeat')).single.entryId, entry.id);
  });

  _bankTest('closing the sheet keeps the item', (tester) async {
    final (repo, _) = await _pump(tester, [_repeat]);

    await _tap(tester, find.bySemanticsLabel('Add anyway: Highlands Coffee'));
    await _tap(tester, find.text('Cancel'));

    expect(find.byType(NewEntrySheet), findsNothing);
    expect(find.text('Highlands Coffee'), findsOneWidget);
    expect((await _first(tester, repo.watchSkipped(_now))).map((s) => s.id), ['repeat']);
  });

  _bankTest("the seeded bank entry shows in the money area's list, and swiping deletes it",
      (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await bootApp(tester);
    appRouter(tester).go('/areas/money');
    await tester.pumpAndSettle();

    final row = find.text(SeedData.bankEntryTitle);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.drag(row, const Offset(-500, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(find.text(SeedData.bankEntryTitle), findsNothing);
    final db = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first))
        .read(loopDatabaseProvider);
    final left = await EntryRepository(db).getAll();
    expect(left.where((e) => e.source == EntrySource.bank), isEmpty);
  });
}
