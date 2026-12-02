import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../data/db/database.dart';
import '../data/repositories/repositories.dart';
import '../models/models.dart';
import '../services/services.dart';
import '../util/dates.dart';
import '../util/format.dart' show Currency;
import '../analysis/correlations.dart';
import 'correlations_controller.dart';
import 'weekly_plan_controller.dart';

part 'providers.g.dart';

/// `retry:` for a provider whose failure must show at once: riverpod's
/// auto-retry holds a failure as loading (and keeps every watcher loading)
/// until its retries give up.
Duration? noRetry(int retryCount, Object error) => null;

// ---------------------------------------------------------------------------
// Database
// ---------------------------------------------------------------------------

/// The app's single [LoopDatabase]. Overridden in tests with an in-memory
/// `LoopDatabase.forTesting(NativeDatabase.memory())`. Closed on dispose.
@Riverpod(keepAlive: true)
LoopDatabase loopDatabase(Ref ref) {
  final db = LoopDatabase();
  ref.onDispose(db.close);
  return db;
}

// ---------------------------------------------------------------------------
// shared_preferences (injected at app start)
// ---------------------------------------------------------------------------

/// The loaded [SharedPreferences] instance. MUST be overridden in `main()`
/// (and in tests) with the awaited instance — it is async to obtain, so the
/// base provider throws to surface a missing override early.
@Riverpod(keepAlive: true)
SharedPreferences sharedPreferences(Ref ref) {
  throw UnimplementedError(
    'sharedPreferencesProvider must be overridden with the awaited instance',
  );
}

// ---------------------------------------------------------------------------
// Repositories
// ---------------------------------------------------------------------------

@Riverpod(keepAlive: true)
EntryRepository entryRepository(Ref ref) =>
    EntryRepository(ref.watch(loopDatabaseProvider));

@Riverpod(keepAlive: true)
GoalsRepository goalsRepository(Ref ref) =>
    GoalsRepository(ref.watch(loopDatabaseProvider));

@Riverpod(keepAlive: true)
RitualRepository ritualRepository(Ref ref) =>
    RitualRepository(ref.watch(loopDatabaseProvider));

@Riverpod(keepAlive: true)
PalNoteRepository palNoteRepository(Ref ref) =>
    PalNoteRepository(ref.watch(loopDatabaseProvider));

@Riverpod(keepAlive: true)
BankCaptureRepository bankCaptureRepository(Ref ref) =>
    BankCaptureRepository(ref.watch(loopDatabaseProvider));

@Riverpod(keepAlive: true)
RoutineRepository routineRepository(Ref ref) =>
    RoutineRepository(ref.watch(loopDatabaseProvider));

@Riverpod(keepAlive: true)
WorkoutRepository workoutRepository(Ref ref) =>
    WorkoutRepository(ref.watch(loopDatabaseProvider));

@Riverpod(keepAlive: true)
WeeklyPlanRepository weeklyPlanRepository(Ref ref) =>
    WeeklyPlanRepository(ref.watch(loopDatabaseProvider));

@Riverpod(keepAlive: true)
BudgetEnvelopeRepository budgetEnvelopeRepository(Ref ref) =>
    BudgetEnvelopeRepository(ref.watch(loopDatabaseProvider));

@Riverpod(keepAlive: true)
NutritionRepository nutritionRepository(Ref ref) =>
    NutritionRepository(ref.watch(loopDatabaseProvider));

@Riverpod(keepAlive: true)
SleepRepository sleepRepository(Ref ref) =>
    SleepRepository(ref.watch(loopDatabaseProvider));

@Riverpod(keepAlive: true)
MoodRepository moodRepository(Ref ref) =>
    MoodRepository(ref.watch(loopDatabaseProvider));

/// The exercise catalog (name-ascending), streamed from [RoutineRepository].
/// Powers the Exercise Library (U11); U12/U13 reuse the same source.
@riverpod
Stream<List<Exercise>> exercises(Ref ref) =>
    ref.watch(routineRepositoryProvider).watchExercises();

