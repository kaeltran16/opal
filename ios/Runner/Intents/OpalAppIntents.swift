//
//  OpalAppIntents.swift
//  Runner
//
//  U26 — Siri Shortcuts / AppIntents.
//
//  Two AppIntents (`LogExpenseIntent`, `StartWorkoutIntent`) plus an
//  `AppShortcutsProvider` that donates them so Siri and Spotlight surface them
//  ("Hey Siri, log an expense in Opal"). Both intents open the app and hand a
//  deep-link URL to the running `Runner` so the Flutter side can route it.
//  A third, `CaptureBankNotificationIntent`, runs without opening the app: it
//  hands bank text to Dart through `OpalWatchRelay`.
//
//  DEEP-LINK CONTRACT (mirrors `lib/router.dart`):
//    • Log expense   -> opal://entry/new   (GoRouter path `/entry/new`)
//    • Start workout -> opal://move/start  (GoRouter path `/move/start`)
//
//  These run in the app's `Runner` target (a Flutter app has no separate
//  AppIntents extension), so when the intent runs the app comes to the
//  foreground and the URL is delivered to `AppDelegate`/`SceneDelegate`, which
//  forwards the path to Flutter over the `opal/intents` MethodChannel.
//
//  Requires iOS 16.0+ (the AppIntents framework). The intents are guarded
//  with `@available(iOS 16.0, *)` so the file compiles for older deployment
//  targets even though the intents are inert there.
//

import AppIntents
import Foundation

// MARK: - Shared deep-link constants

/// Deep-link paths/URLs shared between the intents and the bridge. Keep these
/// in sync with `AppRoute` in `lib/router.dart`.
@available(iOS 16.0, *)
enum OpalDeepLink {
  /// Custom URL scheme registered in `Info.plist` (`CFBundleURLTypes`). Mirrors
  /// the top-level `opalURLScheme` constant in `OpalIntentsBridge.swift`.
  static let scheme = opalURLScheme

  /// GoRouter path for the New Entry sheet (log an expense).
  static let logExpensePath = "/entry/new"

  /// GoRouter path for the Start Workout screen.
  static let startWorkoutPath = "/move/start"

  /// Builds an `opal://` URL for `path`, appending any non-nil query items.
  ///
  /// e.g. `url(for: "/entry/new", queryItems: [.init(name: "amount", value: "12")])`
  /// -> `opal://entry/new?amount=12`. The Flutter router reads these via
  /// `state.uri.queryParameters`.
  static func url(for path: String, queryItems: [URLQueryItem] = []) -> URL {
    var components = URLComponents()
    components.scheme = scheme
    // `URLComponents` treats the segment after the scheme as the host; the
    // leading "/entry/new" becomes host="entry", path="/new". GoRouter only
    // cares about the reconstructed `host + path`, so we set host to the first
    // segment and path to the remainder to keep `opal://entry/new` intact.
    let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
    if let slash = trimmed.firstIndex(of: "/") {
      components.host = String(trimmed[..<slash])
      components.path = String(trimmed[slash...])
    } else {
      components.host = trimmed
    }
    if !queryItems.isEmpty {
      components.queryItems = queryItems
    }
    // Fallback to a hand-built URL if components ever fail to compose.
    return components.url ?? URL(string: "\(scheme)://\(trimmed)")!
  }
}

// MARK: - Log expense

/// "Log expense" — opens Opal on the New Entry sheet so the user can record a
/// spend. Optionally seeds the sheet with an amount/note passed by Siri.
@available(iOS 16.0, *)
struct LogExpenseIntent: AppIntent {
  static var title: LocalizedStringResource = "Log expense"
  static var description = IntentDescription(
    "Opens Opal and starts a new expense entry."
  )

  /// Bring the app to the foreground when Siri/Spotlight runs this.
  static var openAppWhenRun: Bool = true

  /// Optional amount Siri can capture ("log a 12 dollar expense in Opal").
  /// Requesting a value is left to the app UI, so this is non-`requestValueIfMissing`.
  @Parameter(title: "Amount")
  var amount: Double?

  /// Optional free-text note for the entry.
  @Parameter(title: "Note")
  var note: String?

  static var parameterSummary: some ParameterSummary {
    Summary("Log expense of \(\.$amount)")
  }

  @MainActor
  func perform() async throws -> some IntentResult & OpensIntent {
    var items: [URLQueryItem] = []
    if let amount, amount > 0 {
      items.append(URLQueryItem(name: "amount", value: String(amount)))
    }
    if let note, !note.isEmpty {
      items.append(URLQueryItem(name: "note", value: note))
    }
    let url = OpalDeepLink.url(for: OpalDeepLink.logExpensePath, queryItems: items)

    // Note the deep link for the app to route. `OpenURLIntent` (below) brings
    // the app forward; the bridge also records the URL so a foregrounded app
    // that doesn't receive `open url:` still gets routed.
    OpalIntentsBridge.shared.enqueueDeepLink(url)
    return .result(opensIntent: OpenURLIntent(url))
  }
}

// MARK: - Start workout

/// "Start workout" — opens Opal on the Start Workout screen.
@available(iOS 16.0, *)
struct StartWorkoutIntent: AppIntent {
  static var title: LocalizedStringResource = "Start workout"
  static var description = IntentDescription(
    "Opens Opal and begins a new workout."
  )

  static var openAppWhenRun: Bool = true

