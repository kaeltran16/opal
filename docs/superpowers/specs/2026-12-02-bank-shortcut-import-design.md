# Bank transactions via Shortcuts

## Intent and why

Record spending and income in Opal from the bank's own transaction alerts, captured through iOS Shortcuts, instead of from merchant receipt emails over IMAP. Email sync needs an app password and only sees merchants that send receipts. The bank sees every money movement. iOS does not let an app read another app's notifications, but the iOS 27 Shortcuts notification automation can pass a notification's text to an app's action.

## Goals

- Every bank transaction you are notified about becomes an Opal money entry without you opening Opal. The amount, direction (expense or income), title, category and time come from the notification.
- One gesture captures any payment the automation missed.
- Pal decides whether each capture is a real transaction and whether it repeats one already recorded.
- Captures Pal skipped can be seen and added back.
- Email receipt sync is removed.

## Non-goals

- No bank-feed services or third-party webhooks, and no FinanceKit (it does not cover Vietnamese banks).
- No Apple Pay Wallet trigger and no SMS trigger as separate features. An SMS automation can call the same capture action without any design change.
- No knowledge of specific banks: no per-bank parsers and no bank list.
- No real-time guarantee.

## Anti-goals

- A bank alert counted twice, whether from a gesture after the automation already fired or from a retried capture.
- An OTP, promo, login or pending-payment notice landing as a spending entry.
- Your own name, account numbers or balances leaving the phone, or raw bank text stored on the Worker.
- Opal jumping to the foreground on each bank notification.
- Breaking the Watch logging path that shares the background engine.

## Constraints

- iOS 27 or later for the notification automation. Whether that automation can be set to run without asking is undocumented. Forum reports say it skips some notifications silently.
- The app has no App Group. App Intents run inside the app process, so they share the app's own storage.
- Entries live in the on-device database, which only Dart writes.
- A short delay before an entry appears is acceptable. If measurement on a device shows the live handoff rarely fits the background-time cap, the queue drained when Opal opens becomes the main path. That degraded behaviour is accepted and needs no extra backup mechanism.

## Approach

**Capture.** Opal exposes one Shortcuts action, *Capture bank notification*. It takes text, an optional date and a *Show result* option, and runs without opening the app:

- With *Show result* off, which is how automations call it, the action returns at once.
- With it on, which is how the Back Tap and share shortcuts call it, the action waits and shows a short result: *Added: Coffee 45,000*, *Skipped: looks like an OTP*, or *Saved, will add when Opal opens* when the round trip outlasts the time limit.

Two sources call it:

- **A notification automation, one per bank app.** You create it once in the Shortcuts app, with a keyword filter. It runs immediately where iOS offers that, and it feeds the notification's body and date to the action.
- **A Back Tap shortcut.** It passes the bank app's on-screen text (Get On-Screen) to the same action, for any payment the automation missed. Some banking apps block screen reading, so the action also accepts text from the share sheet or the clipboard.

**Handoff.** The action hands the text to Dart through the background engine the Watch relay already runs:

- If the app is open, the relay uses the app's engine. Otherwise it uses the existing headless engine, under the same background-time guard.
- The relay gains a bank message type and a headless entrypoint that binds it, without changing Watch behaviour.
- If the handoff fails, or iOS cuts the time short, the text and its date go into a queue in the app's storage. Dart drains the queue the next time Opal opens.
- The live handoff and the queue drain run the same pipeline with the same duplicate check, so a retried capture is never logged twice.

**Pipeline in Dart:**