// Live collection streams watched by view-model providers so an edit to a
// *secondary* table re-emits even when the provider's primary `await for`
// stream is unchanged (e.g. editing a ritual routine refreshes Today, which is
// otherwise driven by the entries stream). Mirrors [goalsStream].

/// Live ritual routines (Today / Rituals).
///
/// No retry: a failing local query would fail again, and retrying holds the
/// screen on loading.
@Riverpod(retry: noRetry)
Stream<List<RitualRoutine>> ritualRoutinesStream(Ref ref) =>
    ref.watch(ritualRepositoryProvider).watchRoutines();

/// Live workout routines (Move / Weekly plan).
@riverpod
Stream<List<Routine>> workoutRoutinesStream(Ref ref) =>
    ref.watch(routineRepositoryProvider).watchRoutines();

/// Live workout history, most-recent first (Move / Weekly plan).
@riverpod
Stream<List<Workout>> workoutsStream(Ref ref) =>
    ref.watch(workoutRepositoryProvider).watchWorkouts();

/// All entries, any type (Move's non-workout move entries + kcal).
@riverpod
Stream<List<Entry>> allEntriesStream(Ref ref) =>
    ref.watch(entryRepositoryProvider).watchAll();

/// Bank skips still in the list, newest first (Bank capture).
@riverpod
Stream<List<BankCapture>> bankSkipped(Ref ref) =>
    ref.watch(bankCaptureRepositoryProvider).watchSkipped(clock.now());

/// How many listed bank skips nobody has looked at (Today's card, You's row).
@riverpod
Stream<int> bankUnseenSkipped(Ref ref) =>
    ref.watch(bankCaptureRepositoryProvider).watchUnseenSkipped(clock.now());

/// When the last bank alert was captured, or null before the first.
@riverpod
Stream<DateTime?> bankLastCapture(Ref ref) =>
    ref.watch(bankCaptureRepositoryProvider).watchLastCapture();

@Riverpod(keepAlive: true)
SettingsRepository settingsRepository(Ref ref) =>
    SettingsRepository(ref.watch(sharedPreferencesProvider));

// ---------------------------------------------------------------------------
// Services (default to mocks/no-ops; real impls swap in via override later)
// ---------------------------------------------------------------------------

/// Compile-time backend config. `--dart-define=PAL_BASE_URL=...` swaps in the
/// real proxy; unset (tests, backend-less preview) keeps the mock.
const _palBaseUrl = String.fromEnvironment('PAL_BASE_URL');
const _palProvisioningKey = String.fromEnvironment('PAL_PROVISIONING_KEY');

// Single shared http client + device-token store for the real Pal proxy. Kept
// module-level (not providers) since they hold no Riverpod state and the gate
// below is the only consumer.
class _HttpClientHolder {
  static final http.Client instance = http.Client();
}

DeviceTokenStore? _deviceTokensCache;
DeviceTokenStore _deviceTokens(http.Client client) {
  return _deviceTokensCache ??= DeviceTokenStore(
    secure: const FlutterTokenSecureStore(),
    deviceId: const Uuid().v4(),
    register: (deviceId) async {
      final res = await client.post(
        Uri.parse('$_palBaseUrl/v1/register'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'provisioningKey': _palProvisioningKey, 'deviceId': deviceId}),
      );
      if (res.statusCode != 200) {
        throw PalException('register failed (${res.statusCode})');
      }
      return (jsonDecode(res.body) as Map<String, dynamic>)['token'] as String;
    },
  );
}

