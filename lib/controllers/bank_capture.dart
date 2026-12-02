import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../data/repositories/repositories.dart';
import '../models/models.dart';
import '../services/bank/bank_redact.dart';
import '../services/services.dart';
import '../util/format.dart';
import 'providers.dart';

const _nothing = 'Nothing to capture';
const _failed = "Pal couldn't read that just now";
const _badMessage = 'That capture was incomplete';
const _noAmount = "couldn't read the amount";

/// Captures a bank notification the Shortcuts action handed over, live through
/// the relay or later from its queue: redacts it, asks Pal to add or skip each
/// transaction, and writes the entries with every verdict in one transaction.
///
/// A plain provider rather than codegen, as `watchLogProvider`: it only holds a
/// ref. One instance per engine, so its captures run one at a time.
final bankCaptureProvider = Provider<BankCapturePipeline>((ref) => BankCapturePipeline(ref));

class BankCapturePipeline {
  BankCapturePipeline(this._ref, {this.decideTimeout = const Duration(seconds: 15)});

  final Ref _ref;

  /// As the Watch log's chat timeout: the relay gives up after 25 s.
  final Duration decideTimeout;

  /// How far before the capture Pal looks for entries that repeat it.
  static const recentWindow = Duration(hours: 6);
  static const maxRecentEntries = 30;
  static const maxRecipients = 5;
  static const entriesPerRecipient = 3;

  Future<void> _last = Future.value();

  /// Replies `{type: bank, line}`, or `{error}` when the capture should be
  /// retried; nothing is written then. A capture [id] seen before replies its
  /// stored result without asking Pal again.
  Future<WatchReply> capture({
    required String id,
    required String text,
    required DateTime capturedAt,
  }) {
    // serial, so a retry of the same id sees the rows the first run wrote
    final run = _last.then((_) => _capture(id, text, capturedAt));
    _last = run;
    return run;
  }

  /// A `bank` message from the relay, or an item from the action's queue.
  Future<WatchReply> handle(Map<Object?, Object?> message) async {
    final id = message[WatchKeys.id];
    final text = message[WatchKeys.text];
    final date = message[WatchKeys.date];
    if (id is! String || id.isEmpty || text is! String || date is! num) {
      return {WatchKeys.error: _badMessage};
    }
    // local, not UTC: Pal reads the alert's times against this offset
    final capturedAt = DateTime.fromMillisecondsSinceEpoch(date.toInt());
    return capture(id: id, text: text, capturedAt: capturedAt);
  }

  /// Drops skips nobody added within [skippedRetention].
  Future<void> purgeSkipped() => _captures.purgeSkipped(clock.now());

  BankCaptureRepository get _captures => _ref.read(bankCaptureRepositoryProvider);

  Future<WatchReply> _capture(String id, String text, DateTime capturedAt) async {
    try {
      final stored = await _captures.forCapture(id);
      if (stored.isNotEmpty) return _reply(stored);

      final settings = _ref.read(settingsRepositoryProvider);
      final ownerNames = [settings.displayName, settings.bankAccountName];
      final redacted = redactBankText(text, ownerNames: ownerNames).trim();
      if (redacted.isEmpty) return {WatchKeys.type: WatchKeys.bank, WatchKeys.line: _nothing};

      final verdicts = await _ref
          .read(palServiceProvider)
          .decideBankCapture(BankCaptureContext(
            text: redacted,
            capturedAt: capturedAt,
            recentEntries: await _recentEntries(capturedAt),
            recipients: await _recipients(redacted),
            currency: settings.currency,
          ))
          .timeout(decideTimeout);

      final rows = <BankCapture>[];
      final entries = <Entry>[];
      for (final (i, v) in verdicts.indexed) {
        final add = v.add && v.amount != null;
        final entryId = add ? const Uuid().v4() : null;
        if (add) {
          entries.add(Entry(
            id: entryId!,
            timestamp: v.at,
            type: EntryType.money,
            title: v.title,
            amount: v.amount,
            category: v.category,
            source: EntrySource.bank,
            sourceRef: id,
          ));
        }
        rows.add(BankCapture(
          // ordered ids, so the stored result replays in Pal's order
          id: '$id-${i.toString().padLeft(3, '0')}',
          captureId: id,
          capturedAt: capturedAt,
          text: redacted,
          add: add,
          reason: add ? null : (v.add ? _noAmount : v.reason),
          title: v.title,
          amount: v.amount,
          category: v.category,
          occurredAt: v.at,
          // the holder is no recipient: their name is in every transfer they send
          counterparty: switch (v.counterparty) {
            final name? when !namesOnlyOwner(name, ownerNames) => name,
            _ => null,
          },
          entryId: entryId,
        ));
      }
      await _captures.record(rows, entries);
      return _reply(rows);
    } catch (e, s) {
      debugPrint('BankCapture $id failed: $e\n$s');
      return {WatchKeys.error: _failed};
    }
  }

