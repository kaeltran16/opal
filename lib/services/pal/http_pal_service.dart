import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;

import '../../models/models.dart';
import 'mock_pal_service.dart';
import 'pal_service.dart';

/// Raised when the proxy is unreachable or returns a non-2xx (after one retry).
class PalException implements Exception {
  const PalException(this.message, {this.statusCode});
  final String message;

  /// The proxy's HTTP status when it answered with an error; null when the
  /// request never got an answer (network failure or timeout).
  final int? statusCode;
  @override
  String toString() => 'PalException: $message';
}

/// Token seam: yields the current device token and can clear it (after a 401).
class TokenProvider {
  const TokenProvider({required this.token, required this.clear});
  final Future<String> Function() token;
  final Future<void> Function() clear;
}

/// Context seam: yields the wire-context maps and resolves a routine title.
/// The real impl reads repositories; tests pass fixed maps.
class PalContextSource {
  const PalContextSource({
    required this.chat,
    required this.review,
    required this.insights,
    required this.suggest,
    required this.postWorkout,
    required this.resolveRoutineTitle,
    this.agendaTargets = _noAgendaTargets,
  });
  final Future<Map<String, Object?>> Function() chat;
  final Future<Map<String, Object?>> Function(DateTime anchor, ReviewRange range) review;
  final Future<Map<String, Object?>> Function(InsightRange range) insights;
  final Future<Map<String, Object?>> Function(bool another, String? excludeRoutineId) suggest;
  final Future<Map<String, Object?>> Function(Workout workout) postWorkout;
  final Future<String?> Function(String routineId) resolveRoutineTitle;

  /// What an agenda proposal may point at: ritual routines with their steps,
  /// workout routines, and the weekly plan's slots.
  final Future<Map<String, Object?>> Function() agendaTargets;
}

Future<Map<String, Object?>> _noAgendaTargets() async =>
    {'rituals': <Object?>[], 'workouts': <Object?>[], 'week': <Object?>[]};

/// Cache seam for the period-stable Pal responses (insights, review). Keyed by
/// the request context, so a still-changing period misses and regenerates while
/// a closed one serves the stored reply. The base is a no-op (always misses);
/// the prefs-backed impl persists across launches.
class PalResponseCache {
  const PalResponseCache();
  Future<String?> get(String key) async => null;
  Future<void> put(String key, String value) async {}
}

/// Real [PalService]: posts structured context to the droplet proxy and maps
/// responses into the existing DTOs. Interface-compatible with [MockPalService].
class HttpPalService implements PalService {
  HttpPalService({
    required String baseUrl,
    required http.Client httpClient,
    required this.tokens,
    required this.context,
    this.cache = const PalResponseCache(),
    this.timeout = const Duration(seconds: 30),
  })  : _base = Uri.parse(baseUrl),
        _http = httpClient;

  final Uri _base;
  final http.Client _http;
  final TokenProvider tokens;
  final PalContextSource context;
  final PalResponseCache cache;
  final Duration timeout;

  /// Keys with a background refresh in flight, so repeat opens don't stack them.
  final Set<String> _refreshing = {};

  /// POSTs [path] with [ctx], serving from / storing into [cache] keyed by the
  /// context. A changed (open) period produces a new key and refetches; a stable
  /// (closed) one hits. [kind] namespaces keys across endpoints.
  ///
  /// [cacheKey] overrides the context-derived key for endpoints whose context
  /// is not period-stable — see [_suggestionsCacheKey]. The request still
  /// carries the full [ctx]; only what counts as "the same request" changes.
  ///
  /// [serveStale] answers a miss with the last reply for [kind], if any, and
  /// refreshes behind it, so the next request gets the fresh one.
  Future<Map<String, dynamic>> _cachedPost(
    String kind,
    String path,
    Map<String, Object?> ctx, {
    Map<String, Object?> extra = const {},
    String? cacheKey,
    bool serveStale = false,
  }) async {
    final key = '$kind:${cacheKey ?? jsonEncode(ctx)}';
    final latestKey = serveStale ? '$kind:latest' : null;
    Future<Map<String, dynamic>> fetch() async {
      final json = await _post(path, {'context': ctx, ...extra});
      final encoded = jsonEncode(json);
      await cache.put(key, encoded);
      if (latestKey != null) await cache.put(latestKey, encoded);
      return json;
    }

    final hit = await _cached(key);
    if (hit != null) return hit;
    final stale = latestKey == null ? null : await _cached(latestKey);
    if (stale == null) return fetch();
    if (_refreshing.add(key)) {
      unawaited(fetch()
          .then((_) {}, onError: (Object e) => debugPrint('pal $kind refresh failed: $e'))
          .whenComplete(() => _refreshing.remove(key)));
    }
    return stale;
  }