@Riverpod(keepAlive: true)
PalService palService(Ref ref) {
  if (_palBaseUrl.isEmpty) {
    // read per call, not watched: a currency switch must not rebuild this
    // keep-alive service, and the mock still prices its starter in it.
    return MockPalService(currency: () => ref.read(settingsRepositoryProvider).currency);
  }

  final httpClient = _HttpClientHolder.instance;
  final entries = ref.watch(entryRepositoryProvider);
  final goals = ref.watch(goalsRepositoryProvider);
  final workouts = ref.watch(workoutRepositoryProvider);
  final routines = ref.watch(routineRepositoryProvider);
  final ritualRoutines = ref.watch(ritualRepositoryProvider);
  final weeklyPlan = ref.watch(weeklyPlanRepositoryProvider);
  final settings = ref.watch(settingsRepositoryProvider);

  final tokens = TokenProvider(
    token: () => _deviceTokens(httpClient).token(),
    clear: () => _deviceTokens(httpClient).clear(),
  );

  // current move streak from a 60-day lookback (longer than any window) — the
  // streak helper needs history before the window to count back correctly.
  Future<int> moveStreak(DateTime now) async {
    final today = DateTime(now.year, now.month, now.day);
    final lookback = await entries.getEntriesInRange(
      today.subtract(const Duration(days: 60)),
      today.add(const Duration(days: 1)),
    );
    return moveStreakDays(lookback, now: now);
  }

  final context = PalContextSource(
    chat: () async {
      final now = clock.now();
      final today = await entries.getToday(now);
      final week = await entries.getEntriesInRange(
        startOfWeek(now),
        startOfDay(now).add(const Duration(days: 1)),
      );
      return buildChatContext(
        userName: settings.displayName,
        goals: await goals.get(),
        todayEntries: today,
        weekEntries: week,
        moveStreakDays: await moveStreak(now),
        routines: await ritualRoutines.getAll(),
        currency: settings.currency,
      );
    },
    review: (anchor, range) async {
      final now = clock.now();
      final (DateTime start, DateTime end, DateTime prevStart, int periodDays) =
          switch (range) {
        ReviewRange.week => (
            anchor,
            anchor.add(const Duration(days: 7)),
            anchor.subtract(const Duration(days: 7)),
            7,
          ),
        ReviewRange.month => (
            DateTime(anchor.year, anchor.month),
            DateTime(anchor.year, anchor.month + 1),
            DateTime(anchor.year, anchor.month - 1),
            DateTime(anchor.year, anchor.month + 1, 0).day,
          ),
      };
      final periodEntries = await entries.getEntriesInRange(start, end);
      final prevEntries = await entries.getEntriesInRange(prevStart, start);

      var spent = 0.0;
      var movedKcal = 0;
      String topCat = '—';
      final byCat = <String, double>{};
      for (final e in periodEntries) {
        switch (e.type) {
          case EntryType.money:
            if ((e.amount ?? 0) < 0) {
              spent += e.amount!.abs();
              final c = e.category ?? 'Other';
              byCat[c] = (byCat[c] ?? 0) + e.amount!.abs();
            }
          case EntryType.move:
            movedKcal += e.calories ?? 0;
          case EntryType.rituals:
            break; // counted as completed routines below
        }
      }
      var topVal = 0.0;
      byCat.forEach((k, v) {
        if (v > topVal) {
          topVal = v;
          topCat = k;
        }
      });
      final topPct = spent == 0 ? 0 : ((topVal / spent) * 100).round();

      // deltas vs the previous period; null when there's nothing to compare to.
      var prevSpent = 0.0;
      var prevMovedKcal = 0;
      for (final e in prevEntries) {
        if (e.type == EntryType.money && (e.amount ?? 0) < 0) {
          prevSpent += e.amount!.abs();
        } else if (e.type == EntryType.move) {
          prevMovedKcal += e.calories ?? 0;
        }
      }
      int? pctChange(num current, num prev) =>
          prev == 0 ? null : (((current - prev) / prev) * 100).round();
      final hasPrev = prevEntries.isNotEmpty;

      final routines = await ritualRoutines.getAll();
      final kept = completedRoutinesInPeriod(periodEntries, routines,
          start: start, days: periodDays);
      return buildReviewContext(
        range: range,
        spent: spent,
        spentDeltaPct: hasPrev ? pctChange(spent, prevSpent) : null,
        kcalMoved: movedKcal,
        movedDeltaPct: hasPrev ? pctChange(movedKcal, prevMovedKcal) : null,
        activeDays: periodEntries.map((e) => e.timestamp.day).toSet().length,
        ritualsKept: kept,
        ritualsTarget: effectiveDailyRitualTarget(routines) * periodDays,
        streakDays: await moveStreak(now),
        topCategory: topCat,
        topCategoryPct: topPct,
        currency: settings.currency,
      );
    },
    insights: (range) async {
      List<Correlation> surfaced;
      try {
        surfaced = await ref.read(surfacedCorrelationsProvider.future);
      } catch (_) {
        // a correlation-compute failure must not suppress the rest of insights
        surfaced = const [];
      }
      final now = clock.now();
      final today = startOfDay(now);
      final weekStart = startOfWeek(now);
      final (DateTime start, DateTime end, int periodDays) = switch (range) {
        InsightRange.day => (today, today.add(const Duration(days: 1)), 1),
        InsightRange.week => (weekStart, weekStart.add(const Duration(days: 7)), 7),
        InsightRange.month => (
            DateTime(now.year, now.month),
            DateTime(now.year, now.month + 1),
            DateTime(now.year, now.month + 1, 0).day,
          ),
      };
      final windowEntries = await entries.getEntriesInRange(start, end);
      // streak needs a longer lookback than the window itself
      final lookback = await entries.getEntriesInRange(
        today.subtract(const Duration(days: 60)),
        today.add(const Duration(days: 1)),
      );
      return buildInsightsContext(
        range: range,
        entries: windowEntries,
        goals: await goals.get(),
        periodDays: periodDays,
        streakDays: moveStreakDays(lookback, now: now),
        routines: await ritualRoutines.getAll(),
        periodStart: start,
        correlationSummary:
            surfaced.isEmpty ? null : surfaced.first.summary(settings.currency),
        currency: settings.currency,
        now: now,
      );
    },
    suggest: (another, excludeRoutineId) async {
      final recent = await workouts.getWorkouts();
      final all = await routines.getAll();
      final catalog = await routines.getAllExercises();
      // drop the rejected routine client-side (the model can only pick from this
      // list), unless that would empty it — then keep all so a single-routine
      // user still gets a pick.
      final candidates = excludeRoutineId == null
          ? all
          : all.where((r) => r.id != excludeRoutineId).toList();
      final now = clock.now();
      final planned = (await ref.read(weeklyPlanControllerProvider.future)).today;
      return buildSuggestContext(
        recentWorkouts: recent.take(5).toList(),
        dayOfWeek: kWeekdays[now.weekday - 1],
        availableRoutines: candidates.isEmpty ? all : candidates,
        exercisesById: {for (final e in catalog) e.id: e},
        now: now,
        plannedToday: planned == null ? null : (planned.routine ?? planned.type),
      );
    },
    postWorkout: (workout) async {
      final priors = (await workouts.getWorkouts())
          .where((w) => w.routineId == workout.routineId && w.id != workout.id)
          .toList();
      double? lastVol;
      int? daysAgo;
      if (priors.isNotEmpty) {
        priors.sort((a, b) => b.startedAt.compareTo(a.startedAt));
        lastVol = priors.first.totalVolumeKg;
        daysAgo = clock.now().difference(priors.first.startedAt).inDays;
      }
      return buildPostWorkoutContext(
        workout: workout,
        lastSessionVolumeKg: lastVol,
        daysAgoLastSession: daysAgo,
      );
    },
    resolveRoutineTitle: (id) async => (await routines.getById(id))?.name,
    agendaTargets: () async {
      final now = clock.now();
      final monday = startOfWeek(now);
      final schedule = await weeklyPlan.getSchedule();
      final workoutRoutines = await routines.getAll();
      // the Weekly plan's own derivation, so Pal reads the week's done and
      // missed days as the Workout tab shows them.
      final plan = buildWeeklyPlan(
        schedule: schedule,
        routines: workoutRoutines,
        exercisesById: {for (final e in await routines.getAllExercises()) e.id: e},
        workouts: await workouts.getWorkouts(),
        now: now,
      );
      final weekEntries = await entries.getEntriesInRange(
        monday,
        startOfDay(now).add(const Duration(days: 1)),
      );
      return {
        'rituals': [
          for (final r in await ritualRoutines.getAll())
            {
              'id': r.id,
              'name': r.name,
              'steps': [for (final s in r.steps) s.title],
              'daysDone': completedRoutinesInPeriod(weekEntries, [r],
                  start: monday, days: now.weekday),
            },
        ],
        'workouts': [
          for (final r in workoutRoutines) {'id': r.id, 'name': r.name},
        ],
        'week': [
          for (final (i, day) in plan.days.indexed)
            {
              'weekday': i + 1,
              'routineId':
                  schedule.where((a) => a.weekday == i + 1).firstOrNull?.routineId,
              'done': day.done,
              'trained': day.trained,
            },
        ],
      };
    },
  );

  return HttpPalService(
    baseUrl: _palBaseUrl,
    httpClient: httpClient,
    tokens: tokens,
    context: context,
    // period-stable replies (insights, review) are cached client-side, keyed by
    // their request context, so a closed week/month doesn't re-bill an LLM call.
    cache: PrefsPalCache(ref.watch(sharedPreferencesProvider)),
    timeout: const Duration(seconds: 30),
  );
}

