# Bank Transactions via Shortcuts: fix round 2

Leftovers from the finished run, found by Task 7: removing email sync removed its Disconnect path, so an install that had connected email keeps the mailbox app password in the keychain and the account in preferences, with no code left that deletes them.

### Task 1: Clear the removed email sync's stored credentials
**Depends on:** none
**Model:** claude-sonnet-5-5
**Files:** `lib/main.dart`, `test/email_credentials_cleanup_test.dart`, `.gitignore`

**What to build:** On app start (the app engine's `main()`, not `watchMain`), delete what the old email sync stored: the secure-storage key `email.appPassword` and the preference keys `email.account`, `settings.email.syncCadenceMinutes`, `settings.email.importNotifications` and `settings.email.autoCategorize`. Expose it as a top-level `Future<void> clearRemovedEmailSync(SharedPreferences prefs, TokenSecureStore secure)` in `lib/main.dart`, the same testable seam as `markRelayWritesUpdated`, called with `const FlutterTokenSecureStore()`. Run it only while `email.account` is present or a one-time flag is unset, your choice, so a normal launch makes no keychain call; a failure is logged with `debugPrint` and never blocks startup. Also add `.playwright-cli/` to `.gitignore`: `scripts/bank_capture_final.sh` leaves it in the repo root.

**Acceptance:**
- With `email.appPassword` in a fake `TokenSecureStore` and the four preference keys set, `clearRemovedEmailSync` leaves none of them; other preferences and secure keys (the Pal device token) are untouched.
- A secure store whose `delete` throws does not make `clearRemovedEmailSync` throw.
- `flutter analyze --fatal-infos` passes.