  WatchReply _reply(List<BankCapture> rows) {
    final currency = _ref.read(settingsRepositoryProvider).currency;
    final lines = [
      for (final r in rows)
        if (r.add)
          'Added: ${r.title} ${formatCurrency(r.amount!.abs(), currency)}'
        else
          r.reason == null ? 'Skipped' : 'Skipped: ${r.reason}',
    ];
    return {WatchKeys.type: WatchKeys.bank, WatchKeys.line: lines.join('\n')};
  }

  Future<List<Entry>> _recentEntries(DateTime capturedAt) async {
    final entries = await _ref
        .read(entryRepositoryProvider)
        .getEntriesInRange(capturedAt.subtract(recentWindow), clock.now());
    return entries
        .where((e) => e.type == EntryType.money && e.amount != null)
        .take(maxRecentEntries)
        .toList();
  }

  /// Stored counterparties [text] names, each with its latest linked entries
  /// as they read now, so Pal follows the user's titles, categories and removals.
  Future<List<RecipientHistory>> _recipients(String text) async {
    final byName = <String, List<BankCapture>>{};
    final unnamed = <String>{};
    for (final row in await _captures.linkedToEntries()) {
      final name = row.counterparty!;
      final rows = byName[name];
      if (rows != null) {
        if (rows.length < entriesPerRecipient) rows.add(row);
      } else if (byName.length < maxRecipients && !unnamed.contains(name)) {
        if (mentionsName(text, name)) {
          byName[name] = [row];
        } else {
          unnamed.add(name);
        }
      }
    }

    final rows = byName.values.expand((r) => r).toList();
    final live = {
      for (final e in await _ref.read(entryRepositoryProvider).getByIds(rows.map((r) => r.entryId!)))
        e.id: e,
    };
    return [
      for (final r in rows)
        if (live[r.entryId] case final e?)
          RecipientHistory(name: r.counterparty!, title: e.title, category: e.category, deleted: false)
        else
          RecipientHistory(name: r.counterparty!, title: r.title, category: r.category, deleted: true),
    ];
  }
}

/// Captures what the action queued while Dart could not answer, acking each
/// item that got a reply, and purges old skips. Does nothing without a native
/// side.
Future<void> drainBankQueue(
  BankCapturePipeline pipeline, {
  MethodChannel channel = watchChannel,
}) async {
  final List<Object?>? queue;
  try {
    queue = await channel.invokeListMethod<Object?>('bankQueue');
  } on MissingPluginException {
    return;
  }
  await pipeline.purgeSkipped();
  for (final item in queue ?? const []) {
    if (item is! Map) continue;
    final reply = await pipeline.handle(item);
    if (reply.containsKey(WatchKeys.error)) continue;
    await channel.invokeMethod<void>('bankDone', {WatchKeys.id: item[WatchKeys.id]});
  }
}
