import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import 'tables.dart';

part 'database.g.dart';

/// The application's drift database.
///
/// On native it uses `drift_flutter`'s `driftDatabase` (path_provider-backed
/// sqlite3). On web it boots from the vendored `sqlite3.wasm` +
/// `drift_worker.dart.js` in `web/` (OPFS-backed, degrades gracefully).
@DriftDatabase(
  tables: [
    Entries,
    Exercises,
    Routines,
    RoutineExercises,
    Workouts,
    SetLogs,
    RitualRoutines,
    RitualSteps,
    PalNotes,
    GoalsTable,
    SeedMarkers,
    WeeklyPlanDays,
    BudgetEnvelopes,
    NutritionMeals,
    SleepNights,
    MoodCheckins,
    SavedFoods,
    BankCaptures,
  ],
)
class LoopDatabase extends _$LoopDatabase {
  LoopDatabase() : super(_open());

  /// Test/override constructor: inject any [QueryExecutor]
  /// (e.g. `NativeDatabase.memory()`).
  LoopDatabase.forTesting(super.executor);

  @override
  int get schemaVersion => 14;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
        },
        // v1 -> v2 (Handoff #2): the flat `rituals` table is replaced by
        // `ritual_routines` + `ritual_steps`, and PalNotes arrive. Ritual
        // definitions were seed-only (no user-authored rows yet), so dropping
        // the old table is non-destructive to real data; the seeder (marker
        // bump) repopulates the new routines on next launch.
        //
        // v2 -> v3: the Bills and Subscriptions features were removed, so their
        // backing tables are dropped. They held seed-only data, so this is
        // non-destructive to real user data.
        //
        // v3 -> v4: routines gain authored per-routine fields (estMin, plus
        // cardio distanceKm/pace) for richer Start-workout cards. All nullable,
        // so existing rows survive; the seeder (marker bump) backfills seed
        // routines on next launch.
        //
        // v4 -> v5: a new weekly_plan_days table (weekday -> routineId) backs
        // the Weekly Plan screen. It's a brand-new table, so creating it leaves
        // every existing table and row untouched; the seeder (marker bump)
        // populates a default schedule on next launch.
        //
        // v5 -> v6: the daily move goal is re-based from minutes to active-energy
        // kcal. The column is renamed by adding daily_move_kcal (default 500) and
        // backfilling it; the old daily_move_minutes column is left in place
        // (sqlite drop-column is awkward and the row is seed-rebuilt anyway).
        //
        // v6 -> v7: new budget_envelopes table backs per-category monthly
        // budgets. Brand-new table, so creating it leaves existing tables and
        // rows untouched; the seeder (marker bump) populates default envelopes
        // on next launch.
        //
        // v7 -> v8: new nutrition_meals table backs the Nutrition tracker. Brand-new table;
        // creating it leaves existing data untouched; the seeder (marker bump) populates demo meals.
        //
        // v8 -> v9: new sleep_nights + mood_checkins tables back the Sleep &
        // Mood dimensions. Brand-new tables; creating them leaves existing data
        // untouched; the seeder (marker bump) populates demo nights/check-ins.
        //
        // v10 -> v11: routine_exercises gains a nullable target_duration_min so
        // a timed set (a plank) keeps its minutes. Existing rows read null.
        //
        // v11 -> v12: timed sets. Nullable minutes/km columns on set_logs, a
        // target_km beside target_duration_min, and an exercises.timed flag
        // backfilled for cardio and plank. Logged history keeps its weight ×
        // reps. A timed exercise keeps no PR, so its stored one is cleared
        // rather than read as "0 kg × 90".
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await customStatement('DROP TABLE IF EXISTS rituals');
            await m.createTable(ritualRoutines);
            await m.createTable(ritualSteps);
            await m.createTable(palNotes);
          }
          if (from < 3) {
            await customStatement('DROP TABLE IF EXISTS bills');
            await customStatement('DROP TABLE IF EXISTS subscriptions');
          }
          if (from < 4) {
            await m.addColumn(routines, routines.estMin);
            await m.addColumn(routines, routines.distanceKm);
            await m.addColumn(routines, routines.pace);
          }
          if (from < 5) {
            await m.createTable(weeklyPlanDays);
          }
          if (from < 6) {
            await customStatement(
                'ALTER TABLE goals ADD COLUMN daily_move_kcal INTEGER NOT NULL DEFAULT 500');
            await customStatement('UPDATE goals SET daily_move_kcal = 500');
          }
          if (from < 7) {
            await m.createTable(budgetEnvelopes);
          }
          if (from < 8) {
            await m.createTable(nutritionMeals);
          }
          if (from < 9) {
            await m.createTable(sleepNights);
            await m.createTable(moodCheckins);
          }
          if (from < 10) {
            await m.createTable(savedFoods);
          }
          if (from < 11) {
            await m.addColumn(routineExercises, routineExercises.targetDurationMin);
          }
          if (from < 12) {
            await m.addColumn(setLogs, setLogs.minutes);
            await m.addColumn(setLogs, setLogs.distanceKm);
            await m.addColumn(routineExercises, routineExercises.targetKm);
            await m.addColumn(exercises, exercises.timed);
            await customStatement(
                'UPDATE exercises SET timed = 1 '
                "WHERE \"group\" = 'Cardio' OR id = 'plank'");
            await customStatement(
                'UPDATE exercises SET pr_weight_kg = NULL, pr_reps = NULL '
                'WHERE timed = 1');
          }
          if (from < 13) {
            await m.addColumn(workouts, workouts.avgHeartRate);
            await m.addColumn(workouts, workouts.activeKcal);
          }
          // v13 -> v14: new bank_captures table (one row per Pal verdict).
          if (from < 14) {
            await m.createTable(bankCaptures);
          }
        },
        beforeOpen: (details) async {
          // Enforce FK constraints (off by default in sqlite).
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );

  static const _busyTimeoutMs = 5000;

  static QueryExecutor _open() {
    return driftDatabase(
      name: 'loop_db',
      // a Watch log can run in a second engine with its own connection; a
      // writer that meets the other's lock waits instead of failing busy
      native: DriftNativeOptions(
        setup: (db) => db.execute('PRAGMA busy_timeout = $_busyTimeoutMs'),
      ),
      web: DriftWebOptions(
        sqlite3Wasm: Uri.parse('sqlite3.wasm'),
        driftWorker: Uri.parse('drift_worker.dart.js'),
      ),
    );
  }
}