/// [HealthKitHealthService] on iOS, reading Apple Health on the device;
/// [MockHealthService] elsewhere (tests, web, the Windows preview). Drives
/// [HealthSyncController] and [SleepSyncController].
@Riverpod(keepAlive: true)
HealthService healthService(Ref ref) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    return HealthKitHealthService();
  }
  return const MockHealthService();
}

/// Native on-device IMAP sync (migration phase 4B) when `PAL_BASE_URL` is set;
/// [MockEmailSyncService] otherwise (tests, backend-less preview).
///
/// Web gets [UnavailableEmailSyncService]: browsers cannot open the raw TCP
/// socket IMAP needs, and the app password stays on-device by design rather
/// than being proxied. The Worker only ever receives sanitized candidates, so
/// it shares the proxy's http client + device-token store with [palService].
@Riverpod(keepAlive: true)
EmailSyncService emailSyncService(Ref ref) {
  if (!isEmailSyncAvailable) {
    final service = UnavailableEmailSyncService();
    ref.onDispose(service.dispose);
    return service;
  }

  if (_palBaseUrl.isEmpty) {
    final service = MockEmailSyncService();
    ref.onDispose(service.dispose);
    return service;
  }

  final httpClient = _HttpClientHolder.instance;
  final tokens = TokenProvider(
    token: () => _deviceTokens(httpClient).token(),
    clear: () => _deviceTokens(httpClient).clear(),
  );
  final service = NativeEmailSyncService(
    baseUrl: _palBaseUrl,
    httpClient: httpClient,
    mailbox: createMailboxClient(),
    tokens: tokens,
    secure: const FlutterTokenSecureStore(),
    prefs: ref.watch(sharedPreferencesProvider),
  );
  ref.onDispose(service.dispose);
  return service;
}

