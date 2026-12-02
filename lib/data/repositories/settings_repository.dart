import 'dart:convert';

import 'package:flutter/material.dart' show Brightness, TimeOfDay;
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/notifications/notification_service.dart'
    show kDefaultReminderTime;
import '../../util/format.dart' show Currency;

/// User preferences persisted across launches via `shared_preferences`.
///
/// Holds the brightness toggle plus the onboarding gate flag. This is the
/// SwiftData-free settings store; theme state
/// that previously lived in `_LoopAppState` now reads/writes here (via the
/// Riverpod `appSettings` controller).
///
/// Keys are stable strings so a future schema change can migrate cleanly.
class SettingsRepository {
  SettingsRepository(this._prefs);

  final SharedPreferences _prefs;

  static const _kBrightness = 'settings.brightness';
  static const _kCurrency = 'settings.currency';
  static const _kOnboardingComplete = 'settings.onboardingComplete';
  static const _kRitualReminders = 'settings.ritualReminders';
  static const _kReminderTime = 'settings.reminderTimeMinutes';
  static const _kBudgetAlerts = 'settings.budgetAlerts';
  static const _kBudgetAlertDate = 'settings.budgetAlertDate';
  static const _kVelocityAlertWeek = 'settings.velocityAlertWeek';
  static const _kSpikeAlertMonth = 'settings.spikeAlertMonth';
  static const _kDisplayName = 'settings.displayName';
  static const _kBankAccountName = 'settings.bankAccountName';
  static const _kDismissedFindings = 'settings.pal.dismissedFindings';
  static const _kDeclinedProposals = 'settings.pal.declinedProposals';
  static const _kPlanSettled = 'settings.today.planSettled';

  // --- Brightness ---------------------------------------------------------

  /// Persisted brightness, defaulting to [Brightness.dark] when unset.
  Brightness get brightness {
    final v = _prefs.getString(_kBrightness);
    return v == 'light' ? Brightness.light : Brightness.dark;
  }

  Future<void> setBrightness(Brightness brightness) => _prefs.setString(
        _kBrightness,
        brightness == Brightness.dark ? 'dark' : 'light',
      );

  // --- Currency -----------------------------------------------------------

  /// Persisted display currency, defaulting to [Currency.usd] when unset.
  Currency get currency => Currency.fromCode(_prefs.getString(_kCurrency));

  Future<void> setCurrency(Currency currency) =>
      _prefs.setString(_kCurrency, currency.code);

  // --- Onboarding gate ----------------------------------------------------

  /// Whether the first-run onboarding flow has been completed (U17 gate).
  bool get onboardingComplete => _prefs.getBool(_kOnboardingComplete) ?? false;

  Future<void> setOnboardingComplete(bool complete) =>
      _prefs.setBool(_kOnboardingComplete, complete);

  // --- Profile ------------------------------------------------------------

  /// The user's display name, captured during onboarding. Empty when unset.
  String get displayName => _prefs.getString(_kDisplayName) ?? '';

  /// The display name, or the app default ('You') when unset.
  String get displayNameOrDefault {
    final n = displayName.trim();
    return n.isEmpty ? 'You' : n;
  }

  Future<void> setDisplayName(String name) =>
      _prefs.setString(_kDisplayName, name.trim());

  /// The user's legal name as their bank writes it into transfer notes, masked
  /// out of bank alerts. Empty when unset.
  String get bankAccountName => _prefs.getString(_kBankAccountName) ?? '';

  Future<void> setBankAccountName(String name) =>
      _prefs.setString(_kBankAccountName, name.trim());

  // --- Notification preferences -------------------------------------------

  /// Daily ritual reminder nudges. Defaults on.
  bool get ritualReminders => _prefs.getBool(_kRitualReminders) ?? true;

  Future<void> setRitualReminders(bool enabled) =>
      _prefs.setBool(_kRitualReminders, enabled);

