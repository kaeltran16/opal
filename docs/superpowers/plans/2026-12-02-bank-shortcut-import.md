# Bank Transactions via Shortcuts Implementation Plan

**Goal:** Chunks 2-5 of the initiative. A *Capture bank notification* Shortcuts action hands a bank alert's text to Dart through the Watch relay's engine, with a queue as backstop. Dart redacts the text, asks Pal whether to add or skip each transaction, and writes `bank` money entries. The You tab's Email sync row becomes Bank capture, which holds the setup steps, the last capture time and the 30-day skipped list with Add anyway. Today shows a card for unseen skips. Email sync is removed from the app and the Worker.

**Effort:** effort:9c417931-cb15-4c0d-b096-d40332fce3ee
**Spec:** `docs/superpowers/specs/2026-12-02-bank-shortcut-import-design.md`
**Setup:** `flutter pub get && (cd server && npm ci) && (cd server/worker && npm ci)`
**Check:** `flutter analyze --fatal-infos && (cd server && npx tsc -p tsconfig.json --noEmit) && (cd server/worker && npx tsc -p tsconfig.json --noEmit)`
**Verify:** `sh -c 'c="${ARC_VERIFY_CHANGED:-}"; f=1; s=1; if [ -n "$c" ]; then grep -qE "^(lib|test|pubspec|assets)" "$c" || f=0; grep -q "^server/" "$c" || s=0; fi; if [ $f = 1 ]; then flutter test --exclude-tags "golden || scenario" || exit 1; fi; if [ $s = 1 ]; then (cd server && npx vitest run) && (cd server/worker && npx vitest run) || exit 1; fi'`
**Final:** `sh scripts/bank_capture_final.sh`

