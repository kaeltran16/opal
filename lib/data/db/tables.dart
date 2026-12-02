import 'package:drift/drift.dart';

/// Drift table definitions mirroring the U01 domain models.
///
/// Conventions (per U02 handoff notes):
/// - Caller-supplied `String` ids are stored as `TEXT PRIMARY KEY`.
/// - Nullable model fields map to `.nullable()` columns.
/// - Enums persist as their stable `.wire` string (NOT index/name).
/// - Owned child collections (`Workout.sets`, `Routine.exercises`) become
///   separate tables with foreign keys.
/// - `RoutineExercise.order` and `Ritual.order` are explicit int columns
///   (`order` is a SQL keyword, so the column is named `position`).
/// - `ExercisePR` is flattened to two nullable columns on `Exercises`.
/// - `Goals` is a single-row table keyed by a fixed id.

/// Unified timeline entries (money / move / rituals).
@DataClassName('EntryRow')
class Entries extends Table {
  TextColumn get id => text()();
  DateTimeColumn get timestamp => dateTime()();

  /// [EntryType.wire].
  TextColumn get type => text()();
  TextColumn get title => text()();
  TextColumn get detail => text().nullable()();
  RealColumn get amount => real().nullable()();
  IntColumn get duration => integer().nullable()();
  IntColumn get calories => integer().nullable()();
  RealColumn get distance => real().nullable()();
  TextColumn get category => text().nullable()();
  TextColumn get ritualId => text().nullable()();
  TextColumn get note => text().nullable()();

  /// [EntrySource.wire].
  TextColumn get source => text()();
  TextColumn get sourceRef => text().nullable()();
  TextColumn get workoutId => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Catalog exercises (Exercise Library). `ExercisePR` flattened to two columns.
@DataClassName('ExerciseRow')
class Exercises extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get group => text()();
  TextColumn get muscle => text()();
  TextColumn get icon => text()();
  TextColumn get equipment => text().nullable()();

  /// `ExercisePR.weightKg` — null when the exercise has no PR.
  RealColumn get prWeightKg => real().nullable()();

  /// `ExercisePR.reps` — null when the exercise has no PR.
  IntColumn get prReps => integer().nullable()();

  /// `Exercise.timed` — logged in minutes, not weight × reps (v12).
  BoolColumn get timed => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Reusable workout templates.
@DataClassName('RoutineRow')
class Routines extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();

  /// [RoutineTag.wire].
  TextColumn get tag => text()();
  IntColumn get restSeconds => integer().withDefault(const Constant(120))();
  BoolColumn get warmupReminder =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get autoProgress =>
      boolean().withDefault(const Constant(false))();

  /// Authored session-length estimate in minutes (null → derived heuristic).
  IntColumn get estMin => integer().nullable()();

  /// Planned cardio distance in km (null for strength).
  RealColumn get distanceKm => real().nullable()();

  /// Display cardio pace string, e.g. "5:00 /km" (null for strength).
  TextColumn get pace => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Ordered exercise slots inside a [Routines] row (owned child).
@DataClassName('RoutineExerciseRow')
class RoutineExercises extends Table {
  TextColumn get id => text()();
  TextColumn get routineId => text()();
  TextColumn get exerciseId => text()();

  /// `RoutineExercise.order` (renamed; `order` is a SQL keyword).
  IntColumn get position => integer()();
  IntColumn get targetSets => integer().withDefault(const Constant(3))();
  IntColumn get targetReps => integer().nullable()();
  RealColumn get targetWeightKg => real().nullable()();

  /// Planned minutes per set for a timed set (v11), and its distance (v12);
  /// null on a weighted slot.
  IntColumn get targetDurationMin => integer().nullable()();
  RealColumn get targetKm => real().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => [
        'FOREIGN KEY (routine_id) REFERENCES routines (id) ON DELETE CASCADE',
        'FOREIGN KEY (exercise_id) REFERENCES exercises (id)',
      ];
}

/// Strength/cardio sessions.
@DataClassName('WorkoutRow')
class Workouts extends Table {
  TextColumn get id => text()();
  TextColumn get routineId => text().nullable()();
  TextColumn get name => text()();
  DateTimeColumn get startedAt => dateTime()();
  DateTimeColumn get endedAt => dateTime().nullable()();

  /// Average heart rate (bpm) and active energy (kcal) the Watch measured
  /// during the session (v13); null when no Watch workout ran.
  IntColumn get avgHeartRate => integer().nullable()();
  IntColumn get activeKcal => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Logged sets within a [Workouts] row (owned child).
@DataClassName('SetLogRow')
class SetLogs extends Table {
  TextColumn get id => text()();
  TextColumn get workoutId => text()();
  TextColumn get exerciseId => text()();
  RealColumn get weightKg => real()();
  IntColumn get reps => integer()();
  BoolColumn get done => boolean().withDefault(const Constant(false))();
  BoolColumn get isPR => boolean().withDefault(const Constant(false))();