/// Real `flutter_local_notifications` on iOS (U27); no-op elsewhere. Requires
/// the timezone DB to be initialized in `main()` before any [schedule] call.
@Riverpod(keepAlive: true)
NotificationService notificationService(Ref ref) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    return LocalNotificationService();
  }
  return const NoopNotificationService();
}

@Riverpod(keepAlive: true)
HapticsService hapticsService(Ref ref) => const PlatformHapticsService();

/// Dictation into the Pal composer: the system recognizer on iOS; elsewhere
/// the mic is hidden. Needs the mic and speech recognition usage strings in
/// Info.plist.
@Riverpod(keepAlive: true)
SpeechService speechService(Ref ref) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    return PluginSpeechService();
  }
  return const NoopSpeechService();
}

/// Live Activity / Dynamic Island for the active workout (U25). The real impl
/// talks to the native `opal/live_activity` MethodChannel; until the OpalWidgets
/// extension + AppDelegate bridge are added in Xcode (see
/// `docs/ios-native-setup.md`) the channel is absent and every call no-ops
/// gracefully. No-op on web/tests/desktop.
@Riverpod(keepAlive: true)
LiveActivityService liveActivityService(Ref ref) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    return const MethodChannelLiveActivityService();
  }
  return const NoopLiveActivityService();
}

