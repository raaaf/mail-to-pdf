# MailToPDF

Native macOS menubar app (SwiftUI + AppKit, Swift 6, macOS 26+). Drag an email
out of Apple Mail or drop a `.eml` file onto the menubar icon, get a
paginated A4 PDF plus extracted PDF attachments. One private SPM package,
DesignKit (`git@github.com:raaaf/design-kit.git`), pinned with `exactVersion`
in `project.yml`; no other dependencies. Pointing the package at a local
`path:` is for throwaway branches only, never committed.

Design intent, layout names and deviations: `DESIGN.md`.

## Architecture rules

- The entry point is `AppDelegate` with `static func main()`, not a SwiftUI `App`: the app is menubar-only and has no window to host a `Scene`.
- `EmailParser` is pure (no AppKit) and unit-tested; `ConversionPipeline` is UI-free and shared by the app and the Shortcuts action.
- `PDFRenderer` blocks remote content by default (content rule list + CSP meta, non-persistent data store, navigation limited to the initial load); only the "Externe Bilder laden" setting (`loadRemoteContent`) lifts the block.
- Extracted PDF attachments are validated by the `%PDF-` magic; attachment writes are quarantined, the PDF replace is staged.
- `ConvertModel` sets `lastSavedURL` before `.done`.
- `LoginItemManager` reads `SMAppService.mainApp.status` back after register/unregister instead of assuming success.
- The drop shelf (`DropShelfController`) shows only idle/converting and hides on any other state; results and errors come from the status item icon and the popover. It does not follow the cursor.

## Key technical decisions

- **No file promises from modern Mail.app.** Dragging a message only puts
  `com.apple.mail.PasteboardTypeMessageTransfer` on the pasteboard.
  `MailDropView` detects that type and reads the selected message(s) via
  `NSAppleScript` (`source of m`), not `osascript`, so the TCC automation
  prompt attributes to this app. File promises / `.eml` URLs remain a
  fallback for other apps and OS versions.
- **A4 pagination via `NSPrintOperation`**, not `createPDF` alone: `createPDF`
  produces one tall page, not paginated A4. It is used only as a fallback if
  the print operation fails.
- **`NSPrintOperation`'s `didRun` callback can arrive on a background
  thread** (seen in a real crash report), so `printOperationDidRun` is
  `nonisolated` and hops via `DispatchQueue.main.async` +
  `MainActor.assumeIsolated` before touching `@MainActor` state. Same
  pattern for file-promise completion in `MailDropView`.
- **Hand-rolled MIME parser**, deliberately: scoped enough to not need a
  dependency, and keeps `EmailParser` unit-testable without a live
  WebKit/AppKit stack.
- **FoundationModels usage has no compile-time gate** (deployment target is
  macOS 26): a runtime `SystemLanguageModel.default.availability` check,
  raced against an 8s timeout, decides whether the model runs. The regex-based fallback in `InvoiceExtractor.extractFallback` is
  always compiled and is the only path unit-tested, since the LLM path is
  not deterministic.
- **Menubar-only via `LSUIElement`**, not `NSApp.setActivationPolicy`: the
  Info.plist key alone suppresses the Dock icon before launch. The status
  item's button hosts the same `DropTargetView` used inside `ContentView`
  (its `hitTest` already returns nil so clicks pass through to the button;
  drag-destination resolution is independent of hitTest), so click-to-toggle
  and drag-to-convert work on the exact same view without duplicating drop
  logic. Without a default folder the save panel is a centered `NSSavePanel.runModal()`, not a
  window sheet: the app is menubar-only, so there is no app window to attach
  a sheet to (and pinning it under the menubar icon would be worse UX than
  centering it).
- **`runModal()` blocks the main actor for as long as the save panel is
  open.** `ConvertModel` sets `state = .saving(...)` and then `await
  Task.yield()` immediately before calling it, so already-enqueued MainActor
  observers (the drop shelf's hide-on-`.saving` handler, SwiftUI's own
  diffing) actually get to run first; without that yield the shelf would
  stay visible for the panel's entire lifetime instead of hiding right away.
- **`DropShelfController` detects drags by polling `NSPasteboard(name: .drag)`'s
  `changeCount` from global `.leftMouseDragged` monitors**, not by registering
  as a system-wide drag destination. `NSEvent`'s global monitors need no
  Accessibility permission. Monitor tokens are `nonisolated(unsafe)` so they
  can be removed in `deinit`, which Swift 6 requires to be nonisolated even
  on a `@MainActor` class; the drop zone's fade/frame animation uses the `async` overload of
  `NSAnimationContext.runAnimationGroup` rather than its `completionHandler:`
  overload, since that parameter is `@Sendable` and can't capture the
  (non-Sendable) `NSPanel`.

## Build and test

```sh
xcodegen generate
xcodebuild -project MailToPDF.xcodeproj -scheme MailToPDF build -destination 'platform=macOS'
xcodebuild -project MailToPDF.xcodeproj -scheme MailToPDF test -destination 'platform=macOS'
xcodebuild -project MailToPDF.xcodeproj -scheme MailToPDF test -destination 'platform=macOS' -only-testing:MailToPDFTests/EmailParserTests   # one suite
bash scripts/verify-local.sh   # design-kit guard (pinned checksum), generate, build
```

Run `xcodegen generate` after any change to `project.yml` or to files under
`App/`, `AppTests/`, `Tests/Fixtures/` (the `.xcodeproj` is generated and
gitignored).

## Conventions

- Swift 6 strict concurrency; `nonisolated` explicitly where AppKit/WebKit
  calls back on a background thread.
- XcodeGen (`project.yml`) is the source of truth; do not hand-edit
  `MailToPDF.xcodeproj`.
- UI strings are German; code, comments, filenames, commits are English.
- Fixtures live under `Tests/Fixtures/*.eml`, loaded via `Bundle(for:)` in
  `AppTests/EmailParserTests.swift`.