  /// The cached reply under [key], or null on a miss or a corrupt entry.
  Future<Map<String, dynamic>?> _cached(String key) async {
    final hit = await cache.get(key);
    if (hit == null) return null;
    try {
      return jsonDecode(hit) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, Object?> body) =>
      _send('POST', path, body: body);

  /// One authenticated request with the shared 401-clear-and-retry and error
  /// mapping. GET/DELETE carry no body; POST encodes [body].
  Future<Map<String, dynamic>> _send(String method, String path, {Map<String, Object?>? body}) async {
    Future<http.Response> go() async {
      final token = await tokens.token();
      final uri = _base.replace(path: path);
      final headers = {'content-type': 'application/json', 'authorization': 'Bearer $token'};
      final encoded = body == null ? null : jsonEncode(body);
      return switch (method) {
        'GET' => _http.get(uri, headers: headers),
        'DELETE' => _http.delete(uri, headers: headers),
        _ => _http.post(uri, headers: headers, body: encoded),
      }
          .timeout(timeout);
    }

    http.Response res;
    try {
      res = await go();
      if (res.statusCode == 401) {
        await tokens.clear();
        res = await go();
      }
    } on TimeoutException {
      throw const PalException('request timed out');
    } catch (e) {
      throw PalException('network error: $e');
    }

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw PalException('proxy returned ${res.statusCode}', statusCode: res.statusCode);
    }
    // Decode UTF-8 explicitly: Pal replies use em-dashes and other non-latin1 glyphs.
    return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
  }