  /// Preserves insertion order within a workout.
  IntColumn get position => integer().withDefault(const Constant(0))();

  /// `SetLog.minutes` / `SetLog.distanceKm` (v12); null on a weighted set.
  IntColumn get minutes => integer().nullable()();
  RealColumn get distanceKm => real().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => [
        'FOREIGN KEY (workout_id) REFERENCES workouts (id) ON DELETE CASCADE',
        'FOREIGN KEY (exercise_id) REFERENCES exercises (id)',
      ];
}

/// Time-of-day ritual routines (Morning / Midday / Evening).
@DataClassName('RitualRoutineRow')
class RitualRoutines extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();

  /// Human display time, e.g. "7:00 AM".
  TextColumn get time => text().withDefault(const Constant(''))();

  /// [RitualTone.wire].
  TextColumn get tone => text()();
  TextColumn get icon => text()();
  TextColumn get blurb => text().withDefault(const Constant(''))();
  IntColumn get streak => integer().withDefault(const Constant(0))();

  /// `RitualRoutine.order` (renamed; `order` is a SQL keyword).
  IntColumn get position => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Ordered steps inside a [RitualRoutines] row (owned child).
@DataClassName('RitualStepRow')
class RitualSteps extends Table {
  TextColumn get id => text()();
  TextColumn get routineId => text()();
  TextColumn get title => text()();
  TextColumn get note => text().withDefault(const Constant(''))();
  TextColumn get icon => text()();

  /// `RitualStep` ordering (renamed; `order` is a SQL keyword).
  IntColumn get position => integer()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => [
        'FOREIGN KEY (routine_id) REFERENCES ritual_routines (id) ON DELETE CASCADE',
      ];
}

/// Passive Pal observations (Pal inbox).
@DataClassName('PalNoteRow')
class PalNotes extends Table {
  TextColumn get id => text()();
  DateTimeColumn get createdAt => dateTime()();

  /// [NoteKind.wire].
  TextColumn get kind => text()();

  /// [EntryType.wire] of the category dot.
  TextColumn get category => text()();
  TextColumn get icon => text()();
  TextColumn get title => text()();
  TextColumn get body => text()();
  TextColumn get actionLabel => text().nullable()();
  BoolColumn get unread => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Single-row daily targets table. Always keyed by [singletonId].
@DataClassName('GoalsRow')
class GoalsTable extends Table {
  @override
  String get tableName => 'goals';

  /// Fixed single-row key (literal must match [singletonId]).
  TextColumn get id => text().withDefault(const Constant('goals'))();
  RealColumn get dailyBudget => real().withDefault(const Constant(85.0))();
  IntColumn get dailyMoveKcal =>
      integer().withDefault(const Constant(500))();
  IntColumn get dailyRitualTarget =>
      integer().withDefault(const Constant(5))();

  @override
  Set<Column> get primaryKey => {id};

  /// The fixed id of the lone Goals row.
  static const String singletonId = 'goals';
}

/// Tracks one-shot seeding so the DB is only populated once.
class SeedMarkers extends Table {
  TextColumn get key => text()();

  @override
  Set<Column> get primaryKey => {key};
}

/// Weekly workout schedule, keyed by ISO weekday (1=Mon..7=Sun).
///
/// Each row assigns an optional [Routines] row to a weekday; a NULL `routineId`
/// (or an absent row) is a Rest day. Only the assignment is persisted — type,
/// est-minutes, and target muscles are derived from the referenced [Routines]
/// row at read time (no duplicated routine fields here).
@DataClassName('WeeklyPlanDayRow')
class WeeklyPlanDays extends Table {
  /// ISO weekday: 1=Mon .. 7=Sun (also the primary key).
  IntColumn get weekday => integer()();

  /// FK to [Routines.id]; null = Rest day.
  TextColumn get routineId => text().nullable()();

  @override
  Set<Column> get primaryKey => {weekday};

  @override
  List<String> get customConstraints => [
        'FOREIGN KEY (routine_id) REFERENCES routines (id) ON DELETE SET NULL',
      ];
}

/// AI-estimated meals/drinks for the Nutrition tracker. All amounts are ranges.
@DataClassName('NutritionMealRow')
class NutritionMeals extends Table {
  TextColumn get id => text()();
  DateTimeColumn get timestamp => dateTime()();
  TextColumn get slot => text()();
  TextColumn get name => text()();

  /// [NutritionSource.wire].
  TextColumn get source => text()();
  TextColumn get icon => text()();

  /// [NutritionConfidence.wire].
  TextColumn get confidence => text()();