  /// Time of day for the daily ritual reminder. Stored as minutes-since-
  /// midnight; defaults to [kDefaultReminderTime] (09:00) when unset.
  TimeOfDay get reminderTime {
    final minutes = _prefs.getInt(_kReminderTime);
    if (minutes == null) return kDefaultReminderTime;
    return TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60);
  }

  Future<void> setReminderTime(TimeOfDay time) =>
      _prefs.setInt(_kReminderTime, time.hour * 60 + time.minute);

  /// Over-budget alerts. Defaults on.
  bool get budgetAlerts => _prefs.getBool(_kBudgetAlerts) ?? true;

  Future<void> setBudgetAlerts(bool enabled) =>
      _prefs.setBool(_kBudgetAlerts, enabled);

  /// Last calendar day ('YYYY-MM-DD') an over-budget alert fired, or null if
  /// never. Used to dedup the alert to at most once per day. Stored here (not
  /// derived from entries) so the dedup survives without scanning notifications.
  String? get budgetAlertDate => _prefs.getString(_kBudgetAlertDate);

  Future<void> setBudgetAlertDate(String date) =>
      _prefs.setString(_kBudgetAlertDate, date);

  /// Week-start date ('YYYY-MM-DD') of the last spending-pace alert, or null if
  /// never. The pace compares two 7-day windows, so re-firing inside the same
  /// week would just restate the same comparison.
  String? get velocityAlertWeek => _prefs.getString(_kVelocityAlertWeek);

  Future<void> setVelocityAlertWeek(String weekStart) =>
      _prefs.setString(_kVelocityAlertWeek, weekStart);

  /// Month ('YYYY-MM') of the last category-spike alert, or null if never. The
  /// spike is a month-over-month comparison, so once a month is the natural
  /// cadence.
  String? get spikeAlertMonth => _prefs.getString(_kSpikeAlertMonth);

  Future<void> setSpikeAlertMonth(String month) =>
      _prefs.setString(_kSpikeAlertMonth, month);

  // --- Pal findings -------------------------------------------------------

  /// Ids of the Pal findings the user dismissed. An id encodes the claim, so a
  /// changed finding is a new id and shows again.
  Set<String> get dismissedFindings =>
      (_prefs.getStringList(_kDismissedFindings) ?? const []).toSet();

  /// Adds [ids] to the dismissed set, keeping the ones already there.
  Future<void> addDismissedFindings(Iterable<String> ids) =>
      _prefs.setStringList(
          _kDismissedFindings, {...dismissedFindings, ...ids}.toList());

  /// The day each Pal proposal was last put off, by plan item id. A value
  /// that does not parse reads empty.
  Map<String, DateTime> get declinedProposals {
    final raw = _prefs.getString(_kDeclinedProposals);
    if (raw == null) return const {};
    try {
      final stored = jsonDecode(raw) as Map<String, dynamic>;
      return {for (final e in stored.entries) e.key: DateTime.parse(e.value as String)};
    } on Object {
      // a corrupt value only brings put-off proposals back early.
      return const {};
    }
  }

  Future<void> setDeclinedProposals(Map<String, DateTime> declined) =>
      _prefs.setString(_kDeclinedProposals,
          jsonEncode({for (final e in declined.entries) e.key: _dayKey(e.value)}));

  // --- Today's plan -------------------------------------------------------

  /// What was done or put off on Today's plan on [day], by item id: true is
  /// done, false is put off. Another day's map, or one that does not parse,
  /// reads empty, so each day starts fresh.
  Map<String, bool> planSettled(DateTime day) {
    final raw = _prefs.getString(_kPlanSettled);
    if (raw == null) return const {};
    try {
      final stored = jsonDecode(raw) as Map<String, dynamic>;
      if (stored['day'] != _dayKey(day)) return const {};
      final settled = stored['settled'] as Map<String, dynamic>;
      return {for (final e in settled.entries) e.key: e.value as bool};
    } on Object {
      // a corrupt value only loses the day's put-offs; the plan still builds.
      return const {};
    }
  }

  Future<void> setPlanSettled(DateTime day, Map<String, bool> settled) =>
      _prefs.setString(
          _kPlanSettled, jsonEncode({'day': _dayKey(day), 'settled': settled}));

  static String _dayKey(DateTime d) {
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year}-$m-$day';
  }
}