  @override
  Future<PalChatResult> chat(List<PalMessage> history, String message) async {
    final body = {
      'history': _historyWire(history),
      'message': message,
      'context': await context.chat(),
    };
    final json = await _post('/v1/chat', body);
    final actions = ((json['actions'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_actionFromWire)
        .whereType<PalAction>()
        .toList();
    return PalChatResult(reply: json['reply'] as String? ?? '', actions: actions);
  }

  /// The transcript as the model should read it. A failed turn (an [PalMessage.offline]
  /// reply and the user line it answered) never reached Pal, so it is left out;
  /// an assistant turn that applied actions says what it did, since logged
  /// entries carry no prose of their own and the model would otherwise think
  /// nothing was logged.
  static List<Map<String, String>> _historyWire(List<PalMessage> history) {
    final wire = <Map<String, String>>[];
    for (var i = 0; i < history.length; i++) {
      final m = history[i];
      final failedTurn = m.offline ||
          (m.role == PalRole.user && i + 1 < history.length && history[i + 1].offline);
      if (failedTurn) continue;
      if (m.role == PalRole.user) {
        wire.add({'role': 'user', 'text': m.modelText});
        continue;
      }
      final done = [
        for (var a = 0; a < m.actions.length; a++)
          '${_describeAction(m.actions[a])}${m.isUndone(a) ? ', which the user undid' : ''}',
      ].join('; ');
      final note = done.isEmpty ? '' : '(Pal did: $done.)';
      wire.add({'role': 'assistant', 'text': [m.text, note].where((s) => s.isNotEmpty).join(' ')});
    }
    return wire;
  }

  static String _describeAction(PalAction a) => switch (a) {
        LogEntryAction(type: EntryType.money, :final amount?) => [
            'logged ${amount < 0 ? 'expense' : 'income'} "${a.title}" ${formatLoggedAmount(amount.abs())}',
            if (a.category != null) 'in ${a.category}',
          ].join(' '),
        LogEntryAction(type: EntryType.move, :final durationMinutes?) =>
          'logged movement "${a.title}" $durationMinutes min',
        LogEntryAction() => 'logged "${a.title}"',
        LogMealAction() => 'logged meal "${a.name}" ${a.cal.lo}-${a.cal.hi} kcal',
        SetGoalAction() => 'set ${a.target.name} to ${a.value}',
        CreateRoutineAction() => 'created a routine for "${a.goal}"',
      };

  /// Decodes one wire action by its `kind`. Returns null for unknown kinds or
  /// malformed payloads so a newer server can't break an older client.
  static PalAction? _actionFromWire(Map<String, dynamic> a) {
    final num? amount = a['amount'] as num?;
    final int? minutes = (a['durationMinutes'] as num?)?.round();
    final int? calories = (a['calories'] as num?)?.round();
    final String? title = a['title'] as String?;
    final String? category = a['category'] as String?;
    final String? note = a['note'] as String?;
    switch (a['kind']) {
      case 'log_expense':
        if (amount == null) return null;
        return LogEntryAction(
          type: EntryType.money, amount: -amount.toDouble().abs(),
          title: title ?? category ?? 'Expense', category: category, note: note,
        );
      case 'log_income':
        if (amount == null) return null;
        return LogEntryAction(
          type: EntryType.money, amount: amount.toDouble().abs(),
          title: title ?? 'Income', note: note,
        );
      case 'log_movement':
        if (minutes == null) return null;
        return LogEntryAction(
          type: EntryType.move, durationMinutes: minutes, calories: calories,
          title: title ?? 'Workout', note: note,
        );
      case 'log_ritual':
        if (title == null) return null;
        return LogEntryAction(type: EntryType.rituals, title: title, note: note);
      case 'set_daily_budget':
        final v = a['dailyBudget'] as num?;
        return v == null ? null : SetGoalAction(target: GoalTarget.dailyBudget, value: v);
      case 'set_move_goal':
        final v = a['dailyMoveKcal'] as num?;
        return v == null ? null : SetGoalAction(target: GoalTarget.dailyMoveKcal, value: v);
      case 'set_ritual_goal':
        final v = a['dailyRitualTarget'] as num?;
        return v == null ? null : SetGoalAction(target: GoalTarget.dailyRitualTarget, value: v);
      case 'create_routine':
        final goal = a['goal'] as String?;
        return goal == null ? null : CreateRoutineAction(goal: goal, name: a['name'] as String?);
      case 'log_meal':
        final lo = (a['calLo'] as num?)?.round();
        final hi = (a['calHi'] as num?)?.round();
        final mealName = a['name'] as String?;
        if (lo == null || hi == null || mealName == null || mealName.isEmpty) return null;
        return LogMealAction(
          name: mealName,
          slot: a['slot'] as String?,
          cal: IntRange(lo, hi < lo ? lo : hi),
          confidence: _confidenceFromWire(a['confidence'] as String?),
        );
      default:
        return null;
    }
  }

  @override
  Future<ParsedEntryDraft> parse(String text) async {
    final json = await _post('/v1/parse', {'text': text});
    final type = _entryTypeFromWire(json['type'] as String? ?? 'money');
    final rawAmount = (json['amount'] as num?)?.toDouble();
    // ParsedEntryDraft convention: negative = expense. Server returns a magnitude
    // plus a direction; absent/null direction is treated as expense (older server).
    final isIncome = json['direction'] == 'income';
    final amount = (type == EntryType.money && !isIncome && rawAmount != null && rawAmount > 0)
        ? -rawAmount
        : rawAmount;
    return ParsedEntryDraft(
      type: type,
      title: json['title'] as String?,
      amount: amount,
      category: json['category'] as String?,
      durationMinutes: (json['duration'] as num?)?.round(),
      note: json['note'] as String?,
    );
  }

  @override
  Future<String> review(DateTime anchor, ReviewRange range) async {
    final json = await _cachedPost('review', '/v1/review', await context.review(anchor, range));
    try {
      return json['text'] as String? ?? '';
    } catch (e) {
      throw PalException('malformed review response: $e');
    }
  }

  @override
  Future<PalInsights> insights(InsightRange range) async {
    // Keyed by context for every range: an unchanged window hits the cache (no
    // re-bill on a plain re-view), and a new log changes the context so the day
    // card re-notices instead of freezing on the first (often empty) reply.
    final json = await _cachedPost('insights', '/v1/insights',
        await context.insights(range));
    List<T> mapList<T>(String key, T Function(Map<String, dynamic>) f) =>
        ((json[key] as List?) ?? const [])
            .cast<Map<String, dynamic>>()
            .map(f)
            .toList();
    return PalInsights(
      headline: json['headline'] as String?,
      lede: json['lede'] as String?,
      suggestion: json['suggestion'] as String?,
      correlationNarration: json['correlationNarration'] as String?,
      wins: mapList(
        'wins',
        (w) => InsightWin(
          colorToken: _colorToken(w['colorToken']),
          title: w['title'] as String? ?? '',
          sub: w['sub'] as String? ?? '',
        ),
      ),
      patterns: mapList(
        'patterns',
        (p) => InsightPattern(
          colorToken: _colorToken(p['colorToken']),
          title: p['title'] as String? ?? '',
          detail: p['detail'] as String? ?? '',
        ),
      ),
    );
  }

  /// Clamps a wire colorToken to the known accents, defaulting unknown values
  /// to 'rituals' so a stray token never crashes the row.
  String _colorToken(Object? raw) => switch (raw) {
        'money' || 'move' || 'rituals' || 'nutrition' => raw! as String,
        _ => 'rituals',
      };

  @override
  Future<WorkoutSuggestion> suggestWorkout({
    bool another = false,
    String? excludeRoutineId,
  }) async {
    // the default pick is keyed by its context, whose dates are day-relative: a
    // repeat open the same day hits, while a logged workout, a new routine or
    // the day turning misses. 'another' asks for a fresh pick, so it always
    // posts and never replaces the cached default.
    final ctx = await context.suggest(another, excludeRoutineId);
    final json = another
        ? await _post('/v1/suggest-workout', {'another': true, 'context': ctx})
        : await _cachedPost('suggest-workout', '/v1/suggest-workout', ctx,
            extra: {'another': false});
    final String? routineId;
    final String rationale;
    try {
      routineId = json['routineId'] as String?;
      rationale = json['reason'] as String? ?? '';
    } catch (e) {
      throw PalException('malformed suggest-workout response: $e');
    }
    final title = (routineId == null ? null : await context.resolveRoutineTitle(routineId)) ?? 'Workout';
    return WorkoutSuggestion(
      title: title,
      rationale: rationale,
      routineId: routineId,
    );
  }

  /// Cached by the session's start, which a finished workout keeps when saved,
  /// so its summary and its Workout detail share one note. Whole seconds since
  /// epoch: the stored start comes back without the live one's fraction.
  @override
  Future<String> postWorkoutNote(Workout workout) async {
    final json = await _cachedPost(
        'post-workout-note', '/v1/post-workout-note', await context.postWorkout(workout),
        cacheKey: '${workout.startedAt.millisecondsSinceEpoch ~/ Duration.millisecondsPerSecond}');
    try {
      return json['note'] as String? ?? '';
    } catch (e) {
      throw PalException('malformed post-workout-note response: $e');
    }
  }

  @override
  Future<GeneratedRoutineDraft> generateRoutine(
    String goal,
    List<Exercise> available,
  ) async {
    final json = await _post('/v1/routine', {
      'goal': goal,
      'exercises': available
          .map((e) => {
                'id': e.id,
                'name': e.name,
                'group': e.group,
                'muscle': e.muscle,
                'equipment': e.equipment,
              })
          .toList(),
    });
    final exercises = ((json['exercises'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map((ex) => GeneratedExerciseDraft(
              exerciseId: ex['exerciseId'] as String,
              sets: ((ex['sets'] as List?) ?? const [])
                  .cast<Map<String, dynamic>>()
                  .map((s) => GeneratedSetDraft(
                        reps: (s['reps'] as num?)?.round(),
                        weightKg: (s['weight'] as num?)?.toDouble(),
                        durationMinutes: (s['duration'] as num?)?.round(),
                      ))
                  .toList(),
            ))
        .toList();
    return GeneratedRoutineDraft(
      name: json['name'] as String? ?? 'Routine',
      tag: RoutineTag.fromWire(
        (json['tag'] as String? ?? 'custom').toLowerCase(),
      ),
      estimatedMinutes: (json['estMin'] as num?)?.round(),
      rationale: json['rationale'] as String?,
      exercises: exercises,
    );
  }

  @override
  Future<PalAgenda> agenda({List<PlanFact> plan = const [], bool fresh = false}) async {
    const kind = 'agenda', path = '/v1/agenda';
    final ctx = await context.chat();
    final targets = await context.agendaTargets();
    final extra = {'targets': targets, 'plan': [for (final f in plan) f.toJson()]};
    final key = _agendaCacheKey(targets, plan);
    final Map<String, dynamic> json;
    if (fresh) {
      json = await _post(path, {'context': ctx, ...extra});
      // stored under _cachedPost's key, so the next plain open serves it.
      await cache.put('$kind:$key', jsonEncode(json));
    } else {
      json = await _cachedPost(kind, path, ctx, extra: extra, cacheKey: key);
    }
    final sent = {for (final f in plan) f.key};
    List<T> mapList<T>(String key, T Function(Map<String, dynamic>) f) =>
        ((json[key] as List?) ?? const [])
            .cast<Map<String, dynamic>>()
            .map(f)
            .toList();
    return PalAgenda(
      streakDays: (json['streakDays'] as num?)?.round() ?? 0,
      lines: {
        for (final l in mapList('lines', (l) => l))
          if (sent.contains(l['key']) && ((l['line'] as String?)?.trim().isNotEmpty ?? false))
            l['key'] as String: (l['line'] as String).trim(),
      },
      proposals: [
        for (final p in mapList('proposals', (p) => p))
          ?_decodeProposal(p),
      ],
      autopilotSubtitles: {
        for (final a in mapList('autopilot', (a) => a))
          if (a case {'id': final String id, 'subtitle': final String subtitle})
            id: subtitle,
      },
    );
  }

  /// Coarse cache key for `/v1/agenda`, stable within a day. The chat context
  /// changes on every log, so keying on it would call the model on every open;
  /// the agenda is keyed on what should change it instead: the local day, the
  /// targets a proposal may point at, and which items are still open. A
  /// [agenda] call with `fresh` covers the rest (pull to refresh, a finished
  /// ritual). The targets go in as their JSON, like the insights key's context.
  static String _agendaCacheKey(Map<String, Object?> targets, List<PlanFact> plan) {
    final now = clock.now();
    final open = [for (final f in plan) f.key]..sort();
    return '${now.year}-${now.month}-${now.day}:${jsonEncode(open)}:${jsonEncode(targets)}';
  }

  // an unknown action, or a payload missing its target, is dropped: the client
  // can only perform what it can name.
  static PalProposal? _decodeProposal(Map<String, dynamic> p) {
    final action = p['action'] as String?;
    if (action != closeOutAction &&
        action != addRitualAction &&
        action != rescheduleWorkoutAction) {
      return null;
    }
    ({String routineId, String step})? ritual;
    ({int weekday, String routineId})? slot;
    if (action == addRitualAction) {
      final r = p['ritual'];
      final routineId = r is Map ? r['routineId'] : null;
      final step = r is Map ? r['step'] : null;
      if (routineId is! String || step is! String) return null;
      ritual = (routineId: routineId, step: step);
    } else if (action == rescheduleWorkoutAction) {
      final s = p['slot'];
      final weekday = s is Map ? s['weekday'] : null;
      final routineId = s is Map ? s['routineId'] : null;
      if (weekday is! num || routineId is! String) return null;
      slot = (weekday: weekday.round(), routineId: routineId);
    }
    return PalProposal(
      id: p['id'] as String? ?? '',
      tag: p['tag'] as String? ?? '',
      colorToken: p['colorToken'] as String? ?? 'accent',
      icon: p['icon'] as String? ?? 'sparkles',
      title: p['title'] as String? ?? '',
      body: p['body'] as String? ?? '',
      approveLabel: p['approveLabel'] as String? ?? 'Approve',
      approveIcon: p['approveIcon'] as String? ?? 'checkmark',
      doneLabel: p['doneLabel'] as String? ?? 'Done',
      reason: p['reason'] as String? ?? '',
      action: action,
      ritual: ritual,
      slot: slot,
    );
  }

  static String _surfaceWire(SuggestionSurface s) => switch (s) {
        SuggestionSurface.composer => 'composer',
        SuggestionSurface.routineGoal => 'routineGoal',
      };

  @override
  Future<List<PalSuggestion>> suggestions(SuggestionSurface surface) async {
    final wire = _surfaceWire(surface);
    // composer is grounded in the chat context; routineGoal in the suggest
    // context (recent workouts + day of week).
    final ctx = surface == SuggestionSurface.routineGoal
        ? await context.suggest(false, null)
        : await context.chat();
    final json = await _cachedPost('suggestions:$wire', '/v1/suggestions', ctx,
        extra: {'surface': wire},
        cacheKey: _suggestionsCacheKey(surface, ctx),
        // chips that lag one log behind beat a skeleton on every open after a log.
        serveStale: true);
    return ((json['suggestions'] as List?) ?? const [])
        .cast<Map<String, dynamic>>()
        .map(_suggestionFromWire)
        .whereType<PalSuggestion>()
        .toList();
  }

  /// Coarse cache key for `/v1/suggestions`.
  ///
  /// The other cached endpoints (insights, review) key on the whole context
  /// because theirs is period-stable. This one is not: the chat context carries
  /// spend-so-far, streak and formatted entry lines, so keying on it misses on
  /// nearly every open — and the composer is the surface you open *to log
  /// something*, which changes that context by definition. The chips then never
  /// arrive before the sheet is dismissed and the static fallback is all you see.
  ///
  /// Bucketing on the day, the hour and how much is logged keeps the chips
  /// responsive to what should change them while making a repeat open instant.
  String _suggestionsCacheKey(SuggestionSurface surface, Map<String, Object?> ctx) {
    final now = clock.now();
    final day = '${now.year}-${now.month}-${now.day}';
    int len(String key) => (ctx[key] as List?)?.length ?? 0;
    return switch (surface) {
      SuggestionSurface.composer => '$day:${now.hour}:${len('todayEntries')}',
      SuggestionSurface.routineGoal => '$day:${len('recentWorkouts')}',
    };
  }

  /// Decodes one wire suggestion. Returns null when the required [label] is
  /// missing/empty so a malformed item is dropped (newer-server-safe).
  PalSuggestion? _suggestionFromWire(Map<String, dynamic> s) {
    final label = (s['label'] as String?)?.trim();
    if (label == null || label.isEmpty) return null;
    final rawEntry = s['entry'];
    StarterEntry? entry;
    if (rawEntry is Map<String, dynamic>) {
      final title = (rawEntry['title'] as String?)?.trim();
      if (title != null && title.isNotEmpty) {
        entry = StarterEntry(
          type: _entryTypeFromWire(rawEntry['type'] as String? ?? 'money'),
          title: title,
          amount: (rawEntry['amount'] as num?)?.toDouble(),
          category: rawEntry['category'] as String?,
          durationMinutes: (rawEntry['minutes'] as num?)?.round(),
        );
      }
    }
    return PalSuggestion(
      label: label,
      icon: s['icon'] as String? ?? 'sparkles',
      colorToken: s['colorToken'] as String? ?? 'accent',
      entry: entry,
    );
  }

  PalMemoryDigest _digestFromWire(Map<String, dynamic> json) => PalMemoryDigest(
        facts: ((json['facts'] as List?) ?? const [])
            .cast<Map<String, dynamic>>()
            .map((f) => PalFact(id: f['id'] as String? ?? '', text: f['text'] as String? ?? ''))
            .toList(),
        patterns: ((json['patterns'] as List?) ?? const [])
            .cast<Map<String, dynamic>>()
            .map((p) => InsightPattern(
                  colorToken: _colorToken(p['colorToken']),
                  title: p['title'] as String? ?? '',
                  detail: p['detail'] as String? ?? '',
                ))
            .toList(),
      );

  @override
  Future<PalMemoryDigest> memory() async => _digestFromWire(await _send('GET', '/v1/memory'));

  @override
  Future<PalMemoryDigest> refreshMemory() async => _digestFromWire(
      await _send('POST', '/v1/memory/refresh', body: {'context': await context.insights(InsightRange.month)}));

  @override
  Future<PalMemoryDigest> deleteFact(String id) async =>
      _digestFromWire(await _send('DELETE', '/v1/memory/facts/$id'));

  @override
  Future<PalMemoryDigest> clearMemory() async {
    await _send('DELETE', '/v1/memory');
    return const PalMemoryDigest();
  }

  @override
  Future<MealEstimate> estimateMeal(String description) async {
    try {
      final json = await _post('/v1/nutrition/estimate', {'text': description});
      final lo = (json['calLo'] as num?)?.round();
      final hi = (json['calHi'] as num?)?.round();
      if (lo == null || hi == null) return MockPalService.localEstimate(description);
      return MealEstimate(
        name: (json['name'] as String?)?.trim().isNotEmpty == true
            ? json['name'] as String
            : description.trim(),
        cal: IntRange(lo, hi < lo ? lo : hi),
        confidence: _confidenceFromWire(json['confidence'] as String?),
      );
    } on PalException {
      // graceful offline fallback — same estimate the mock would return
      return MockPalService.localEstimate(description);
    }
  }

  @override
  Future<List<BankVerdict>> decideBankCapture(BankCaptureContext context) async {
    final json = await _post('/v1/bank/decide', {
      'text': context.text,
      'capturedAt': context.capturedAt.toUtc().toIso8601String(),
      'utcOffsetMinutes': context.capturedAt.timeZoneOffset.inMinutes,
      'currency': context.currency.code,
      'recentEntries': [
        for (final e in context.recentEntries)
          {
            'title': e.title,
            'amount': e.amount,
            'category': e.category,
            'at': e.timestamp.toUtc().toIso8601String(),
          },
      ],
      'recipients': [
        for (final r in context.recipients)
          {'name': r.name, 'title': r.title, 'category': r.category, 'deleted': r.deleted},
      ],
    });
    try {
      return [
        for (final t in (json['transactions'] as List).cast<Map<String, dynamic>>())
          _verdictFromWire(t, context.capturedAt),
      ];
    } catch (e) {
      throw PalException('malformed bank decision response: $e');
    }
  }

  /// The wire sends a positive magnitude plus a direction; [BankVerdict.amount]
  /// is signed like [Entry.amount].
  static BankVerdict _verdictFromWire(Map<String, dynamic> t, DateTime capturedAt) {
    final magnitude = (t['amount'] as num?)?.toDouble().abs();
    final income = t['direction'] == 'income';
    return BankVerdict(
      add: t['decision'] == 'add',
      reason: t['reason'] as String?,
      title: t['title'] as String? ?? '',
      amount: magnitude == null ? null : (income ? magnitude : -magnitude),
      category: t['category'] as String?,
      at: DateTime.tryParse(t['at'] as String? ?? '') ?? capturedAt,
      counterparty: t['counterparty'] as String?,
    );
  }

  static NutritionConfidence _confidenceFromWire(String? w) => switch (w) {
        'high' => NutritionConfidence.high,
        'med' => NutritionConfidence.med,
        _ => NutritionConfidence.low,
      };

  EntryType _entryTypeFromWire(String token) => switch (token) {
        'money' => EntryType.money,
        'move' => EntryType.move,
        'rituals' => EntryType.rituals,
        _ => EntryType.money,
      };
}