1. **Redact on the device.** Before anything is sent, strip your own name, account and card numbers, and balance figures. Keep the other party's name and the transfer note, which are often the only usable title. The redaction moves out of the email code being removed.
2. **Ask Pal.** Send the redacted text, the capture date, the money entries from the last few hours, your last few entries for the same recipient (title, category, and whether you deleted them, looked up on the device), and Pal's memory. A capture can hold several transactions, for example a history screen read by Back Tap. For each transaction Pal answers either *add*, with title, amount, direction, category and time, or *skip*, with a reason and its best-guess fields. Pal skips:
   - anything that is not a completed money movement;
   - money that does not leave or enter your hands: transfers between your own accounts, credit-card bill payments and e-wallet top-ups. A refund is logged as income;
   - anything that repeats an entry it was shown;
   - any alert whose amount is not in the app's currency. The later settlement alert in the app's currency is the one recorded;
   - a transfer to a recipient you told Pal is not spending, for example family support.

   An outgoing transfer to a person, such as a QR payment to a seller's personal account, is logged as an expense, titled from the recipient and the transfer note. Pal learns each recipient's pattern in two ways:
   - **From your corrections.** The app has no entry editor, so a correction is an entry you delete, or the title and category you set when you add a skipped capture with *Add anyway*. Pal sees each recipient's recent entries with their current title and category, and whether you deleted them, and reuses your choice for that recipient.
   - **From what you tell it in chat.** For example, "payments to NGUYEN THI B are my coffee cart". Each rule is stored as a memory fact. Memory holds 20 facts, shared with everything else Pal remembers, so chat rules suit a handful of recipients; corrections cover the rest.
3. **Write.** An *add* becomes a money entry with a new **bank** source; income is positive and expenses are negative, as elsewhere. The widget is refreshed, and an open app's views update. A *skip* goes to the skipped list.

**In the app:**

- The You tab's *Email sync* row becomes *Bank capture*. Its screen shows:
  - a guided walkthrough for the notification automation. Automations cannot be shared as links.
  - the Back Tap steps, and a ready-made iCloud link for the Back Tap shortcut once one has been published from an iPhone (initiative chunk 6). Until then the screen shows only the steps.
  - the time of the last capture.
  - the skipped list.
- The skipped list keeps captures for 30 days. It stores the redacted text and Pal's best-guess fields, never the raw text. Each item shows Pal's reason and an *Add anyway* action, which opens the entry editor pre-filled with those fields, so it works offline.
- Today shows a small card only when Pal has skipped something you have not looked at. It leads to the skipped list.
- Bank entries display like any other imported entry, and like them can be deleted but not edited.

**Removing email.** Delete the IMAP sync, its service and filters, the email account model, the three email screens and their routes, the You-tab row, the email extract endpoint and the receipt-extraction code on the Worker. Entries already stored with the email source stay readable.

## Decisions

- **Notification automation plus a one-gesture backstop, both feeding one text action.** This gives one extraction path, no image handling, and a fallback you control for the trigger's reported misses.
- **Pal decides add or skip for each capture.** A bank app sends many notifications that are not transactions. The existing parse step always produces an entry.
- **Pal sees recent money entries.** Duplicates are judged against what is already recorded on the device.
- **Handoff through the Watch relay's background engine, with a queue as backstop.** This reuses a proven headless Dart path, keeps a single pipeline in Dart, and loses nothing when iOS cuts background time.
- **Redact your own details on the device before Pal sees the text, but keep counterpart names.** Bank alerts carry account numbers, balances and names; the other party's name is what makes a transfer's title useful, and the email redaction drew the same line.
- **Pal learns recipients from your corrections and from rules you give it in chat.** QR payments to personal accounts are your common case, and their transfer notes rarely say what was bought. Corrections scale to many sellers; chat rules handle exceptions like family transfers.
- **A new bank entry source.** It tells bank imports apart from manual, health and past email entries.
- **Bank capture takes the Email sync row, with a Today card only on a skip.** That is one known place for setup, and wrong skips get seen without hunting for them.
- **The skipped list lasts 30 days.** That is long enough to notice a wrong skip, and short enough that the list does not grow without bound.
- **Email sync is removed in this work.** Keeping both would double-count every card purchase, and the bank path replaces it.

## Left to the builder

- Whether Pal's decision extends the existing parse endpoint or is its own endpoint.
- The exact redaction patterns.
- The duplicate time window, and how many recent entries Pal sees.
- Where the queue is stored and when it is drained.
- Layout and copy for the Bank capture screen and the Today card.
- The order in which email code is removed.
- Measuring on a device that a cold engine start plus a Pal call fits inside the relay's background-time cap.
