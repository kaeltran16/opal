import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Wire keys of the Watch link. The Swift side is `OpalWatchMessage.swift`;
/// the two must spell every key the same.
abstract final class WatchKeys {
  // Watch -> phone: a message's `type`, and the method the relay calls here
  static const type = 'type';
  static const log = 'log';
  static const undo = 'undo';
  static const text = 'text';

  // phone -> Watch: a reply carries `error` or a `type` of result / undone
  static const error = 'error';
  static const result = 'result';
  static const undone = 'undone';
  static const title = 'title';
  static const item = 'item';
  static const amount = 'amount';
  static const unit = 'unit';
  static const detail = 'detail';
  static const value = 'value';
  static const fraction = 'fraction';
  static const bars = 'bars';
  static const reply = 'reply';

  // Watch -> phone: a `workout` message carries a `command`, the `setId` the
  // Watch showed, and on Complete set / Finish what the Watch measured. The
  // reply, and every phone -> Watch push, is a `workout` snapshot.
  static const workout = 'workout';
  static const command = 'command';
  static const distanceKm = 'distanceKm';
  static const heartRate = 'heartRate';
  static const kcal = 'kcal';

  static const state = 'state';
  static const complete = 'complete';
  static const skipRest = 'skipRest';
  static const addRest = 'addRest';
  static const addSet = 'addSet';
  static const skipExercise = 'skipExercise';
  static const finish = 'finish';

  // a snapshot: `session` (start, epoch ms) and `rev` order them; `phase` is
  // one of the phase values below, the rest is display-ready
  static const session = 'session';
  static const rev = 'rev';
  static const phase = 'phase';
  static const setId = 'setId';
  static const timed = 'timed';
  static const setLabel = 'setLabel';
  static const exercise = 'exercise';
  static const planned = 'planned';
  static const best = 'best';
  static const ahead = 'ahead';
  static const restEndsAt = 'restEndsAt';
  static const restTotal = 'restTotal';
  static const next = 'next';
  static const progress = 'progress';
  static const canSkip = 'canSkip';
  static const logged = 'logged';

  static const phaseSet = 'set';
  static const phaseRest = 'rest';
  static const phaseDone = 'done';
  static const phaseEnded = 'ended';
  static const phaseNone = 'none';

  // Shortcuts -> phone: a `bank` capture carries the action's capture `id`, the
  // notification `text` and when it was captured (`date`, epoch ms). The reply
  // is a `bank` with one display `line` per transaction, or `error` to retry.
  // The Swift side spells these in `OpalAppIntents.swift`.
  static const bank = 'bank';
  static const id = 'id';
  static const date = 'date';
  static const line = 'line';
}

/// A reply to the Watch, display-ready.
typedef WatchReply = Map<String, Object?>;

/// Shown when the handler itself failed, as opposed to Pal failing.
const _phoneFailed = 'Something went wrong on your iPhone';

/// The snapshot for a phone with no workout running.
const WatchReply noWorkout = {
  WatchKeys.type: WatchKeys.workout,
  WatchKeys.phase: WatchKeys.phaseNone,
};

const watchChannel = MethodChannel('opal/watch');

/// Binds the Dart end of `opal/watch` (the native end is `OpalWatchRelay`)
/// and tells the relay it is ready. The relay calls `log` and `undo` with the
/// Watch's message and sends the returned map back to the Watch.
///
/// The headless engine passes [afterChange] (push the widget snapshot): it runs
/// after the reply has gone, so the Watch doesn't wait on it, and is followed
/// by `idle` so the relay can stop the engine. The app engine passes
/// [onChanged] instead, which the relay calls after the headless engine wrote
/// to the database, so this engine's drift streams pick the write up.
///
/// Only the app engine passes [workout]: the session lives in its memory. The
/// relay never sends a workout message to the headless engine, which would
/// answer that no workout is running.
///
/// Both engines pass [bank], which captures a bank notification the Shortcuts
/// action handed to the relay. It is followed up like a log.
Future<void> bindWatchChannel({
  required Future<WatchReply> Function(String text) log,
  required Future<WatchReply> Function(Object? token) undo,
  Future<WatchReply> Function(Map<Object?, Object?> message)? workout,
  Future<WatchReply> Function(Map<Object?, Object?> message)? bank,
  Future<void> Function()? afterChange,
  void Function()? onChanged,
  MethodChannel channel = watchChannel,
}) async {
  channel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'changed':
        onChanged?.call();
        return null;
      case WatchKeys.workout:
        if (workout == null) return noWorkout;
        final args = call.arguments;
        try {
          return await workout(args is Map ? args : const {});
        } catch (e, s) {
          debugPrint('opal/watch workout failed: $e\n$s');
          return {WatchKeys.error: _phoneFailed};
        }
      case WatchKeys.log || WatchKeys.undo || WatchKeys.bank:
        final reply = await _handle(call, log, undo, bank);
        if (afterChange != null) {
          // a timer, not a microtask: the reply must reach the relay before
          // `idle` does, or the relay sees idle while the request is pending
          Timer.run(() => _settle(channel, reply, afterChange));
        }
        return reply;
      default:
        throw MissingPluginException('opal/watch has no method ${call.method}');
    }
  });
  try {
    await channel.invokeMethod<void>('ready');
  } on MissingPluginException {
    // no native side (tests, or a platform without the relay)
  }
}

Future<WatchReply> _handle(
  MethodCall call,
  Future<WatchReply> Function(String text) log,
  Future<WatchReply> Function(Object? token) undo,
  Future<WatchReply> Function(Map<Object?, Object?> message)? bank,
) async {
  final args = call.arguments;
  final message = args is Map ? args : const {};
  try {
    switch (call.method) {
      case WatchKeys.log:
        final text = message[WatchKeys.text];
        return await log(text is String ? text : '');
      case WatchKeys.bank:
        // an error reply makes the action queue the capture for the app engine
        if (bank == null) return {WatchKeys.error: _phoneFailed};
        return await bank(message);
    }
    return await undo(message[WatchKeys.undo]);
  } catch (e, s) {
    debugPrint('opal/watch ${call.method} failed: $e\n$s');
    return {WatchKeys.error: _phoneFailed};
  }
}

Future<void> _settle(
  MethodChannel channel,
  WatchReply reply,
  Future<void> Function() afterChange,
) async {
  try {
    if (!reply.containsKey(WatchKeys.error)) await afterChange();
  } catch (e) {
    debugPrint('opal/watch follow-up failed: $e');
  }
  try {
    await channel.invokeMethod<void>('idle');
  } on MissingPluginException {
    // no native side
  }
}
