import 'dart:async';

import 'package:clock/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:opal/controllers/providers.dart';
import 'package:opal/data/db/database.dart';
import 'package:opal/data/repositories/repositories.dart';
import 'package:opal/models/models.dart';
import 'package:opal/screens/entry/new_entry_sheet.dart';
import 'package:opal/services/services.dart';
import 'package:opal/theme/app_colors.dart';
import 'package:opal/theme/app_type.dart';
import 'package:opal/util/format.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/flush_provider_timers.dart';
import 'support/golden_harness.dart' show appRouter, goldenClock;
import 'support/today_fixture.dart';

/// Pumps the [NewEntrySheet] inside a ProviderScope + GoRouter so that
/// `context.pop()` resolves and the theme extension is available. An optional
/// [pal] override swaps in a fast mock for the "Type it" parse flow.
Future<EntryRepository> _pumpSheet(
  WidgetTester tester,
  LoopDatabase db, {
  PalService? pal,
  String? notice,
  BankCapture? skip,
  Map<String, Object> prefsValues = const {},
}) async {
  final router = GoRouter(
    initialLocation: '/host',
    routes: [
      GoRoute(
        path: '/host',
        builder: (context, state) => const Scaffold(body: SizedBox.shrink()),
        routes: [
          GoRoute(
            path: 'new',
            builder: (context, state) => NewEntrySheet(notice: notice, skip: skip),
          ),
        ],
      ),
    ],
  );

  // The expense-add path now nudges the budget-alert controller, which reads
  // settings (shared_preferences) — provide a mock instance.
  SharedPreferences.setMockInitialValues(prefsValues);
  final prefs = await SharedPreferences.getInstance();

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        loopDatabaseProvider.overrideWithValue(db),
        sharedPreferencesProvider.overrideWithValue(prefs),
        if (pal != null) palServiceProvider.overrideWithValue(pal),
      ],
      child: MaterialApp.router(
        theme: ThemeData.light().copyWith(
          extensions: [AppColors.light()],
        ),
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();

  // Navigate to the sheet route.
  router.go('/host/new');
  await tester.pumpAndSettle();

  return EntryRepository(db);
}

/// Records one-shot notifications so the full-app test can count alerts.
class _RecordingNotifications implements NotificationService {
  final List<NotificationRequest> oneShots = [];

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> requestPermissions() async => true;

  @override
  Future<void> schedule(NotificationRequest request) async => oneShots.add(request);

  @override
  Future<void> scheduleDaily({
    required int id,
    required String title,
    required String body,
    required TimeOfDay time,
  }) async {}

  @override
  Future<void> cancel(int id) async {}

  @override
  Future<void> cancelAll() async {}
}