  IntColumn get calLo => integer()();
  IntColumn get calHi => integer()();
  IntColumn get proteinLo => integer()();
  IntColumn get proteinHi => integer()();
  IntColumn get carbsLo => integer()();
  IntColumn get carbsHi => integer()();
  IntColumn get fatLo => integer()();
  IntColumn get fatHi => integer()();

  TextColumn get note => text().nullable()();

  /// Newline-joined tag list ('' when none).
  TextColumn get tags => text().withDefault(const Constant(''))();

  /// FK to [Entries.id] for takeout meals (null otherwise).
  TextColumn get linkedEntryId => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// One night of sleep, synced read-only from Apple Health. `night` is the
/// calendar date the user woke on (the morning's date).
@DataClassName('SleepNightRow')
class SleepNights extends Table {
  TextColumn get id => text()();
  DateTimeColumn get night => dateTime()();
  IntColumn get asleepMinutes => integer()();
  IntColumn get inBedMinutes => integer()();
  TextColumn get bedtime => text()();
  TextColumn get wake => text()();
  IntColumn get deepMinutes => integer()();
  IntColumn get remMinutes => integer()();
  IntColumn get coreMinutes => integer()();
  IntColumn get awakeMinutes => integer()();
  IntColumn get wakes => integer().withDefault(const Constant(0))();

  /// [EntrySource.wire] — 'health'.
  TextColumn get source => text()();

  /// Health sample UUID (dedup); null for seed.
  TextColumn get sourceRef => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// One user-logged mood check-in. `pleasantness` is the 0..1 scale position.
@DataClassName('MoodCheckinRow')
class MoodCheckins extends Table {
  TextColumn get id => text()();
  DateTimeColumn get timestamp => dateTime()();
  RealColumn get pleasantness => real()();
  TextColumn get tag => text().nullable()();

  /// [EntrySource.wire] — 'manual'.
  TextColumn get source => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Per-category monthly budget envelopes, ordered by [position].
///
/// Each row caps one spending category; expense entries are matched to an
/// envelope case-insensitively by category name at read time (no FK to a
/// category table — categories are free-form strings on entries).
@DataClassName('BudgetEnvelopeRow')
class BudgetEnvelopes extends Table {
  TextColumn get id => text()();
  TextColumn get category => text()();
  RealColumn get cap => real()();
  TextColumn get icon => text()();
  TextColumn get colorToken => text()();
  IntColumn get position => integer().withDefault(const Constant(0))();
  @override
  Set<Column> get primaryKey => {id};
}

/// Cache of Pal's calorie estimates, keyed by the normalized meal description.
///
/// Lets a repeat meal reuse the estimate it got the first time instead of
/// re-asking the model. The point is consistency: the same bowl of pho reading
/// the same numbers every time matters more to a user than either estimate
/// being closer to the truth.
///
/// [nameKey] is the primary key, so a description can only be cached once and an
/// upsert needs no lookup. Macros are not stored — [macrosFromCal] derives them
/// from the calorie range, so persisting them would be a second source of truth.
@DataClassName('SavedFoodRow')
class SavedFoods extends Table {
  /// Normalized lookup key (see `normalizeFoodKey`).
  TextColumn get nameKey => text()();

  /// The description as Pal named it, shown when the cached estimate is used.
  TextColumn get name => text()();

  IntColumn get calLo => integer()();
  IntColumn get calHi => integer()();

  /// [NutritionConfidence.wire] as originally estimated. Never upgraded on a
  /// cache hit — a remembered guess is no more accurate than the guess was.
  TextColumn get confidence => text()();

  @override
  Set<Column> get primaryKey => {nameKey};
}

/// One row per Pal verdict on a captured bank notification (v14).
///
/// Backs retry idempotency (by [captureId]), the skipped list, the last
/// capture time and the per-recipient history. [entryId] is deliberately not
/// a foreign key: deleting the entry is a correction Pal reads as "gone".
@DataClassName('BankCaptureRow')
class BankCaptures extends Table {
  TextColumn get id => text()();

  /// Shared by every verdict of one capture (made by the Shortcuts action).
  TextColumn get captureId => text()();
  DateTimeColumn get capturedAt => dateTime()();

  /// The redacted text Pal saw.
  TextColumn get body => text()();
  BoolColumn get isAdd => boolean()();
  TextColumn get reason => text().nullable()();
  TextColumn get title => text()();

  /// Signed: negative = expense, positive = income. Null when unreadable.
  RealColumn get amount => real().nullable()();
  TextColumn get category => text().nullable()();
  DateTimeColumn get occurredAt => dateTime()();
  TextColumn get counterparty => text().nullable()();
  TextColumn get entryId => text().nullable()();
  BoolColumn get seen => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}