/// The iOS Reduce Transparency setting over `opal/accessibility`; always off
/// on web, tests and desktop.
@Riverpod(keepAlive: true)
ReduceTransparencyService reduceTransparencyService(Ref ref) {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    return const MethodChannelReduceTransparencyService();
  }
  return const NoopReduceTransparencyService();
}

/// Live Reduce Transparency, watched by [GlassSurface]. Tests override it
/// with a stream to flip the setting at runtime.
@riverpod
Stream<bool> reduceTransparency(Ref ref) =>
    ref.watch(reduceTransparencyServiceProvider).watch();

/// Pushes today's progress to the iOS home-screen rings widget. The app POSTs
/// the snapshot to the proxy (`/v1/widget/snapshot`) and the widget fetches it
/// over HTTP — App-Group sharing isn't available on a free Apple team. No-op off
/// iOS or when `PAL_BASE_URL` is unset. Driven by [WidgetSyncController].
@Riverpod(keepAlive: true)
WidgetSyncService widgetSyncService(Ref ref) {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS || _palBaseUrl.isEmpty) {
    return const NoopWidgetSyncService();
  }
  final httpClient = _HttpClientHolder.instance;
  final tokens = TokenProvider(
    token: () => _deviceTokens(httpClient).token(),
    clear: () => _deviceTokens(httpClient).clear(),
  );
  return HttpWidgetSyncService(
    baseUrl: _palBaseUrl,
    httpClient: httpClient,
    tokens: tokens,
  );
}

/// Siri Shortcuts / AppIntents donation + deep-link stream (U26). The real impl
/// talks to the native `opal/intents` MethodChannel, registered once the Intents
/// Swift files are added to the Runner target in Xcode; no-op elsewhere.
@Riverpod(keepAlive: true)
SiriShortcutsService siriShortcutsService(Ref ref) {
  final service = createSiriShortcutsService();
  ref.onDispose(service.dispose);
  return service;
}

// ---------------------------------------------------------------------------
// Theme settings (brightness), persisted via SettingsRepository.
// Replaces the setState-driven state that lived in _LoopAppState.
// ---------------------------------------------------------------------------

/// Immutable view of the user's theme preferences.
@immutable
class AppSettings {
  const AppSettings({
    required this.brightness,
    required this.currency,
  });

  final Brightness brightness;
  final Currency currency;

  AppSettings copyWith({
    Brightness? brightness,
    Currency? currency,
  }) =>
      AppSettings(
        brightness: brightness ?? this.brightness,
        currency: currency ?? this.currency,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppSettings &&
          other.brightness == brightness &&
          other.currency == currency;

  @override
  int get hashCode => Object.hash(brightness, currency);
}

/// Holds and persists the theme brightness and currency. Reads initial values
/// from [SettingsRepository]; every setter writes back so the selection
/// survives a restart.
@Riverpod(keepAlive: true)
class AppSettingsController extends _$AppSettingsController {
  @override
  AppSettings build() {
    final repo = ref.watch(settingsRepositoryProvider);
    return AppSettings(
      brightness: repo.brightness,
      currency: repo.currency,
    );
  }

  Future<void> setBrightness(Brightness brightness) async {
    await ref.read(settingsRepositoryProvider).setBrightness(brightness);
    state = state.copyWith(brightness: brightness);
  }

  Future<void> setCurrency(Currency currency) async {
    await ref.read(settingsRepositoryProvider).setCurrency(currency);
    state = state.copyWith(currency: currency);
  }
}