void main() {
  testWidgets(
      'typing 5 . 7 5 shows \$5.75 and Add writes a manual expense Entry',
      (WidgetTester tester) async {
    final db = LoopDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final repo = await _pumpSheet(tester, db);

    // Default kind is Expense; the big display renders the "$" prefix and the
    // number as separate runs (design AddSheet). Empty shows the "0" placeholder.
    expect(find.text('\$'), findsOneWidget);
    expect(find.text('0'), findsWidgets);

    // Tap keypad: 5, ., 7, 5 (each key's text is unique to the keypad, which is
    // pinned at the bottom of the sheet).
    Future<void> tapKey(String key) async {
      await tester.tap(find.text(key));
      await tester.pump();
    }

    await tapKey('5');
    await tapKey('.');
    await tapKey('7');
    await tapKey('5');

    // Display reflects the typed amount (number run, "$" rendered separately),
    // light and tabular in the display role.
    expect(find.text('5.75'), findsOneWidget);
    final amount = tester.widget<Text>(find.text('5.75')).style!;
    expect(amount.fontWeight, FontWeight.w300);
    expect(amount.fontSize, AppType.display.fontSize);
    expect(amount.fontFeatures, contains(const FontFeature.tabularFigures()));

    // Tap Add.
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    // An Entry reached the repository: a manual money expense of -5.75.
    final all = await repo.getAll();
    expect(all, hasLength(1));
    final e = all.single;
    expect(e.type, EntryType.money);
    expect(e.source, EntrySource.manual);
    expect(e.amount, closeTo(-5.75, 1e-9));
  });

  group('Add anyway on a bank skip', () {
    final at = DateTime(2026, 9, 27, 18, 5);
    BankCapture skip({double? amount, String? category}) => BankCapture(
          id: 'skip-1',
          captureId: 'cap-1',
          capturedAt: at,
          text: 'redacted',
          add: false,
          reason: 'looks like a refund notice',
          title: 'Refund from Tiki',
          amount: amount,
          category: category,
          occurredAt: at,
        );

    testWidgets('an income skip saves positive, at its own time, linked to the skip',
        (tester) async {
      final db = LoopDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final captures = BankCaptureRepository(db);
      final income = skip(amount: 12.5, category: 'Shopping');
      await captures.record([income], const []);

      final repo = await _pumpSheet(tester, db, skip: income);
      expect(find.text('12.50'), findsOneWidget);
      expect(find.text('Refund from Tiki'), findsOneWidget);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      final e = (await repo.getAll()).single;
      expect(e.source, EntrySource.bank);
      expect(e.amount, closeTo(12.5, 1e-9));
      expect(e.category, 'Shopping');
      expect(e.timestamp, at);
      expect((await captures.forCapture('cap-1')).single.entryId, e.id);
    });

    testWidgets('a skip with no amount waits for one, then saves an expense',
        (tester) async {
      final db = LoopDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final none = skip();
      await BankCaptureRepository(db).record([none], const []);

      final repo = await _pumpSheet(tester, db, skip: none);
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();
      expect(await repo.getAll(), isEmpty);

      await tester.tap(find.text('7'));
      await tester.pump();
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      final e = (await repo.getAll()).single;
      expect(e.amount, closeTo(-7, 1e-9));
      expect(e.title, 'Refund from Tiki');
    });
  });

  testWidgets('Add is disabled until a valid value is entered',
      (WidgetTester tester) async {
    final db = LoopDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final repo = await _pumpSheet(tester, db);

    // Tapping Add with an empty buffer does nothing.
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(await repo.getAll(), isEmpty);
  });

  testWidgets('a manual move entry carries the entered calories',
      (WidgetTester tester) async {
    final db = LoopDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final repo = await _pumpSheet(tester, db);

    // Switch to the Workout segment, then type 30 (minutes) on the keypad.
    await tester.tap(find.text('Workout'));
    await tester.pumpAndSettle();

    Future<void> tapKey(String key) async {
      await tester.tap(find.text(key));
      await tester.pump();
    }

    await tapKey('3');
    await tapKey('0');

    // The calories field sits in the scrollable list; scroll it into view, then
    // enter calories in the move-only optional field (located by its hint).
    final caloriesField = find.byWidgetPredicate((w) =>
        w is TextField && w.decoration?.hintText == 'Calories (optional)');
    await tester.scrollUntilVisible(caloriesField, 80,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(caloriesField, findsOneWidget);
    await tester.enterText(caloriesField, '240');
    await tester.pump();

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    // Add closes the sheet once the entry is written.
    expect(find.byType(NewEntrySheet), findsNothing);

    final all = await repo.getAll();
    expect(all, hasLength(1));
    final e = all.single;
    expect(e.type, EntryType.move);
    expect(e.source, EntrySource.manual);
    expect(e.duration, 30);
    expect(e.calories, 240);
  });

  testWidgets('"Type it" parses "coffee 5" and pre-fills an expense',
      (WidgetTester tester) async {
    final db = LoopDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final repo = await _pumpSheet(
      tester,
      db,
      pal: MockPalService(latency: const Duration(milliseconds: 20)),
    );

    // The "Log with Pal" NL box sits inline at the top of the scrollable list.
    expect(find.text('Log with Pal'), findsOneWidget);

    // Enter natural-language text into the NL field and tap Parse.
    await tester.enterText(find.byType(TextField).first, 'coffee 5');
    await tester.pump();
    await tester.tap(find.text('Parse'));
    await tester.pump(); // kick off parse
    await tester.pump(const Duration(milliseconds: 40)); // fake latency
    await tester.pumpAndSettle();

    // The mock parses "coffee 5" → a $5 expense; the amount flows into the form
    // (the number run "5.00", with the "$" prefix rendered separately).
    expect(find.text('5.00'), findsOneWidget);

    // Tapping Add writes the pre-filled entry, proving type + amount flowed from
    // the parse into the form.
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    final all = await repo.getAll();
    expect(all, hasLength(1));
    final e = all.single;
    expect(e.type, EntryType.money);
    expect(e.amount, closeTo(-5, 1e-9));
    // the parser maps food spend (coffee/dining) to the canonical "Food & Drink"
    // category, so the picker keeps it and the entry persists with that label.
    expect(e.category, 'Food & Drink');
  });

  testWidgets('selecting a category chip persists a canonical category',
      (WidgetTester tester) async {
    // Tall viewport so the category chips clear the pinned keypad and are
    // hit-testable (matches new_entry_quick_picks_test).
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = LoopDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final repo = await _pumpSheet(tester, db);

    await tester.tap(find.text('9'));
    await tester.pump();

    // The canonical category chips render; tap one to select it.
    await tester.tap(find.text('Groceries'));
    await tester.pump();

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    final e = (await repo.getAll()).single;
    expect(e.type, EntryType.money);
    expect(e.category, 'Groceries');
  });

  testWidgets('the typed amount follows the user currency', (tester) async {
    final db = LoopDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await _pumpSheet(tester, db, prefsValues: {'settings.currency': Currency.vnd.code});

    for (final key in ['5', '0', '0', '0']) {
      await tester.tap(find.text(key));
      await tester.pump();
    }

    expect(find.text('5.000'), findsOneWidget);
    expect(find.text(Currency.vnd.symbol), findsOneWidget);
    expect(find.text('\$'), findsNothing);
    // VND has no cents, so the keypad drops its decimal key.
    expect(find.text('.'), findsNothing);
  });

  testWidgets('arriving from an offline Pal explains the hand-off', (tester) async {
    final db = LoopDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await _pumpSheet(tester, db, notice: 'pal-offline');

    expect(find.text("Pal's unreachable. Log it here."), findsOneWidget);
  });

  testWidgets('Cancel closes the sheet without writing', (tester) async {
    final db = LoopDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final repo = await _pumpSheet(tester, db);
    await tester.tap(find.text('5'));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.byType(NewEntrySheet), findsNothing);
    expect(await repo.getAll(), isEmpty);
  });

  testWidgets('a ritual entry logs its typed title', (tester) async {
    final db = LoopDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    final repo = await _pumpSheet(tester, db);
    await tester.tap(find.text('Routine'));
    await tester.pumpAndSettle();

    final title = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == 'Routine title');
    await tester.enterText(title, 'Stretch');
    await tester.pump();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    final e = (await repo.getAll()).single;
    expect(e.type, EntryType.rituals);
    expect(e.title, 'Stretch');
  });

  testWidgets('in the full app, an expense over budget pops the sheet and alerts once',
      (tester) async {
    await withClock(goldenClock, () async {
      final notifications = _RecordingNotifications();
      // the fixture's receipt is already spent, so a whole budget on top crosses it.
      final spend = const TodayDay().goals.dailyBudget.toInt();
      await bootToday(tester, overrides: [
        notificationServiceProvider.overrideWithValue(notifications),
      ]);
      final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
      expect(container.read(settingsRepositoryProvider).budgetAlerts, isTrue);

      unawaited(appRouter(tester).push('/entry/new'));
      await tester.pumpAndSettle();
      for (final key in '$spend'.split('')) {
        await tester.tap(find.descendant(of: find.byType(NewEntrySheet), matching: find.text(key)).last);
        await tester.pump();
      }
      await tester.tap(find.descendant(of: find.byType(NewEntrySheet), matching: find.text('Add')));
      await tester.pumpAndSettle();

      expect(find.byType(NewEntrySheet), findsNothing);
      final manual = (await container.read(entryRepositoryProvider).getAll())
          .where((e) => e.type == EntryType.money && e.source == EntrySource.manual);
      expect(manual.single.amount, -spend);
      expect(notifications.oneShots.single.id, NotificationIds.budgetAlert);
      await flushProviderTimers(tester);
    });
  });
}