  static var parameterSummary: some ParameterSummary {
    Summary("Start a workout")
  }

  @MainActor
  func perform() async throws -> some IntentResult & OpensIntent {
    let url = OpalDeepLink.url(for: OpalDeepLink.startWorkoutPath)
    OpalIntentsBridge.shared.enqueueDeepLink(url)
    return .result(opensIntent: OpenURLIntent(url))
  }
}

// MARK: - Capture bank notification

/// Wire keys of the `bank` message on `opal/watch`, spelled the same in
/// `WatchKeys` (lib/services/watch/watch_channel.dart). The type and error keys
/// are the Watch link's own.
enum OpalBankMessage {
  static let bank = "bank"
  static let idKey = "id"
  static let textKey = "text"
  /// epoch ms
  static let dateKey = "date"
  static let lineKey = "line"
}

/// Bank captures Dart couldn't finish, stored as `{id, text, date}` under
/// `opal.bankQueue`. The app engine reads them over `bankQueue` and acks each
/// over `bankDone`. Main thread only, like the relay.
enum OpalBankQueue {
  private static let defaultsKey = "opal.bankQueue"

  static func items() -> [[String: Any]] {
    UserDefaults.standard.array(forKey: defaultsKey) as? [[String: Any]] ?? []
  }

  static func enqueue(_ message: [String: Any]) {
    var item = message
    item.removeValue(forKey: OpalWatchMessage.typeKey)
    UserDefaults.standard.set(items() + [item], forKey: defaultsKey)
  }

  static func remove(id: String) {
    let kept = items().filter { $0[OpalBankMessage.idKey] as? String != id }
    UserDefaults.standard.set(kept, forKey: defaultsKey)
  }
}

/// "Capture bank notification" — hands a bank alert's text to Dart through the
/// Watch relay without opening the app; Dart decides what to log. A capture
/// Dart couldn't finish goes into `OpalBankQueue` for the app to drain.
@available(iOS 16.0, *)
struct CaptureBankNotificationIntent: AppIntent {
  static var title: LocalizedStringResource = "Capture bank notification"
  static var description = IntentDescription(
    "Sends a bank notification's text to Opal, which logs the payment."
  )

  static var openAppWhenRun: Bool = false

  private static let queuedLine = "Saved, will add when Opal opens"

  @Parameter(title: "Text")
  var text: String

  @Parameter(title: "Date")
  var date: Date?

  @Parameter(title: "Show result", default: false)
  var showResult: Bool

  static var parameterSummary: some ParameterSummary {
    Summary("Capture \(\.$text) from \(\.$date)") {
      \.$showResult
    }
  }

  @MainActor
  func perform() async throws -> some IntentResult & ProvidesDialog {
    let message: [String: Any] = [
      OpalWatchMessage.typeKey: OpalBankMessage.bank,
      OpalBankMessage.idKey: UUID().uuidString,
      OpalBankMessage.textKey: text,
      OpalBankMessage.dateKey: Int64((date ?? Date()).timeIntervalSince1970 * 1000),
    ]
    guard showResult else {
      Self.capture(message) { _ in }
      // an opaque result needs one type on both paths, so this one is empty
      return .result(dialog: "")
    }
    let line = await withCheckedContinuation { continuation in
      Self.capture(message) { continuation.resume(returning: $0) }
    }
    return .result(dialog: IntentDialog(stringLiteral: line ?? Self.queuedLine))
  }

  /// [done] gets Dart's line, or nil when the capture was queued.
  @MainActor
  private static func capture(_ message: [String: Any], done: @escaping (String?) -> Void) {
    OpalWatchRelay.shared.forward(message) { reply in
      // a retry is safe: Dart answers a known id from what it stored
      guard reply[OpalWatchMessage.errorKey] == nil,
        let line = reply[OpalBankMessage.lineKey] as? String
      else {
        NSLog("CaptureBankNotificationIntent: queued after %@", String(describing: reply))
        OpalBankQueue.enqueue(message)
        return done(nil)
      }
      done(line)
    }
  }
}

// MARK: - App Shortcuts (Siri / Spotlight surfacing)

/// Registers both intents as `AppShortcut`s with natural-language phrases so the
/// system surfaces them in Siri, Spotlight, and the Shortcuts app without the
/// user adding them manually. `applicationName` resolves to the app's display
/// name ("Opal") at runtime.
///
/// The orchestrator does NOT need to call anything to register these — the
/// system reads `AppShortcutsProvider` at install/launch. `donateShortcuts()`
/// on the Flutter side just nudges a refresh (see `OpalIntentsBridge`).
@available(iOS 16.0, *)
struct OpalAppShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: LogExpenseIntent(),
      phrases: [
        "Log an expense in \(.applicationName)",
        "Log expense in \(.applicationName)",
        "Add an expense to \(.applicationName)",
        "Record a spend in \(.applicationName)",
      ],
      shortTitle: "Log expense",
      systemImageName: "creditcard"
    )
    AppShortcut(
      intent: StartWorkoutIntent(),
      phrases: [
        "Start a workout in \(.applicationName)",
        "Start workout in \(.applicationName)",
        "Begin a workout in \(.applicationName)",
        "Work out with \(.applicationName)",
      ],
      shortTitle: "Start workout",
      systemImageName: "figure.run"
    )
  }

  /// Surface these prominently in Spotlight/Siri suggestions.
  static var shortcutTileColor: ShortcutTileColor = .navy
}