Out of scope: chunk 1 (the user's iPhone trigger test), and chunk 7 (device measurement and TestFlight). Nothing is built or uploaded for iOS. The Swift side cannot compile on Windows, so it is written to mirror `OpalWatchRelay` exactly and kept minimal. Building and running it on a Mac and an iPhone is filed as initiative chunk 6.

## Decisions beyond the spec

1. **Pal's decision is its own endpoint, `POST /v1/bank/decide`, not an extension of `/v1/parse`.** Parse always returns one entry and the composer relies on that contract. A decision returns several add or skip verdicts and needs the device context. The endpoint is stateless: it never stores the text. It reads Pal's memory digest server-side, as `/v1/review` does.
2. **Wire contract**, shared by Task 1 (server) and Task 2 (client):
   ```
   request  { text: string 1..4000 (already redacted), capturedAt: ISO-8601, utcOffsetMinutes: int -720..840,
              currency: "USD" | "VND" (the app's Currency.code),
              recentEntries: [{ title, amount (signed, <0 expense), category: string|null, at: ISO }] (max 50),
              recipients:   [{ name, title, category: string|null, deleted: bool }] (max 30) }
   response { transactions: [{ decision: "add"|"skip", reason: string|null, title: string,
              amount: number|null (positive magnitude), direction: "expense"|"income",
              category: string|null, at: ISO, counterparty: string|null }] }   // at least one item
   ```
   The server, not the model, enforces these rules. An *add* without a positive amount becomes a *skip* with reason `couldn't read the amount`. A category outside `SPEND_CATEGORIES` becomes null. An unparseable `at` falls back to `capturedAt`. An empty model answer becomes one *skip* with reason `no transaction found`. Reasons are short lower-case phrases ("looks like an OTP"), because the app shows them after "Skipped: ".
3. **Chat rules about recipients use the existing `remember` tool.** Its description gains recipient rules ("payments to NGUYEN THI B are my coffee cart", "transfers to MOM are family support, not spending"). No new memory kind is added, and the existing 20-fact cap stays.
4. **Redaction lives in `lib/services/bank/bank_redact.dart` (`redactBankText`).** It copies the email `redactPii` patterns into that file, importing nothing under `lib/services/email` because Task 7 deletes it, and adds account numbers after an account label, balance figures after a balance label, and the user's own display name, matched without regard to case or accents. Counterpart names and the transfer note are kept. Its output is capped at 4000 characters. The Worker does not redact again: the device is the redaction point, and `server/src/redact.ts` goes with the receipt code.
5. **Captures are stored in a new drift table, `bank_captures` (schema v13 to v14), with one row per Pal verdict.** Each row holds the capture id, capture time, redacted text, add or skip, reason, the best-guess fields, counterparty, the linked entry id, and a seen flag. This one table backs four things: retry idempotency (by capture id), the skipped list, the last capture time, and the per-recipient history. Skips without an entry are purged after 30 days. Rows linked to an entry are kept, because they link a recipient to its entries.
6. **The Swift action makes the capture id (a UUID)** and sends it with both the live handoff and the queued copy. Dart writes the entries and the capture rows in one transaction. A capture id that already has rows returns its stored result without asking Pal again, so a retry, or a queue drain after a handoff that timed out but still finished, is never logged twice. Each engine runs one capture at a time.
7. **Duplicate window and recipient history.** Pal sees the money entries from `capturedAt − 6 h` to now, newest 30. For recipients, it sees up to 5 stored counterparties whose name appears in the redacted text, matched without regard to case or accents. Each comes with its latest 3 linked entries. Title and category are read from the live entry, so your changes show; `deleted` means the linked entry is gone.
8. **Pal learns from corrections, not edits.** The app has no entry editor: entries can only be swiped away. The spec is amended to match: a correction is a deletion, or the title and category you set with *Add anyway*. Pal sees both through the recipient history in point 7, which reads the live title and category.
9. **Handoff.** The relay forwards a `bank` message on `opal/watch` exactly as it forwards `log`: to the app engine when there is one, otherwise to the headless engine. The spec's "headless entrypoint that binds it" is met by the existing `watchMain`, which also binds the bank handler. One headless engine and one idle/teardown path serve both. Wire keys: message `{type: "bank", id, text, date (epoch ms)}`. On the Swift side they are constants in `OpalAppIntents.swift`; `OpalWatchMessage.swift`, which the Watch target shares, is left alone. The reply is `{type: "bank", line}`, or `{error}` when the capture should be retried. Dart formats the line: one line per transaction, `Added: <title> <formatCurrency(|amount|)>` or `Skipped: <reason>`.
10. **Queue.** The Swift `OpalBankQueue` stores the queue as an array of `{id, text, date}` under the UserDefaults key `opal.bankQueue`. An item is enqueued when the reply carries `error`, when the relay's 25 s deadline passes, or when background time expires. It has no cap: it only grows while Dart keeps failing. The app engine drains it on start and on every resume, and purges skips older than 30 days on every drain. It calls `bankQueue` to read the items, runs each one through the same pipeline, and calls `bankDone {id}` for each item that got a non-error reply. With *Show result* on, the action shows the reply's line, or `Saved, will add when Opal opens` when it queued.
11. **Bank capture is a route at `/you/bank`.** When there are skips, the skipped list is the screen's first section, so the Today card opens this screen with the list in view. Showing the list marks every skip seen, and the Today card hides when no unseen skips are left. Old `/email` paths redirect to `/you/bank`.
12. **The Back Tap iCloud link has to be made on an iPhone,** so it cannot exist yet. The screen shows the Back Tap steps, plus an "Add the shortcut" link only when the constant `backTapShortcutUrl` is set. Setting it is part of initiative chunk 6.
13. ***Add anyway* opens `NewEntrySheet` with a pre-fill** of title, signed amount, category and time. Saving writes a `bank` entry and links it to the skip in one transaction, so the item leaves the list. Closing the sheet keeps the item.
14. **Removal keeps old data readable.** `EntrySource.email` stays, so stored email entries still load. The `Provider` and `SyncStatus` enums, the email settings and the email account model go. Every `hide Provider` import clause is dropped with them, since a hidden name that no longer exists fails `--fatal-infos`.
15. **The pipeline provider is a plain `Provider`,** as `watchLogProvider` is, because it only hands a `Ref` to the code it runs.

### Task 1: Worker endpoint for Pal's bank decision
**Depends on:** none
**Files:** `server/src/schemas.ts`, `server/src/prompts.ts`, `server/src/prompts.test.ts`, `server/src/pal.ts`, `server/src/pal.test.ts`, `server/worker/src/worker.ts`, `server/worker/test/bank-decide.test.ts`

**What to build:** `POST /v1/bank/decide`, authenticated like every `/v1/` route, with the request and response contract in decision 2. `Pal.decideBank(input, memory)` makes one JSON completion. The prompt fences the bank text as untrusted data and carries the skip rules from the spec, one rule each:
- not a completed money movement (OTP, promo, login, pending payment);
- transfers between your own accounts, credit-card bill payments and e-wallet top-ups;
- a repeat of a recent entry it was shown;
- an amount not in the app's currency;
- a recipient that a memory fact says is not spending.

A refund is income. An outgoing transfer to a person is an expense, titled from the recipient and the transfer note. A recipient's history and memory facts take precedence for title and category. The `remember` tool description gains recipient rules (decision 3).

**Interfaces:** the wire in decision 2.

**Acceptance:**
- The body is validated: missing or empty `text`, text over 4000 characters, more than 50 recent entries or more than 30 recipients each return 400. A request without a valid token returns 401.
- With a stubbed completer, an add without a positive amount, an unknown category, a bad `at` and an empty answer are each mapped as decision 2 says.
- The prompt includes the memory facts, the recent entries, the recipient history, the app currency and the capture time with its offset.
- The route never writes to D1. The prompt tests pin each skip rule and the refund-is-income rule.

### Task 2: On-device redaction and the Pal client call
**Depends on:** none
**Files:** `lib/services/bank/bank_redact.dart`, `lib/services/pal/pal_service.dart`, `lib/services/pal/http_pal_service.dart`, `lib/services/pal/mock_pal_service.dart`, `test/controllers/pal_pick_controller_test.dart`, `test/monthly_review_test.dart`, `test/services/bank_redact_test.dart`, `test/services/http_pal_service_bank_test.dart`

**What to build:** `redactBankText` (decision 4), and `PalService.decideBankCapture`. The HTTP client maps the wire into Dart types, where income is positive and expenses are negative. The mock is deterministic so the web build and tests work offline: text that mentions OTP is skipped with `looks like an OTP`, and text with an amount is added with that amount as an expense. The two full fakes of `PalService` gain the method.

**Interfaces:**
```dart
String redactBankText(String text, {String ownerName = ''});
class RecipientHistory { final String name, title; final String? category; final bool deleted; }
class BankCaptureContext { final String text; final DateTime capturedAt; final List<Entry> recentEntries;
  final List<RecipientHistory> recipients; final Currency currency; }
class BankVerdict { final bool add; final String? reason; final String title;
  final double? amount; /* signed: <0 expense, >0 income */ final String? category;
  final DateTime at; final String? counterparty; }
// PalService
Future<List<BankVerdict>> decideBankCapture(BankCaptureContext context);
```

**Acceptance:**
- `TK 0123xxx789 -45,000VND luc 10:21 02/12. SD: 1,234,567VND. ND: NGUYEN THI B chuyen tien` keeps `-45,000VND`, `10:21 02/12`, `NGUYEN THI B` and `chuyen tien`, and masks the account and the balance.
- The owner name `Trần Cao Khang` masks `TRAN CAO KHANG` in the text. An empty owner name masks nothing extra.
- The email patterns (cards, emails, phones, long numbers) still mask. Output is capped at 4000 characters, and redaction is idempotent.
- The HTTP client posts the decision 2 body to `/v1/bank/decide` and maps `direction: income` to a positive amount and `expense` to a negative one. A non-2xx answer throws `PalException`.

### Task 3: Bank capture store
**Depends on:** none
**Model:** claude-sonnet-5-5
**Files:** `lib/data/db/tables.dart`, `lib/data/db/database.dart`, `lib/data/db/database.g.dart`, `lib/models/bank_capture.dart`, `lib/models/models.dart`, `lib/models/enums.dart`, `lib/data/repositories/bank_capture_repository.dart`, `lib/data/repositories/repositories.dart`, `lib/controllers/providers.dart`, `lib/controllers/providers.g.dart`, `test/data/bank_capture_repository_test.dart`, `test/db_migration_test.dart`, `test/models_test.dart`

**What to build:** `EntrySource.bank` (wire `bank`), the `bank_captures` table and v14 migration (decision 5), the `BankCapture` model, and `BankCaptureRepository` behind `bankCaptureRepositoryProvider`.

**Interfaces:**
```dart
class BankCapture { final String id, captureId, text, title; final DateTime capturedAt, occurredAt;
  final bool add; final String? reason, category, counterparty, entryId; final double? amount; final bool seen; }
const skippedRetention = Duration(days: 30);
// BankCaptureRepository
Future<void> record(List<BankCapture> captures, List<Entry> entries); // one transaction
Future<List<BankCapture>> forCapture(String captureId);
Future<List<BankCapture>> linkedToEntries();          // rows with an entryId and a counterparty, newest first
Stream<List<BankCapture>> watchSkipped(DateTime now); // skips with no entry, within skippedRetention, newest first
Stream<int> watchUnseenSkipped(DateTime now);
Stream<DateTime?> watchLastCapture();
Future<void> markSkippedSeen();
Future<void> resolveSkip(String id, Entry entry);     // inserts the entry and links it, one transaction
Future<int> purgeSkipped(DateTime now);               // deletes skips older than skippedRetention
```

**Acceptance:**
- A v13 database upgrades to v14 with an empty `bank_captures` and keeps its entries.
- `record` is all or nothing: a failing entry insert leaves no capture rows.
- A skip captured 31 days ago is neither in `watchSkipped` nor kept by `purgeSkipped`. One captured 29 days ago stays.
- A skip resolved by `resolveSkip` leaves `watchSkipped` and appears in `linkedToEntries`. `markSkippedSeen` drops `watchUnseenSkipped` to 0.
- An entry with source `bank` round-trips.

### Task 4: Capture bank notification action, relay bank type and queue (Swift)
**Depends on:** none
**Files:** `ios/Runner/Intents/OpalAppIntents.swift`, `ios/Runner/Watch/OpalWatchRelay.swift`

**What to build:** `CaptureBankNotificationIntent` (title `Capture bank notification`) with `openAppWhenRun = false`. Its parameters are text (required), an optional date, and *Show result* (Bool, default off). It sends a `bank` message (decision 9) through `OpalWatchRelay.shared.forward` on the main actor, with a new UUID as `id` and the date, or now, as epoch ms.
- With *Show result* off, it returns at once.
- With it on, it awaits the reply and returns a dialog with the reply's `line`, or `Saved, will add when Opal opens`.
- In both cases, a reply carrying `error` (including the relay's too-slow and expired replies) enqueues the message in `OpalBankQueue` (decision 10).

Both types go in `OpalAppIntents.swift`, so the Xcode project needs no new file. The relay change is limited to two channel cases: `bankQueue` returns the queued items, and `bankDone` removes one by id. Every other relay path, and all Watch, log, undo and workout behaviour, stays byte-for-byte the same. Mirror the relay's style: main thread only, `NSLog` on failures.

**Interfaces:** the `bank` message keys in decision 9; the channel methods `bankQueue` (returns `[[String: Any]]` of `{id, text, date}`) and `bankDone` (`{id}`).

**Acceptance:**
- A diff review shows the relay's `forward`, `send`, `finish`, `expire` and headless lifecycle unchanged apart from the two new `attach` cases.
- The intent's keys and the channel method names match decisions 9 and 10 exactly.
- No new Swift file, entitlement or Info.plist key is added.
- Not checked in this run: compiling, running on a device, and the enqueue path (an error reply going into `OpalBankQueue`). No Swift test harness exists on Windows, so this is initiative chunk 6.

### Task 5: Capture pipeline, channel binding and queue drain
**Depends on:** Task 2 (uses `redactBankText` and `decideBankCapture`), Task 3 (writes through `BankCaptureRepository`)
**Chunk:** Capture action, Watch relay handoff and queue
**Files:** `lib/controllers/bank_capture.dart`, `lib/services/watch/watch_channel.dart`, `lib/main.dart`, `test/controllers/bank_capture_test.dart`, `test/services/watch_channel_test.dart`

**What to build:** `BankCapturePipeline.capture({id, text, capturedAt})` behind `bankCaptureProvider`. It returns the reply map from decision 9, in these steps:
1. If the id already has rows, return the stored result.
2. Redact the text with the user's display name, and reply `Nothing to capture`, without error, when it is empty.
3. Gather the recent entries and the recipient history (decision 7).
4. Call `decideBankCapture` under a 15 s timeout.
5. Write the add entries (source `bank`, sourceRef the capture id) and every verdict row in one `record` call.

Pal or storage failures reply `{error}`. Captures run one at a time. `bindWatchChannel` gains an optional `bank` handler on method `bank`, with the same error wrapping and headless `afterChange`/`idle` handling as `log`. `drainBankQueue` reads `bankQueue`, captures each item and acks it with `bankDone`; without a native side it does nothing. `main.dart` binds `bank` in both the app engine and `watchMain`. The app engine also drains after binding and on every resume, calls `purgeSkipped` on each drain, and adds `bankCaptures` to the tables `onChanged` marks updated.

**Interfaces:** `WatchKeys.bank = 'bank'`, `WatchKeys.id = 'id'`, `WatchKeys.date = 'date'`, `WatchKeys.line = 'line'`; `Future<void> drainBankQueue(BankCapturePipeline pipeline, {MethodChannel channel = watchChannel})`.

**Acceptance:**
- A Pal add of `45000` expense `Coffee` writes one `bank` entry of `-45000` and replies `Added: Coffee <formatted 45000>`. A skip writes no entry and replies `Skipped: looks like an OTP`.
- The same capture id sent twice calls Pal once, writes once, and gets the same reply both times. Two different captures sent together run in sequence.
- Pal receives redacted text, never the raw text. It also receives money entries from `capturedAt − 6 h` on, and the recipient history with `deleted: true` for a deleted linked entry.
- A Pal exception or timeout replies `{error}` and writes nothing.
- A drain with two queued items, one failing, acks only the other.
- After a drain, a skip captured 31 days ago is gone and one captured 29 days ago stays.
- In the headless binding, a `bank` capture that added an entry runs `afterChange` (the widget push) before `idle`. In the app binding, `changed` marks `entries` and `bankCaptures` updated, so open views refresh.
- The existing `log`, `undo` and `workout` channel tests pass unchanged.

### Task 6: Bank capture screen, skipped list, Add anyway and Today card
**Depends on:** Task 3
**Files:** `lib/screens/you/bank_capture_screen.dart`, `lib/router.dart`, `lib/screens/profile/profile_screen.dart`, `lib/screens/entry/new_entry_sheet.dart`, `lib/screens/today/today_screen.dart`, `lib/controllers/providers.dart`, `lib/controllers/providers.g.dart`, `lib/data/seed/seed_data.dart`, `lib/data/seed/seeder.dart`, `lib/screens/settings/privacy_screen.dart`, `test/screens/privacy_screen_test.dart`, `test/screens/you/bank_capture_screen_test.dart`, `test/new_entry_test.dart`, `test/today_screen_test.dart`, `test/profile_test.dart`, `test/scenario/you_scenario_test.dart`, `test/navigation/route_compat_test.dart`, `test/a11y/press_scale_labels_test.dart`, `scripts/bank_capture_final.sh`
**Chunk:** Bank capture screen, skipped list and Today card

**What to build:** The Bank capture screen at `/you/bank` (decision 11), in the app's existing You sub-screen style, with these parts:
- the skipped list: each item shows Pal's reason, its best-guess title and amount, and *Add anyway*;
- the time of the last capture, or a "No captures yet" line;
- a guided walkthrough for creating the notification automation in Shortcuts (one per bank app, keyword filter, run immediately, pass the notification body and date to *Capture bank notification*, *Show result* off);
- the Back Tap steps, with the link rule in decision 12. The steps say that when a bank app blocks screen reading, the same action takes text from the share sheet or the clipboard.

The You tab's `Email sync` row becomes `Bank capture`. Its value is the unseen skip count when there is one, and otherwise the last capture time or `Not set up`. *Add anyway* follows decision 13. The Today card sits below the action card, a small row that is visually lower-ranked than the action card, and only appears when unseen skips exist. It opens `/you/bank`. The privacy screen's Email sync line becomes a Bank capture line: opt-in, and redacted on the phone before Pal reads it. The demo seed adds two unseen skips with best-guess fields, one of them with no amount, plus one added `bank` entry, all within the last few days.

`scripts/bank_capture_final.sh` builds the web app with `--dart-define=SEED_DATA=true` and serves it locally. It drives it with `playwright-cli` (enable Flutter semantics first), saves a PNG per step, and writes `ARC_FINAL_OUT/shots.json`. It exits 3, with the reason on its last line, when `flutter` or `playwright-cli` is missing. It ends with a `skip` step for the Swift capture action, detail `needs a Mac and iPhone: initiative chunk 6`.

**Acceptance:**
- Widget tests: the screen lists the skips newest first, with their reasons. Opening it marks them seen. An empty list shows no skipped section.
- *Add anyway* opens the sheet pre-filled with the item's title and amount. Saving writes a `bank` entry and removes the item. Closing the sheet keeps it.
- The Today card shows only with unseen skips, and tapping it lands on `/you/bank`.
- The You row reads `Bank capture` and no `Email sync` row exists.
- The seeded `bank` entry shows in the money area's list like the email ones, and swiping it away deletes it.
- Final scenario steps, each with a screenshot:
  - `today: bank card` shows the card;
  - `bank capture: skipped list` shows both reasons, the last capture line and the walkthrough;
  - `bank capture: add anyway editor` shows the pre-filled sheet;
  - `bank capture: added` shows the list with one item left;
  - `bank capture: back tap steps` shows the Back Tap steps with no shortcut link, since `backTapShortcutUrl` is empty;
  - `today: card gone after review` shows Today without the card;
  - `privacy: bank capture line` shows the Bank capture line and no Email sync line;
  - `you: bank capture row` shows the row, with no Email sync row on the You tab.

### Task 7: Remove email sync from the app and the Worker
**Depends on:** Task 1, Task 5, Task 6
**Model:** claude-sonnet-5-5
**Chunk:** Pal decision endpoint and on-device redaction
**Chunk:** Remove email sync from app and Worker
**Files:** `lib/controllers/email_sync_controller.dart`, `lib/controllers/email_sync_controller.g.dart`, `lib/controllers/providers.dart`, `lib/controllers/providers.g.dart`, `lib/controllers/budget_alert_controller.dart`, `lib/controllers/watch_log.dart`, `lib/controllers/watch_workout.dart`, `lib/controllers/bank_capture.dart`, `test/controllers/bank_capture_test.dart`, `lib/models/email_account.dart`, `lib/models/models.dart`, `lib/models/enums.dart`, `lib/data/repositories/settings_repository.dart`, `lib/data/repositories/entry_repository.dart`, `lib/router.dart`, `lib/app.dart`, `lib/screens/email/email_dashboard_screen.dart`, `lib/screens/email/email_intro_screen.dart`, `lib/screens/email/email_nav.dart`, `lib/screens/email/email_setup_screen.dart`, `lib/screens/email/sender_filter_section.dart`, `lib/services/services.dart`, `lib/services/email/email_sync_service.dart`, `lib/services/email/imap_mailbox_client.dart`, `lib/services/email/imap_mailbox_client_web.dart`, `lib/services/email/mailbox_client.dart`, `lib/services/email/mock_email_sync_service.dart`, `lib/services/email/native_email_sync_service.dart`, `lib/services/email/receipt_filters.dart`, `lib/services/email/unavailable_email_sync_service.dart`, `pubspec.yaml`, `pubspec.lock`
**Files:** `test/email_connect_propagation_test.dart`, `test/email_sync_test.dart`, `test/screens/email/email_screens_test.dart`, `test/services/native_email_sync_service_test.dart`, `test/services/receipt_filters_test.dart`, `test/services/unavailable_email_sync_service_test.dart`, `test/models_test.dart`, `test/settings_repository_test.dart`, `test/navigation/route_compat_test.dart`, `test/a11y/press_scale_labels_test.dart`, `test/scenario/pal_money_settings_scenario_test.dart`, `test/scenario/you_scenario_test.dart`, `test/controllers/pal_action_executor_test.dart`, `test/controllers/pal_composer_controller_test.dart`, `test/controllers/routine_generator_controller_test.dart`, `test/controllers/watch_log_test.dart`, `test/controllers/watch_workout_test.dart`, `test/screens/pal/pal_composer_sheet_test.dart`, `test/screens/pal/pal_composer_starters_test.dart`, `test/screens/pal/pal_composer_turns_test.dart`, `test/screens/pal/pal_meal_card_test.dart`, `test/screens/recap_screen_test.dart`
**Files:** `server/src/receipts.ts`, `server/src/receipts.test.ts`, `server/src/redact.ts`, `server/src/redact.test.ts`, `server/src/prompts.ts`, `server/src/prompts.test.ts`, `server/src/pal.ts`, `server/worker/src/email.ts`, `server/worker/src/worker.ts`, `server/worker/test/email-extract.test.ts`, `server/worker/test/email.test.ts`, `server/worker/test/support/stub-client.ts`, `server/README.md`

**What to build:** Delete the IMAP sync, its services and filters, the email account model, the three email screens and their routes, the email sync provider and settings, and the `enough_mail` dependency. Old `/email` paths redirect to `/you/bank`, per decision 11. Drop every `hide Provider` clause (decision 14). On the Worker, delete `/v1/email/extract`, `email.ts`, the receipt extraction and its prompt, `redact.ts`, the `completer` override that only the email route used, and the stub completer if nothing else uses it. Grep every reference before deleting.

**Acceptance:**
- `grep -ri "imap\|EmailSync\|email_account\|receipt" lib server/src server/worker/src` finds nothing but `EntrySource.email` and comments about stored email entries.
- An entry stored with source `email` still loads.
- `/email`, `/email/setup` and `/email/dashboard` land on `/you/bank`.
- `POST /v1/email/extract` returns 404.
- The Watch log, undo and workout tests and the bank capture tests pass.
- `flutter analyze --fatal-infos` and both `tsc` checks pass.
- The Final steps `you: bank capture row` and `privacy: bank capture line` still pass.
